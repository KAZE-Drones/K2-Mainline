# k2_motor: Creality K2 closed-loop motor board control for MAINLINE Klipper.
# Replaces motor_control_wrapper.so. Protocol and capture: backups/MOTOR_PROTOCOL.md.
#
# Two kinds of bus, as found on the stock K2 Plus (HW 140):
#   rs485       host serial port /dev/ttyS5 @ 230400: X/Y/Z/Z1 boards, addr 0x81..0x84
#   <mcu name>  an MCU's transparent UART (mcu/usart_transparent.c in this kit):
#               nozzle_mcu carries the extruder board, addr 0x81
#
# Frame on both: F7 ADDR LEN 00 CMD DATA.. CRC   (total = LEN + 3,
#   CRC-8 poly 0x07 init 0 over LEN..last DATA byte, address not included)
#
# On klippy:connect, in this order:
#   1. address discovery: hold the boards' dir/step pins at their address
#      levels, broadcast FF 0E 01, query 0E 02 per board, release the pins
#   2. parameters: read each configured id, write it only if it differs, then
#      06 03 to every board
#   3. seq_init (stock: stall mode 2 for Z, Z1 and the extruder)
#
# Config:
#   [k2_motor]
#   rs485_serial: /dev/ttyS5         # omit to disable the rs485 bus
#   rs485_baud: 230400
#   rs485_echo: auto                 # auto | true | false: does the port return our own bytes
#   buses: nozzle_mcu                # MCUs that carry config_transparent (may be empty)
#   release_pins:                    # MCUs whose UART pins double as step/stall GPIO
#   timeout_ms: 200
#   noreply_ms: 60                   # wait after a frame that is not answered
#   discovery: True
#   discovery_mcu: mcu               # MCU that owns the dir/step pins below
#   discovery_pins:                  # <addr> <dir pin>=<level> <step pin>=<level>, physical levels
#       81 PB9=0 PB10=0
#       82 PB7=1 PB8=0
#       83 PB5=0 PB6=1
#       84 PA1=1 PB15=1
#   discovery_extra: nozzle_mcu 81   # boards queried but not addressed by pins: <bus> <addr>, ...
#   discovery_settle_ms: 600         # pins set -> broadcast (stock: 0.62 s)
#   discovery_wait_ms: 2300          # broadcast -> first query (stock: 2.3-2.7 s)
#   discovery_query_ms: 60           # reply timeout per address query
#   discovery_rounds: 3              # broadcasts before giving up
#   discovery_retry_ms: 1000         # failed round -> next broadcast
#   params_rs485_81: 70=100, 86=0.028     # <id>=<float>, decimal ids; read, compare, write if different
#   param_write_ids: 70, 86, 87, 188      # ids this module may write; a mismatch on any other id is an error
#   protection_poll_s: 0.5           # 0 = off. While any stepper is enabled, send seq_check_protection's
#                                    # rs485 frames this often; a non-zero status shuts klippy down
#                                    # (motors off). Same frames stock sends, only sent more often.
#   seq_stall_1:                     # one frame per line: <bus> <hex bytes> [noreply] [zero]
#       rs485 f781040011011d         #   noreply: no answer expected   zero: reply payload must be all 0
#
# G-code:
#   MOTOR_SEND_RAW MCU=rs485 HEX=f781... [TIMEOUT=200]   raw frame, prints reply
#   MOTOR_SEQ NAME=stall_1                         run a configured sequence
#   MOTOR_STALL_MODE DATA=1|2                         stock-compatible alias -> seq_stall_N
#
# GPLv3, same as Klipper.
import logging
import os
import struct
import threading
import time

HEADER = 0xF7
BROADCAST = 0xFF
CMD_PARAM = 0x06
CMD_ADDR = 0x0E

DEFAULT_DISCOVERY_PINS = """
81 PB9=0 PB10=0
82 PB7=1 PB8=0
83 PB5=0 PB6=1
84 PA1=1 PB15=1
"""


def crc8(data):
    crc = 0
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = ((crc << 1) ^ 0x07) & 0xFF if crc & 0x80 else (crc << 1) & 0xFF
    return crc


def make_frame(addr, cmd, data=b''):
    body = bytes([len(data) + 3, 0x00, cmd]) + bytes(data)
    return bytes([HEADER, addr]) + body + bytes([crc8(body)])


def frame_ok(frame):
    return (len(frame) >= 5 and frame[0] == HEADER and len(frame) == frame[2] + 3
            and crc8(frame[2:-1]) == frame[-1])


def split_frames(buf):
    # Return (list of complete frames, bytes consumed)
    frames = []
    pos = 0
    while True:
        start = buf.find(bytes([HEADER]), pos)
        if start < 0 or len(buf) - start < 3:
            break
        total = buf[start + 2] + 3
        if len(buf) - start < total:
            break
        frames.append(bytes(buf[start:start + total]))
        pos = start + total
    return frames, pos


def floats_close(a, b, rel=1e-6):
    return abs(a - b) <= rel * max(abs(a), abs(b), 1e-30) or a == b


class TransparentBus:
    def __init__(self, printer, mcu, release):
        self.printer = printer
        self.mcu = mcu
        self.release = 1 if release else 0
        self.oid = mcu.create_oid()
        self.send_cmd = None
        mcu.register_config_callback(self._build_config)

    def _build_config(self):
        self.mcu.add_config_cmd("config_transparent oid=%d release=%d"
                                % (self.oid, self.release))
        cq = self.mcu.alloc_command_queue()
        self.send_cmd = self.mcu.lookup_query_command(
            "transparent_send oid=%c write=%*s timeout_ms=%u",
            "transparent_response oid=%c read=%*s",
            oid=self.oid, cq=cq, is_async=True)

    def connect(self):
        pass

    def disconnect(self):
        pass

    def xfer(self, data, timeout_ms):
        if len(data) > 60:
            raise self.printer.command_error("k2_motor: frame > 60 bytes")
        params = self.send_cmd.send([self.oid, list(data), timeout_ms])
        return bytes(params['read'])


class HostSerialBus:
    # RS485 on a host UART. Half duplex, one request then at most one reply.
    # echo: True = the port returns our own bytes first, False = it does not,
    # None = not known yet (rs485_echo: auto).
    def __init__(self, printer, port, baud, echo):
        self.printer = printer
        self.reactor = printer.get_reactor()
        self.port = port
        self.baud = baud
        self.echo = echo
        self.ser = None

    def connect(self):
        import serial
        try:
            self.ser = serial.Serial(self.port, self.baud, timeout=0, write_timeout=0.5)
        except (OSError, serial.SerialException) as e:
            raise self.printer.config_error(
                "k2_motor: unable to open %s: %s" % (self.port, e))

    def disconnect(self):
        if self.ser is not None:
            try:
                self.ser.close()
            except Exception:
                pass
            self.ser = None

    def _read_frames(self, want, deadline):
        buf = bytearray()
        frames = []
        while True:
            chunk = self.ser.read(64)
            if chunk:
                buf.extend(chunk)
                frames, _ = split_frames(buf)
                if len(frames) >= want:
                    return frames, bytes(buf)
                continue
            now = self.reactor.monotonic()
            if now >= deadline:
                return frames, bytes(buf)
            self.reactor.pause(now + 0.002)

    def xfer(self, data, timeout_ms):
        if self.ser is None:
            raise self.printer.command_error("k2_motor: rs485 port not open")
        data = bytes(data)
        self.ser.reset_input_buffer()
        self.ser.write(data)
        self.ser.flush()
        deadline = self.reactor.monotonic() + timeout_ms / 1000.
        if self.echo is False:
            frames, raw = self._read_frames(1, deadline)
            return frames[0] if frames else raw
        if self.echo:
            frames, raw = self._read_frames(2, deadline)
            if frames and frames[0] == data:
                return frames[1] if len(frames) > 1 else b''
            return frames[0] if frames else raw
        # Echo not known yet. An echo arrives before any reply, so a first frame
        # that differs from the request settles "no echo". A first frame equal
        # to the request is an echo only if a second frame follows it (a board
        # may legitimately answer with the same bytes, e.g. stall mode).
        frames, raw = self._read_frames(2, deadline)
        if not frames:
            return raw
        if frames[0] != data:
            self.echo = False
            logging.info("k2_motor: rs485 echo detection: no echo")
            return frames[0]
        if len(frames) > 1:
            self.echo = True
            logging.info("k2_motor: rs485 echo detection: port echoes, stripping it")
            return frames[1]
        return frames[0]


class K2Motor:
    def __init__(self, config):
        self.printer = config.get_printer()
        self.reactor = self.printer.get_reactor()
        self.timeout_ms = config.getint('timeout_ms', 200, minval=1, maxval=60000)
        self.noreply_ms = config.getint('noreply_ms', 60, minval=1, maxval=60000)
        bus_names = [n.strip() for n in config.get('buses', '').split(',') if n.strip()]
        release = {n.strip() for n in config.get('release_pins', '').split(',') if n.strip()}
        self.buses = {}
        for name in bus_names:
            if name == 'rs485':
                raise config.error("k2_motor: 'rs485' is set with rs485_serial, not buses")
            self.buses[name] = TransparentBus(self.printer, self._lookup_mcu(name),
                                              name in release)
        rs485_serial = config.get('rs485_serial', None)
        rs485_baud = config.getint('rs485_baud', 230400, minval=1200)
        echo_opt = config.get('rs485_echo', 'auto').strip().lower()
        if echo_opt not in ('auto', 'true', 'false'):
            raise config.error("k2_motor: rs485_echo must be auto, true or false")
        echo = {'auto': None, 'true': True, 'false': False}[echo_opt]
        if rs485_serial:
            self.buses['rs485'] = HostSerialBus(self.printer, rs485_serial, rs485_baud, echo)
        if not self.buses:
            raise config.error("k2_motor: no bus configured (rs485_serial and/or buses)")
        self._read_discovery(config)
        self._read_params(config)
        self._read_seqs(config)
        self.poll_s = config.getfloat('protection_poll_s', 0., minval=0., maxval=10.)
        self.poll_frames = [(b, f) for b, f, fl in self.seqs.get('check_protection', [])
                            if b == 'rs485' and 'zero' in fl]
        self.lock = threading.Lock()
        self.poll_active = False
        self.poll_stop = True
        self.poll_resume = 0.
        self.printer.register_event_handler('klippy:ready', self._on_ready)
        self.printer.register_event_handler('klippy:connect', self._on_connect)
        self.printer.register_event_handler('klippy:disconnect', self._on_disconnect)
        gcode = self.printer.lookup_object('gcode')
        gcode.register_command('MOTOR_SEND_RAW', self.cmd_SEND,
                               desc="Send a raw frame to the K2 motor boards")
        gcode.register_command('MOTOR_SEQ', self.cmd_SEQ,
                               desc="Run a configured k2_motor frame sequence")
        gcode.register_command('MOTOR_POLL', self.cmd_POLL,
                               desc="MOTOR_POLL PAUSE=<s>: suspend the protection poll (stall homing)")
        gcode.register_command('MOTOR_STALL_MODE', self.cmd_STALL,
                               desc="Stock-compatible stall mode switch")

    def _lookup_mcu(self, name):
        return self.printer.lookup_object('mcu' if name == 'mcu' else 'mcu ' + name)

    # ---------------- config parsing ----------------
    def _read_discovery(self, config):
        self.discovery = config.getboolean('discovery', True)
        self.disc_settle_ms = config.getint('discovery_settle_ms', 600, minval=0)
        self.disc_wait_ms = config.getint('discovery_wait_ms', 2300, minval=0)
        self.disc_query_ms = config.getint('discovery_query_ms', 60, minval=1)
        self.disc_rounds = config.getint('discovery_rounds', 3, minval=1, maxval=3)
        self.disc_retry_ms = config.getint('discovery_retry_ms', 1000, minval=0)
        self.disc_restore_dir = config.getboolean('discovery_restore_dir', True)
        self.disc_boards = []      # (addr, dir_pin, dir_level, step_pin, step_level)
        self.disc_extra = []       # (bus, addr)
        self.disc_mcu = None
        self.set_pin_cmd = None
        self.step_rest = {}
        if not self.discovery:
            return
        if 'rs485' not in self.buses:
            raise config.error("k2_motor: discovery needs rs485_serial")
        for line in config.get('discovery_pins', DEFAULT_DISCOVERY_PINS).split('\n'):
            line = line.split('#', 1)[0].strip()
            if not line:
                continue
            try:
                addr_s, dir_s, step_s = line.split()
                addr = int(addr_s, 16)
                dir_pin, dir_lvl = dir_s.split('=')
                step_pin, step_lvl = step_s.split('=')
                dir_lvl, step_lvl = int(dir_lvl), int(step_lvl)
                if dir_lvl not in (0, 1) or step_lvl not in (0, 1):
                    raise ValueError
            except ValueError:
                raise config.error("k2_motor: bad discovery_pins line '%s'" % line)
            self.disc_boards.append((addr, dir_pin, dir_lvl, step_pin, step_lvl))
        for item in config.get('discovery_extra', '').split(','):
            item = item.strip()
            if not item:
                continue
            try:
                bus, addr_s = item.split()
                addr = int(addr_s, 16)
            except ValueError:
                raise config.error("k2_motor: bad discovery_extra entry '%s'" % item)
            if bus not in self.buses:
                raise config.error("k2_motor discovery_extra: unknown bus '%s'" % bus)
            self.disc_extra.append((bus, addr))
        mcu_name = config.get('discovery_mcu', 'mcu')
        self.disc_mcu = self._lookup_mcu(mcu_name)
        self.disc_mcu.register_config_callback(self._build_discovery_cmd)
        # Rest level of each step pin = how the stepper that owns it configures it
        ppins = self.printer.lookup_object('pins')
        inverted = {}
        for prefix in ('stepper', 'extruder'):
            for sec in config.get_prefix_sections(prefix):
                desc = sec.get('step_pin', None)
                if desc is None:
                    continue
                p = ppins.parse_pin(desc, can_invert=True)
                if p['chip_name'] == mcu_name:
                    inverted[p['pin']] = 1 if p['invert'] else 0
        for addr, dir_pin, dir_lvl, step_pin, step_lvl in self.disc_boards:
            if step_pin not in inverted:
                raise config.error(
                    "k2_motor: discovery step pin %s is not the step_pin of any stepper"
                    % step_pin)
            self.step_rest[step_pin] = inverted[step_pin]

    def _build_discovery_cmd(self):
        self.set_pin_cmd = self.disc_mcu.lookup_command("set_digital_out pin=%u value=%c")

    def _read_params(self, config):
        self.params = []           # (bus, addr, [(id, value)])
        for opt in config.get_prefix_options('params_'):
            try:
                bus, addr_s = opt[len('params_'):].rsplit('_', 1)
                addr = int(addr_s, 16)
            except ValueError:
                raise config.error("k2_motor: option '%s' is not params_<bus>_<addr>" % opt)
            if bus not in self.buses:
                raise config.error("k2_motor %s: unknown bus '%s'" % (opt, bus))
            items = []
            for part in config.get(opt).replace('\n', ',').split(','):
                part = part.split('#', 1)[0].strip()
                if not part:
                    continue
                try:
                    pid_s, val_s = part.split('=')
                    pid, val = int(pid_s), float(val_s)
                    if not 0 <= pid <= 255:
                        raise ValueError
                except ValueError:
                    raise config.error("k2_motor %s: bad entry '%s'" % (opt, part))
                items.append((pid, val))
            self.params.append((bus, addr, items))
        self.params.sort(key=lambda p: (p[0] != 'rs485', p[0], p[1]))
        ids = config.get('param_write_ids', '')
        try:
            self.param_write_ids = {int(i) for i in ids.replace('\n', ',').split(',') if i.strip()}
        except ValueError:
            raise config.error("k2_motor: bad param_write_ids")

    def _read_seqs(self, config):
        # Sequences: seq_<name> options, lines of "<bus> <hex> [noreply] [zero]"
        self.seqs = {}
        for opt in config.get_prefix_options('seq_'):
            frames = []
            for line in config.get(opt).split('\n'):
                line = line.split('#', 1)[0].strip()
                if not line:
                    continue
                parts = line.split()
                bus, rest = parts[0], parts[1:]
                flags = set()
                while rest and rest[-1].lower() in ('noreply', 'zero'):
                    flags.add(rest.pop().lower())
                if bus not in self.buses:
                    raise config.error("k2_motor %s: unknown bus '%s'" % (opt, bus))
                try:
                    data = bytes.fromhex(''.join(rest))
                except ValueError:
                    raise config.error("k2_motor %s: bad hex in '%s'" % (opt, line))
                if not frame_ok(data):
                    raise config.error(
                        "k2_motor %s: frame '%s' fails the length/CRC check"
                        % (opt, data.hex()))
                frames.append((bus, data, flags))
            self.seqs[opt[len('seq_'):]] = frames

    # ---------------- transport helpers ----------------
    def _xfer(self, bus, data, timeout_ms):
        # one exchange at a time: the poll thread shares the rs485 port
        while not self.lock.acquire(False):
            self.reactor.pause(self.reactor.monotonic() + 0.003)
        try:
            reply = self.buses[bus].xfer(data, timeout_ms)
        finally:
            self.lock.release()
        logging.info("k2_motor %s tx=%s rx=%s", bus, data.hex(), reply.hex())
        return reply

    # ---------------- protection poll ----------------
    # Runs in its own thread with plain blocking serial I/O, so the reactor (step generation,
    # homing) never waits on it. The reactor only keeps the "motors enabled" flag current.
    def _on_ready(self):
        if not (self.poll_s and self.poll_frames) or self.printer.lookup_object('mcu').is_fileoutput():
            return
        self.poll_stop = False
        self.reactor.register_timer(self._poll_flag, self.reactor.monotonic() + 1.)
        t = threading.Thread(target=self._poll_thread, name='k2_motor_poll')
        t.daemon = True
        t.start()

    def _poll_flag(self, eventtime):
        if self.printer.is_shutdown():
            self.poll_stop = True
            return self.reactor.NEVER
        st = self.printer.lookup_object('stepper_enable').get_status(eventtime)['steppers']
        self.poll_active = any(st.values())
        return eventtime + 0.5

    def _poll_one(self, ser, frame):
        ser.reset_input_buffer()
        ser.write(frame)
        buf = bytearray()
        end = time.time() + 0.04
        while time.time() < end:
            chunk = ser.read(64)
            if chunk:
                buf.extend(chunk)
                frames, _ = split_frames(buf)
                frames = [f for f in frames if f != frame]      # drop an echo
                if frames:
                    return frames[0]
            else:
                time.sleep(0.003)
        return b''

    def _poll_thread(self):
        bad = 0
        while not self.poll_stop:
            time.sleep(self.poll_s)
            ser = getattr(self.buses.get('rs485'), 'ser', None)
            if not self.poll_active or ser is None or time.time() < self.poll_resume:
                bad = 0
                continue
            hit = None
            for bus, frame in self.poll_frames:
                if self.poll_stop or not self.lock.acquire(True, 1.0):
                    break
                try:
                    reply = self._poll_one(ser, frame)
                except Exception:
                    reply = b''
                finally:
                    self.lock.release()
                # no or damaged answer is not evidence of a fault
                if (frame_ok(reply) and reply[1] == frame[1] and reply[4] == frame[4]
                        and any(reply[5:-1])):
                    hit = (frame[1], reply[5:-1].hex())
                    break
            bad = bad + 1 if hit else 0
            if bad >= 2:
                msg = ("k2_motor: board 0x%02x reports protection %s during motion"
                       " (collision or overload)" % hit)
                self.reactor.register_async_callback(
                    lambda e, m=msg: self.printer.invoke_shutdown(m))
                return

    def _query(self, bus, frame, error, what, tries=1):
        # Send a frame that must be answered; return the reply payload (after CMD).
        # tries > 1 only for pure reads (param read 06 02): a missing or garbled answer is sent
        # again. 2026-11-13: board 0x84 once answered its first read after a host watchdog reset
        # with 40 bytes of noise; the same read was clean on the next klippy restart.
        for attempt in range(tries):
            reply = self._xfer(bus, frame, self.timeout_ms)
            ok = bool(reply) and frame_ok(reply) and reply[1] == frame[1] and reply[4] == frame[4]
            if ok:
                return reply[5:-1]
            if attempt + 1 < tries:
                logging.info("k2_motor: %s on %s: %s reply, reading again", what, bus,
                             'garbled' if reply else 'no')
                self._sleep_ms(50)
        if not reply:
            raise error("k2_motor: no reply on %s for %s (%s)" % (bus, what, frame.hex()))
        raise error("k2_motor: bad reply on %s for %s (%s): %s"
                    % (bus, what, frame.hex(), reply.hex()))

    def _sleep_ms(self, ms):
        if ms > 0:
            self.reactor.pause(self.reactor.monotonic() + ms / 1000.)

    # ---------------- connect: discovery, params, init ----------------
    def _on_connect(self):
        if self.printer.lookup_object('mcu').is_fileoutput():
            # klippy batch mode (-o): no hardware to talk to
            return
        for bus in self.buses.values():
            bus.connect()
        error = self.printer.config_error
        if self.discovery:
            self._discover(error)
        self._sync_params(error)
        if self.seqs.get('init'):
            self._run('init', error)

    def _on_disconnect(self):
        self.poll_stop = True
        for bus in self.buses.values():
            bus.disconnect()

    def _set_pin(self, pin, value):
        self.set_pin_cmd.send([pin, value])

    def _discover(self, error):
        # Stock: set the dir/step pins, FF 0E 01 broadcast, 0E 02 per board,
        # second broadcast if a board stays silent, then put the pins back.
        targets = [('rs485', b[0]) for b in self.disc_boards] + list(self.disc_extra)
        bcast = make_frame(BROADCAST, CMD_ADDR, b'\x01')
        bcast_buses = ['rs485'] + sorted({bus for bus, _ in self.disc_extra if bus != 'rs485'})
        missing = list(targets)
        try:
            for addr, dir_pin, dir_lvl, step_pin, step_lvl in self.disc_boards:
                self._set_pin(dir_pin, dir_lvl)
                self._set_pin(step_pin, step_lvl)
            self._sleep_ms(self.disc_settle_ms)
            for rnd in range(self.disc_rounds):
                if rnd:
                    self._sleep_ms(self.disc_retry_ms)
                for bus in bcast_buses:
                    self._xfer(bus, bcast, self.noreply_ms)
                self._sleep_ms(self.disc_wait_ms)
                missing = []
                for bus, addr in targets:
                    reply = self._xfer(bus, make_frame(addr, CMD_ADDR, b'\x02'),
                                       self.disc_query_ms)
                    if not (frame_ok(reply) and reply[1] == addr and reply[4] == CMD_ADDR
                            and reply[5:-1] == bytes([addr])):
                        missing.append((bus, addr))
                logging.info("k2_motor: discovery round %d: %d of %d boards answered",
                             rnd + 1, len(targets) - len(missing), len(targets))
                if not missing:
                    break
        finally:
            # Step pins back to the level their stepper configured. Dir pins go
            # back to 0, the level config_stepper leaves them at: the MCU's
            # stepper code toggles dir relative to that, so it must not be left
            # at the address level.
            for addr, dir_pin, dir_lvl, step_pin, step_lvl in self.disc_boards:
                self._set_pin(step_pin, self.step_rest[step_pin])
                if self.disc_restore_dir:
                    self._set_pin(dir_pin, 0)
        if missing:
            msg = ("k2_motor: no answer to the address query from %s after %d broadcasts"
                   % (', '.join('%s 0x%02x' % m for m in missing), self.disc_rounds))
            # 2026-11-13: after the extruder has moved, a host-only RESTART leaves nozzle_mcu
            # running its old config and the board behind its transparent bus (0x81) stops
            # answering; FIRMWARE_RESTART fixes it. For boards behind an MCU bus, ask for one
            # firmware restart by ourselves (at most once per AUTO_FW_GUARD_S, so a board that
            # is really gone still ends in this error instead of a restart loop). rs485 boards
            # are not reset by a firmware restart, so they never trigger it.
            if any(bus != 'rs485' for bus, _ in missing) and self._auto_fw_allowed():
                logging.info("%s: requesting a firmware restart", msg)
                self.printer.request_exit('firmware_restart')
                raise error(msg + " (firmware restart requested automatically)")
            raise error(msg)

    AUTO_FW_GUARD = "/tmp/k2_motor_auto_firmware_restart"
    AUTO_FW_GUARD_S = 120.

    def _auto_fw_allowed(self):
        try:
            if time.time() - os.path.getmtime(self.AUTO_FW_GUARD) < self.AUTO_FW_GUARD_S:
                logging.info("k2_motor: automatic firmware restart already tried in the last"
                             " %.0f s, not again", self.AUTO_FW_GUARD_S)
                return False
        except OSError:
            pass
        try:
            with open(self.AUTO_FW_GUARD, 'w') as f:
                f.write("%.0f\n" % time.time())
        except OSError:
            logging.exception("k2_motor: cannot write %s", self.AUTO_FW_GUARD)
            return False
        return True

    def _sync_params(self, error):
        for bus, addr, items in self.params:
            for pid, want in items:
                what = "board 0x%02x param %d" % (addr, pid)
                data = self._query(bus, make_frame(addr, CMD_PARAM, bytes([0x02, pid])),
                                   error, "read " + what, tries=3)
                if len(data) != 4:
                    raise error("k2_motor: %s on %s is not a float32 (%s)"
                                % (what, bus, data.hex() or 'empty'))
                have = struct.unpack('<f', data)[0]
                want32 = struct.unpack('<f', struct.pack('<f', want))[0]
                if floats_close(have, want32):
                    continue
                if pid not in self.param_write_ids:
                    raise error(
                        "k2_motor: %s on %s reads %g, config wants %g, and id %d is not in"
                        " param_write_ids; refusing to write it" % (what, bus, have, want, pid))
                logging.info("k2_motor: %s on %s: %g -> %g", what, bus, have, want)
                data = self._query(
                    bus, make_frame(addr, CMD_PARAM, bytes([0x01, pid]) + struct.pack('<f', want)),
                    error, "write " + what)
                if len(data) != 4 or not floats_close(struct.unpack('<f', data)[0], want32):
                    raise error("k2_motor: %s on %s did not take %g (board answered %s)"
                                % (what, bus, want, data.hex() or 'empty'))
            # Stock ends every board's parameter pass with 06 03, writes or not
            data = self._query(bus, make_frame(addr, CMD_PARAM, b'\x03'), error,
                               "06 03 to board 0x%02x" % addr)
            if data != b'\x01':
                logging.info("k2_motor: board 0x%02x on %s answered 06 03 with %s (stock saw 01)",
                             addr, bus, data.hex())

    # ---------------- sequences ----------------
    def _run(self, name, error):
        for bus, frame, flags in self.seqs[name]:
            if 'noreply' in flags:
                # Stock sends these, waits ~55 ms, gets nothing and carries on
                self._xfer(bus, frame, self.noreply_ms)
                continue
            data = self._query(bus, frame, error, "seq_%s" % name)
            if 'zero' in flags and any(data):
                raise error("k2_motor: board 0x%02x on %s reports %s for seq_%s"
                            % (frame[1], bus, data.hex(), name))

    def _idle(self):
        # Never talk to the boards while steps are being generated
        self.printer.lookup_object('toolhead').wait_moves()

    def run_seq(self, name):
        if name not in self.seqs:
            raise self.printer.command_error("k2_motor: no sequence 'seq_%s'" % name)
        self._idle()
        self._run(name, self.printer.command_error)

    def cmd_SEND(self, gcmd):
        bus = gcmd.get('MCU', 'rs485' if 'rs485' in self.buses else 'mcu')
        if bus not in self.buses:
            raise gcmd.error("Unknown bus '%s'" % bus)
        try:
            data = bytes.fromhex(gcmd.get('HEX').replace(' ', ''))
        except ValueError:
            raise gcmd.error("HEX is not valid hex")
        timeout = gcmd.get_int('TIMEOUT', self.timeout_ms, minval=1)
        self._idle()
        reply = self._xfer(bus, data, timeout)
        gcmd.respond_info("rx: %s" % (reply.hex() or "<timeout>"))

    def cmd_SEQ(self, gcmd):
        self.run_seq(gcmd.get('NAME'))

    def cmd_POLL(self, gcmd):
        # A stall-homing touch sets a board's protection flag for a moment; that is expected.
        # The pause ends by itself, so a failed home cannot leave the poll off.
        self.poll_resume = time.time() + gcmd.get_float('PAUSE', 0., minval=0., maxval=120.)

    def cmd_STALL(self, gcmd):
        self.run_seq('stall_%d' % gcmd.get_int('DATA'))


def load_config(config):
    return K2Motor(config)
