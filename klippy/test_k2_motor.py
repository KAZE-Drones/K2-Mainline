#!/usr/bin/env python3
# Off-printer test for klippy/extras/k2_motor.py.
# Runs the module against config/printer.cfg with stubbed Klipper objects and a
# simulated RS485 bus whose boards behave like the stock capture
# (backups/MOTOR_PROTOCOL.md). No hardware, no Klipper install needed:
#   python klippy/test_k2_motor.py
import sys, os, types, struct, configparser, importlib.util

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def crc8(d):
    c = 0
    for b in d:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ 7) & 0xff if c & 0x80 else (c << 1) & 0xff
    return c


def frame(addr, cmd, data=b''):
    body = bytes([len(data) + 3, 0, cmd]) + bytes(data)
    return bytes([0xf7, addr]) + body + bytes([crc8(body)])


def f32(v):
    return struct.pack('<f', v)


# Power-on parameter values seen at the 14:14 cold boot (all four boards alike)
POWER_ON = {70: 300.0, 86: 0.028, 87: 6.0, 102: 2.5, 103: 200.0, 116: 1.0, 118: 0.0,
            119: 4000.0, 120: 4000.0, 121: 400.0, 187: 0.3, 188: 0.01}


class Clock:
    t = 0.0


class Board:
    # One driver board. It has no address until a broadcast latches it from its pins.
    def __init__(self, world, dir_pin, step_pin, deaf_broadcasts=0):
        self.world, self.dir_pin, self.step_pin = world, dir_pin, step_pin
        self.addr = None
        self.deaf = deaf_broadcasts
        self.params = dict(POWER_ON)
        self.stall = None
        self.status = bytes(8)
        self.writes = []
        self.finalized = 0

    def handle(self, req):
        addr, cmd, data = req[1], req[4], req[5:-1]
        if addr == 0xff:
            if cmd == 0x0e and data == b'\x01':
                if self.deaf:
                    self.deaf -= 1
                else:
                    pins = self.world.pins
                    self.addr = 0x81 + pins.get(self.dir_pin, 0) + 2 * pins.get(self.step_pin, 0)
            return b''
        if addr != self.addr:
            return b''
        if cmd == 0x0e and data == b'\x02':
            return frame(addr, cmd, bytes([addr]))
        if cmd == 0x11:
            self.stall = data[0]
            return frame(addr, cmd, data)
        if cmd == 0x0c and data == b'\x0b':
            return frame(addr, cmd, self.status)
        if cmd == 0x0c and data == b'\x05':
            return b''
        if cmd == 0x06 and data[:1] == b'\x02':
            return frame(addr, cmd, f32(self.params[data[1]]))
        if cmd == 0x06 and data[:1] == b'\x01':
            pid, val = data[1], struct.unpack('<f', data[2:6])[0]
            self.params[pid] = val
            self.writes.append((pid, round(val, 6)))
            return frame(addr, cmd, f32(val))
        if cmd == 0x06 and data == b'\x03':
            self.finalized += 1
            return frame(addr, cmd, b'\x01')
        raise AssertionError('board got a frame stock never sent: ' + req.hex())


class World:
    def __init__(self, echo=False, late=None, corrupt=False):
        self.pins = {}
        self.pin_log = []
        self.echo = echo
        self.corrupt = corrupt
        self.tx_log = []
        self.boards = {
            'x': Board(self, 'PB9', 'PB10', 1 if late == 'x' else 0),
            'y': Board(self, 'PB7', 'PB8', 1 if late == 'y' else 0),
            'z': Board(self, 'PB5', 'PB6', 1 if late == 'z' else 0),
            'z1': Board(self, 'PA1', 'PB15', 9 if late == 'dead' else 0),
        }
        self.nozzle = Board(self, None, None)
        self.nozzle.addr = 0x81
        self.nozzle_log = []

    def rs485(self, req):
        self.tx_log.append((Clock.t, bytes(req)))
        out = b''
        for b in self.boards.values():
            out += b.handle(req)
        if self.corrupt and out:
            out = out[:-1] + bytes([out[-1] ^ 0xff])
        return (bytes(req) if self.echo else b'') + out


WORLD = None


class FakeSerial:
    def __init__(self, port, baud, timeout=None, write_timeout=None):
        self.port, self.baud, self.rx, self.closed = port, baud, b'', False
        WORLD.serial = self

    def reset_input_buffer(self):
        self.rx = b''

    def write(self, b):
        self.rx = WORLD.rs485(b)

    def flush(self):
        pass

    def read(self, n):
        out, self.rx = self.rx[:3], self.rx[3:]     # 3 bytes at a time: exercises reassembly
        return out

    def close(self):
        self.closed = True


serial = types.ModuleType('serial')
serial.Serial = FakeSerial
serial.SerialException = Exception
sys.modules['serial'] = serial


class Err(Exception):
    pass


class CfgErr(Exception):
    pass


class Reactor:
    def monotonic(self):
        return Clock.t

    def pause(self, t):
        Clock.t = max(Clock.t, t)
        return Clock.t


class QueryCmd:
    def send(self, args):
        oid, data, timeout = args
        WORLD.nozzle_log.append(bytes(data))
        return {'read': WORLD.nozzle.handle(bytes(data))}


class PinCmd:
    def send(self, args):
        pin, value = args
        WORLD.pins[pin] = value
        WORLD.pin_log.append((Clock.t, pin, value))


class MCU:
    def __init__(self):
        self.cfg, self.cbs = [], []

    def create_oid(self):
        return 1

    def is_fileoutput(self):
        return False

    def register_config_callback(self, cb):
        self.cbs.append(cb)

    def add_config_cmd(self, c):
        self.cfg.append(c)

    def alloc_command_queue(self):
        return object()

    def lookup_query_command(self, *a, **k):
        return QueryCmd()

    def lookup_command(self, fmt, cq=None):
        assert fmt == "set_digital_out pin=%u value=%c", fmt
        return PinCmd()


class Pins:
    def parse_pin(self, desc, can_invert=False, can_pullup=False):
        desc = desc.strip()
        invert = desc.startswith('!')
        desc = desc.lstrip('!^~')
        chip, pin = desc.split(':') if ':' in desc else ('mcu', desc)
        return {'chip_name': chip.strip(), 'pin': pin.strip(), 'invert': invert}


class Toolhead:
    waits = 0

    def wait_moves(self):
        Toolhead.waits += 1


class GCode:
    def __init__(self):
        self.cmds = {}

    def register_command(self, n, f, desc=None):
        self.cmds[n] = f


class Printer:
    command_error = Err
    config_error = CfgErr

    def __init__(self):
        self.objs = {'gcode': GCode(), 'toolhead': Toolhead(), 'pins': Pins(),
                     'mcu': MCU(), 'mcu nozzle_mcu': MCU()}
        self.ev = {}

    def get_reactor(self):
        return Reactor()

    def lookup_object(self, n):
        return self.objs[n]

    def register_event_handler(self, e, f):
        self.ev[e] = f


class Section:
    error = CfgErr

    def __init__(self, printer, cp, name, override=None):
        self.p, self.cp, self.name = printer, cp, name
        self.s = dict(cp[name])
        self.s.update(override or {})

    def get_printer(self):
        return self.p

    def get(self, k, d='__nodefault__'):
        if k in self.s:
            return self.s[k]
        if d == '__nodefault__':
            raise CfgErr('missing ' + k)
        return d

    def getint(self, k, d=None, minval=None, maxval=None):
        return int(self.s.get(k, d))

    def getfloat(self, k, d=None, minval=None, maxval=None):
        return float(self.s.get(k, d))

    def getboolean(self, k, d=None):
        v = self.s.get(k, d)
        return v if isinstance(v, bool) else str(v).strip().lower() in ('1', 'true', 'yes')

    def get_prefix_options(self, pre):
        return [k for k in self.s if k.startswith(pre)]

    def get_prefix_sections(self, pre):
        return [Section(self.p, self.cp, n) for n in self.cp.sections() if n.startswith(pre)]


class GCmd:
    error = Err

    def __init__(self, **kw):
        self.kw, self.out = kw, []

    def get(self, k, d=None):
        return self.kw.get(k, d)

    def get_int(self, k, d=None, minval=None):
        return int(self.kw.get(k, d))

    def respond_info(self, m):
        self.out.append(m)


spec = importlib.util.spec_from_file_location(
    'k2_motor', os.path.join(ROOT, 'klippy', 'extras', 'k2_motor.py'))
k2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(k2)
CP = configparser.RawConfigParser(strict=False, inline_comment_prefixes=(';', '#'))
CP.read(os.path.join(ROOT, "config", os.environ.get("K2_CFG", "printer.cfg")), encoding="utf-8")
PASSED = [0]


def build(override=None, **world):
    global WORLD
    WORLD = World(**world)
    Clock.t = 0.0
    pr = Printer()
    m = k2.K2Motor(Section(pr, CP, 'k2_motor', override))
    for mcu in (pr.objs['mcu'], pr.objs['mcu nozzle_mcu']):
        for cb in mcu.cbs:
            cb()
    return pr, m


def check(name, cond):
    print(('PASS ' if cond else 'FAIL ') + name)
    if not cond:
        sys.exit(1)
    PASSED[0] += 1


def raises(exc, text, fn):
    try:
        fn()
    except exc as e:
        return text in str(e), str(e)
    return False, 'no error raised'


def writes():
    return {k: b.writes for k, b in WORLD.boards.items()}


COLD_WRITES = {'x': [(70, 100.0), (188, 0.1)], 'y': [(188, 0.1)],
               'z': [(70, 100.0), (86, 0.035), (87, 2.0), (188, 0.1)],
               'z1': [(70, 100.0), (86, 0.035), (87, 2.0), (188, 0.1)]}

# ---- config
pr, m = build()
check('config loads: sequences %s' % sorted(m.seqs), set(m.seqs) >= {
    'init', 'stall_1', 'stall_2', 'clear_err', 'check_protection', 'home_begin', 'home_end'})
check('buses are rs485 + nozzle_mcu; main mcu gets no config_transparent',
      set(m.buses) == {'rs485', 'nozzle_mcu'} and pr.objs['mcu'].cfg == []
      and pr.objs['mcu nozzle_mcu'].cfg == ['config_transparent oid=1 release=0'])
check('step rest levels come from the stepper sections: %s' % m.step_rest,
      m.step_rest == {'PB10': 0, 'PB8': 0, 'PB6': 0, 'PB15': 0})

# ---- cold start, no echo
pr.ev['klippy:connect']()
first_bcast = next(t for t, f in WORLD.tx_log if f[1] == 0xff)
sets = [(p, v) for t, p, v in WORLD.pin_log if t < first_bcast]
check('pins driven to address levels before the broadcast: %s' % sets,
      dict(sets) == {'PB9': 0, 'PB10': 0, 'PB7': 1, 'PB8': 0, 'PB5': 0, 'PB6': 1, 'PA1': 1, 'PB15': 1}
      and first_bcast >= 0.2)
check('boards latched 0x81..0x84 in board order',
      [b.addr for b in WORLD.boards.values()] == [0x81, 0x82, 0x83, 0x84])
check('broadcast went to rs485 and the nozzle bus',
      frame(0xff, 0x0e, b'\x01') in WORLD.nozzle_log
      and sum(1 for t, f in WORLD.tx_log if f[1] == 0xff) == 1)
check('pins released after discovery: %s' % WORLD.pins, all(v == 0 for v in WORLD.pins.values()))
check('cold start writes exactly what stock wrote: %s' % writes(), writes() == COLD_WRITES)
check('06 03 sent once to each of the four boards',
      [b.finalized for b in WORLD.boards.values()] == [1, 1, 1, 1])
check('then stall mode 2 for Z, Z1 and extruder only',
      [b.stall for b in WORLD.boards.values()] == [None, None, 2, 2] and WORLD.nozzle.stall == 2)
order = [f for t, f in WORLD.tx_log]
last_param = max(i for i, f in enumerate(order) if f[4] == 0x06)
first_stall = min(i for i, f in enumerate(order) if f[4] == 0x11)
last_query = max(i for i, f in enumerate(order) if f[4] == 0x0e)
first_param = min(i for i, f in enumerate(order) if f[4] == 0x06)
check('order is discovery -> parameters -> stall mode', last_query < first_param and last_param < first_stall)
check('echo auto-detected as absent', m.buses['rs485'].echo is False)

# ---- warm restart: boards keep their values, nothing is written
for b in WORLD.boards.values():
    b.writes.clear()
    b.finalized = 0
pr.ev['klippy:connect']()
check('warm restart: no writes, 06 03 still sent to all four',
      all(not w for w in writes().values())
      and [b.finalized for b in WORLD.boards.values()] == [1, 1, 1, 1])

# ---- G-code sequences
g = pr.objs['gcode'].cmds
WORLD.tx_log.clear()
w0 = Toolhead.waits
g['MOTOR_STALL_MODE'](GCmd(DATA=1))
check('MOTOR_STALL_MODE DATA=1 -> X and Y in mode 1, waits for moves',
      [b.stall for b in WORLD.boards.values()] == [1, 1, 2, 2] and Toolhead.waits == w0 + 1)
g['MOTOR_SEQ'](GCmd(NAME='home_begin'))
check('home_begin sets X position kp to 300', WORLD.boards['x'].params[70] == 300.0)
g['MOTOR_STALL_MODE'](GCmd(DATA=2))
g['MOTOR_SEQ'](GCmd(NAME='check_protection'))
g['MOTOR_SEQ'](GCmd(NAME='home_end'))
check('stall 2, protection check passes on clean boards, home_end puts kp back to 100',
      WORLD.boards['x'].params[70] == 100.0 and WORLD.boards['y'].stall == 2)
WORLD.boards['y'].status = bytes([0, 0, 4, 0, 0, 0, 0, 0])
ok, msg = raises(Err, 'reports', lambda: g['MOTOR_SEQ'](GCmd(NAME='check_protection')))
check('protection check fails homing when a board reports non-zero: "%s"' % msg, ok)
WORLD.boards['y'].status = bytes(8)
n0 = len(WORLD.nozzle_log)
t0 = Clock.t
g['MOTOR_SEQ'](GCmd(NAME='clear_err'))
check('clear_err: five unanswered frames accepted',
      len(WORLD.nozzle_log) == n0 + 1 and Clock.t - t0 >= 0.2)
gc = GCmd(MCU='rs485', HEX='f7 81 04 00 0e 02 80')
g['MOTOR_SEND_RAW'](gc)
check('MOTOR_SEND_RAW get-address -> ' + gc.out[0], gc.out == ['rx: f78104000e8100'])
pr.ev['klippy:disconnect']()
check('port closed on disconnect', WORLD.serial.closed and m.buses['rs485'].ser is None)

# ---- echo
pr, m = build(echo=True)
pr.ev['klippy:connect']()
check('echoing port, rs485_echo auto: detected, stripped, same result as without echo',
      m.buses['rs485'].echo is True and writes() == COLD_WRITES
      and [b.stall for b in WORLD.boards.values()] == [None, None, 2, 2])
pr.objs['gcode'].cmds['MOTOR_STALL_MODE'](GCmd(DATA=1))
gc = GCmd(MCU='rs485', HEX='f781040011011d')
pr.objs['gcode'].cmds['MOTOR_SEND_RAW'](gc)
check('echoing port: stall-mode reply (identical to the request) still read correctly',
      gc.out == ['rx: f781040011011d'] and WORLD.boards['x'].stall == 1)
pr, m = build({'rs485_echo': 'true'}, echo=True)
pr.ev['klippy:connect']()
check('rs485_echo: true on an echoing port works', writes() == COLD_WRITES)
pr, m = build({'rs485_echo': 'false'}, echo=False)
pr.ev['klippy:connect']()
check('rs485_echo: false on a non-echoing port works', writes() == COLD_WRITES)
pr, m = build({'rs485_echo': 'false'}, echo=True)
ok, msg = raises(CfgErr, 'no answer', pr.ev['klippy:connect'])
check('rs485_echo: false on an echoing port is caught at discovery, pins released', ok
      and all(v == 0 for v in WORLD.pins.values()))
ok, msg = raises(CfgErr, 'rs485_echo', lambda: build({'rs485_echo': 'maybe'}))
check('bad rs485_echo value rejected', ok)

# ---- discovery with a late board (cold boot: one board misses the first broadcast)
pr, m = build(late='x')
pr.ev['klippy:connect']()
bc = [t for t, f in WORLD.tx_log if f[1] == 0xff]
check('late board: second broadcast %.1f s after the first, then all four answer'
      % (bc[1] - bc[0]), len(bc) == 2 and bc[1] - bc[0] >= 3.0
      and [b.addr for b in WORLD.boards.values()] == [0x81, 0x82, 0x83, 0x84]
      and writes() == COLD_WRITES)
held = [v for t, p, v in WORLD.pin_log if t <= bc[1]]
check('pins stay at address levels until after the last broadcast', len(held) == 8)
pr, m = build(late='dead')
ok, msg = raises(CfgErr, 'rs485 0x84', pr.ev['klippy:connect'])
check('board that never answers: config error after 3 broadcasts: "%s"' % msg,
      ok and sum(1 for t, f in WORLD.tx_log if f[1] == 0xff) == 3
      and all(v == 0 for v in WORLD.pins.values())
      and all(not w for w in writes().values()))

# ---- read-compare-write
pr, m = build()
WORLD.boards['y'].params[70] = 300.0000001
pr.ev['klippy:connect']()
check('value within 1e-6 relative is left alone', (70, 300.0) not in WORLD.boards['y'].writes)
pr, m = build()
WORLD.boards['z'].params[188] = 0.1          # already right on one board only
pr.ev['klippy:connect']()
exp = dict(COLD_WRITES)
exp['z'] = [(70, 100.0), (86, 0.035), (87, 2.0)]
check('one param already correct on one board: only that write is skipped', writes() == exp)
pr, m = build()
WORLD.boards['x'].params[102] = 3.0          # id stock never wrote
ok, msg = raises(CfgErr, 'param_write_ids', pr.ev['klippy:connect'])
check('mismatch on an id stock never wrote is refused, not written: "%s"' % msg[:70],
      ok and all(pid != 102 for pid, v in WORLD.boards['x'].writes))
pr, m = build(corrupt=True)
ok, msg = raises(CfgErr, 'no answer', pr.ev['klippy:connect'])
check('replies with a bad CRC are not accepted', ok)

# ---- config validation
ok, msg = raises(CfgErr, 'CRC', lambda: build({'seq_stall_1': '\nrs485 f781040011011e'}))
check('frame with a wrong CRC in the config is rejected at load', ok)
ok, msg = raises(CfgErr, 'unknown bus', lambda: build({'seq_stall_1': '\nmcu f781040011011d'}))
check('frame on an unconfigured bus is rejected at load', ok)
ok, msg = raises(CfgErr, 'step_pin', lambda: build({'discovery_pins': '\n81 PB9=0 PC1=0'}))
check('discovery step pin that no stepper owns is rejected at load', ok)
pr, m = build({'discovery': 'False'})
ok, msg = raises(CfgErr, 'no reply', pr.ev['klippy:connect'])
check('discovery: False sends no pin commands and no broadcast', ok and WORLD.pin_log == []
      and all(f[1] != 0xff for t, f in WORLD.tx_log))
print('ALL PASS (%d checks)' % PASSED[0])
