# k2_belt: Creality K2 Plus automatic belt tensioners for MAINLINE Klipper.
# Port of Creality's klippy/extras/belt_mdl.py (stock firmware 1.1.7.0). Protocol, the stock run this
# follows and what is not known: backups/BELT_TENSIONER.md.
#
# Each belt has a tension module (a slider that moves the idler, a strain gauge that measures the pull)
# with its own small controller board ("X" / "Y", 24 V) by the stepper driver boards. They answer on the
# motor RS485 bus, which k2_motor owns:
#   0x21 = X belt (stock mdlx), 0x22 = Y belt (stock mdly). Frame and CRC as the motor boards.
#     CMD 00                  -> 4 bytes: hardware version (2), software version (2)
#     CMD 02 [03]             -> [03] + 3 x 32 bit big endian: slider position (units), strain gauge ADC
#                                at calibration point 1 (140 N), ADC at calibration point 2 (160 N)
#     CMD 04 [03] + 12 bytes  writes those three values; echoed (stock rewrites them after every set)
#     CMD 06                  -> strain gauge ADC, 32 bit big endian (signed)
#     CMD 08 [dir] + 32 bit   moves the slider by that many units (dir 1 = tighten); echoed
#   Tension (N) is the straight line through (ADC1, 140 N) and (ADC2, 160 N), as stock.
# Around the belt runs stock also sends CMD 05 [02] / [01] to the X/Y motor boards (stock
# MOTOR_CONTROL NUM=1/2 DATA=2/1, no reply; meaning not known). Same frames here.
#
# Config:
#   [k2_belt mdlx]
#   addr: 21                  # hex, like k2_motor
#   target_n: 140             # stock ch_best_n (BELT_TENSION uses MDL_N=140)
#   test_error: 0.15          # stock ch_best_error: BELT_MDL_TEST pass band
#   accept: 0.02              # stock: BELT_MDL_SET stops inside target +-2 %, never loosens
#   max_n: 175                # port: abort above this tension (stock only above 600 N)
#   max_run_units: 400        # port: slider travel limit per BELT_MDL_SET (stock: 200 tries, no limit)
#   max_place: 4500           # port: never drive the stored slider position past this
#   stall_units: 150          # port: abort when this much tightening raised the pull < 1 N
#   motor_boards: 81, 82      # boards that get stock's CMD 05 frames; empty = do not send them
#   safe_x: 225               # stock box.cfg safe_pos_x/y: head position for the belt runs
#   safe_y: 345
#   min_bed_z: 300            # port: BELT_MDL_SET only with the bed this low (G28 X Y puts it at 348)
#   belt_run_dist: 200        # stock FORCE_MOVE DISTANCE
#   belt_run_speed: 60        # stock FORCE_MOVE VELOCITY
#   belt_run_accel: 500       # port: stock used 0 (instant start and stop)
#
# G-code (stock names):
#   BELT_MDL_INFO MDL_NAME=mdlx           read only: versions, stored values, tension now
#   BELT_MDL_TEST MDL_NAME=mdlx           read only: tension inside target_n +- test_error?
#   BELT_MDL_SET MDL_NAME=mdlx [MDL_N=140] stock algorithm; needs X/Y/Z homed, bed low (use BELT_TENSION)
# Not ported, never sent: BELT_MDL_CALI (rewrites the factory strain gauge calibration) and
# BELT_MDL_MOVE (absolute slider moves, can loosen).
#
# GPLv3, same as Klipper.
import logging
import struct

from . import k2_motor

CMD_VERSION = 0x00
CMD_READ_STORED = 0x02
CMD_WRITE_STORED = 0x04
CMD_ADC = 0x06
CMD_MOVE = 0x08
CMD_MOTOR_CONTROL = 0x05
STORED_ID = 0x03            # stock reads and writes "3 values" every time
MOVE_S_PER_UNIT = 0.0132    # stock waits this long per slider unit after a move
CAL_N = (140., 160.)        # stock adjustnum1/2: tension at the two calibration ADC values
MAX_TRIES = 200             # stock run_tension gives up after 200 adjustments
READ_TRIES = 3              # stock's RS485 layer retries a frame up to 3 times
MOVE_SETTLE_S = 0.05        # port: extra wait after a move (2026-11-12: a read 66 ms after a 5-unit
                            # move went unanswered)


def u32(b):
    return struct.unpack('>I', bytes(b))[0]


def s32(b):
    return struct.unpack('>i', bytes(b))[0]


def stock_step(n, tension, target):
    # Creality's run_tension step size for try n (1-based): big steps far from the target, shrinking
    # with every try so a non-linear lead screw cannot make it oscillate.
    aim = int(min(abs(target - tension), 10.)) + 2
    if aim > n:
        aim -= n
    elif n > 110:
        aim = 1
    elif n > 70:
        aim = 2
    elif n > 50:
        aim = 3
    elif n > 40:
        aim = 4
    elif n > 20:
        if aim > n - 20:
            aim = aim + 20 - n
    return aim


class K2Belt:
    def __init__(self, config):
        self.printer = config.get_printer()
        self.reactor = self.printer.get_reactor()
        self.name = config.get_name().split()[-1]
        try:
            self.addr = int(config.get('addr'), 16)
        except ValueError:
            raise config.error("k2_belt %s: addr must be hex, e.g. 21" % self.name)
        self.target_n = config.getfloat('target_n', 140., minval=100., maxval=160.)
        self.test_error = config.getfloat('test_error', 0.15, minval=0.001, maxval=1.)
        self.accept = config.getfloat('accept', 0.02, minval=0.001, maxval=0.1)
        self.max_n = config.getfloat('max_n', 175., minval=100., maxval=300.)
        self.max_run_units = config.getint('max_run_units', 400, minval=1, maxval=5000)
        self.max_place = config.getint('max_place', 4500, minval=1)
        self.stall_units = config.getint('stall_units', 150, minval=10)
        boards = config.get('motor_boards', '81, 82')
        try:
            self.motor_boards = [int(b, 16) for b in boards.replace(',', ' ').split()]
        except ValueError:
            raise config.error("k2_belt %s: motor_boards must be hex addresses" % self.name)
        self.safe_x = config.getfloat('safe_x', 225.)
        self.safe_y = config.getfloat('safe_y', 345.)
        self.min_bed_z = config.getfloat('min_bed_z', 300.)
        self.run_dist = config.getfloat('belt_run_dist', 200., minval=0., maxval=250.)
        self.run_speed = config.getfloat('belt_run_speed', 60., above=0., maxval=100.)
        self.run_accel = config.getfloat('belt_run_accel', 500., minval=0., maxval=5000.)
        self.k2 = self.printer.load_object(config, 'k2_motor')
        self.gcode = self.printer.lookup_object('gcode')
        # last values read from the module
        self.version = None
        self.place = None
        self.cal_raw = None
        self.slope = self.intercept = None
        self.adc = None
        self.tension = None
        self.run_units = 0
        for cmd, fn, desc in (
                ('BELT_MDL_INFO', self.cmd_INFO, "Read a belt tension module (no motion)"),
                ('BELT_MDL_TEST', self.cmd_TEST, "Is the belt tension inside the stock band?"),
                ('BELT_MDL_SET', self.cmd_SET, "Tighten a belt to MDL_N newtons (stock algorithm)")):
            self.gcode.register_mux_command(cmd, 'MDL_NAME', self.name, fn, desc=desc)

    # ---------------- bus ----------------
    def _error(self, msg):
        return self.printer.command_error("belt %s (0x%02x): %s" % (self.name, self.addr, msg))

    def _query(self, cmd, data=b'', what='', timeout_ms=500, tries=1):
        # Reads may be retried (stock's RS485 layer retries every frame up to 3 times). Moves and writes
        # are sent once: a lost echo does not say whether the module acted.
        frame = k2_motor.make_frame(self.addr, cmd, data)
        for attempt in range(1, tries + 1):
            reply = self.k2._xfer('rs485', frame, timeout_ms)
            if reply:
                break
            logging.info("k2_belt %s: no answer to %s, try %d of %d", self.name, what, attempt, tries)
        if not reply:
            raise self._error("no answer to %s after %d tries (sent %s)" % (what, tries, frame.hex()))
        if not k2_motor.frame_ok(reply) or reply[1] != self.addr or reply[4] != cmd:
            raise self._error("bad answer to %s: sent %s, got %s" % (what, frame.hex(), reply.hex()))
        if reply[3] != 0:
            raise self._error("status 0x%02x in the answer to %s: %s" % (reply[3], what, reply.hex()))
        return bytes(reply[5:-1])

    def _idle(self):
        # never talk on the bus while steps are being generated
        self.printer.lookup_object('toolhead').wait_moves()

    def _read_version(self):
        d = self._query(CMD_VERSION, what='read version', tries=READ_TRIES)
        if len(d) != 4:
            raise self._error("version answer is %d bytes: %s" % (len(d), d.hex()))
        self.version = (d[:2].hex(), d[2:].hex())

    def _read_stored(self):
        d = self._query(CMD_READ_STORED, bytes([STORED_ID]), what='read stored values',
                        tries=READ_TRIES)
        if len(d) != 13 or d[0] != STORED_ID:
            raise self._error("stored values answer is not 03 + 12 bytes: %s" % d.hex())
        place = u32(d[1:5])
        if place == 0xFFFFFFFF or u32(d[5:9]) in (0, 0xFFFFFFFF) or u32(d[9:13]) in (0, 0xFFFFFFFF):
            raise self._error("strain gauge not calibrated (stock key714/720): %s" % d.hex())
        adc1, adc2 = s32(d[5:9]), s32(d[9:13])
        if adc1 == adc2:
            raise self._error("both calibration points have ADC %d" % adc1)
        self.place = place
        self.cal_raw = d[5:13]
        self.slope = (CAL_N[1] - CAL_N[0]) / (adc2 - adc1)
        self.intercept = CAL_N[0] - adc1 * self.slope
        return d

    def _read_tension(self, limit=False):
        d = self._query(CMD_ADC, what='read strain gauge', tries=READ_TRIES)
        if len(d) != 4:
            raise self._error("strain gauge answer is %d bytes: %s" % (len(d), d.hex()))
        self.adc = s32(d)
        self.tension = self.adc * self.slope + self.intercept
        if self.tension > 600. or self.tension < -300.:
            raise self._error("tension %.1f N is impossible (stock key716/717)" % self.tension)
        if limit and self.tension > self.max_n:
            raise self._error("tension %.1f N is above max_n %.0f N; stopped" % (self.tension, self.max_n))
        return self.tension

    def _move(self, units):
        # tighten only: stock BELT_MDL_SET never moves the slider back
        if self.run_units + units > self.max_run_units:
            raise self._error("would move the slider %d units in this run (max_run_units %d); stopped"
                              % (self.run_units + units, self.max_run_units))
        if self.place + units > self.max_place:
            raise self._error("slider position would reach %d (max_place %d); stopped"
                              % (self.place + units, self.max_place))
        data = bytes([1]) + struct.pack('>I', units)
        echo = self._query(CMD_MOVE, data, what='move slider', timeout_ms=1000)
        if echo != data:
            raise self._error("move %s echoed as %s" % (data.hex(), echo.hex()))
        self.reactor.pause(self.reactor.monotonic() + units * MOVE_S_PER_UNIT + MOVE_SETTLE_S)
        self.place += units
        self.run_units += units

    def _motor_control(self, value):
        # stock MOTOR_CONTROL NUM=1/2 DATA=value: the boards do not answer
        for b in self.motor_boards:
            reply = self.k2._xfer('rs485', k2_motor.make_frame(b, CMD_MOTOR_CONTROL, bytes([value])),
                                  self.k2.noreply_ms)
            if reply:
                logging.info("k2_belt: board 0x%02x answered 05 %02x with %s", b, value, reply.hex())

    # ---------------- stock algorithm ----------------
    def _run_tension(self, gcmd, target):
        lo, hi = target * (1. - self.accept), target * (1. + self.accept)
        mark_t, mark_u = self.tension, self.run_units
        for n in range(1, MAX_TRIES + 1):
            aim = stock_step(n, self.tension, target)
            if self.tension > hi:
                self._read_tension(limit=True)
                return True       # above the band: stock accepts it and does not loosen
            if self.tension >= lo:
                return True
            self._move(aim)
            self._read_tension(limit=True)
            logging.info("k2_belt %s: try %d +%d units -> %.2f N (place %d)",
                         self.name, n, aim, self.tension, self.place)
            if self.tension > mark_t + 1.:
                mark_t, mark_u = self.tension, self.run_units
            elif self.run_units - mark_u >= self.stall_units:
                raise self._error("%d units of tightening raised the pull less than 1 N (%.1f N);"
                                  " stopped" % (self.run_units - mark_u, self.tension))
        return False

    def _belt_run(self, gcmd):
        # Stock: MOTOR_CONTROL 2, 0.3 s, FORCE_MOVE x -200 / y +200 / x +200 / y -200 at 60 mm/s,
        # MOTOR_CONTROL 1, M84. With the head at safe_x/safe_y this runs it X-100..+100, Y-200..0.
        gcmd.respond_info("belt %s: belt run (head moves X%+.0f..%+.0f, Y%+.0f..0 around X%.0f Y%.0f)"
                          % (self.name, -self.run_dist / 2, self.run_dist / 2, -self.run_dist,
                             self.safe_x, self.safe_y))
        toolhead = self.printer.lookup_object('toolhead')
        fm = self.printer.lookup_object('force_move')
        se = self.printer.lookup_object('stepper_enable')
        sx, sy = fm.lookup_stepper('stepper_x'), fm.lookup_stepper('stepper_y')
        # Z boards can flag the bed settling while the motors were off; clear before energising
        self.k2.run_seq('clear_err')
        try:
            self._motor_control(2)
            self.reactor.pause(self.reactor.monotonic() + 0.3)
            se.set_motors_enable(['stepper_x', 'stepper_y'], True)
            d, v, a = self.run_dist, self.run_speed, self.run_accel
            fm.manual_move(sx, -d, v, a)
            fm.manual_move(sy, d, v, a)
            toolhead.wait_moves()
            fm.manual_move(sx, d, v, a)
            fm.manual_move(sy, -d, v, a)
            toolhead.wait_moves()
        finally:
            self._motor_control(1)
        self.gcode.run_script_from_command("M84")

    def _store(self, place0):
        # Stock rewrites slider position + both calibration ADC values after every set. Here: only if the
        # slider moved, only over what this run started from (calibration unchanged, position either still
        # the start value or already the new one), and the echo must match what was sent.
        place, cal = self.place, self.cal_raw
        d = self._read_stored()
        self.place = place
        stored = u32(d[1:5])
        if d[5:13] != cal:
            raise self._error("calibration values changed during the run (%s, was %s); not writing"
                              % (d[5:13].hex(), cal.hex()))
        if stored == place:
            logging.info("k2_belt %s: module already stores position %d", self.name, place)
            return
        if stored != place0:
            raise self._error("module stores position %d, expected %d (start) or %d (now); not writing"
                              % (stored, place0, place))
        data = bytes([STORED_ID]) + struct.pack('>I', place) + cal
        echo = self._query(CMD_WRITE_STORED, data, what='write stored values')
        if echo != data:
            raise self._error("stored values write %s echoed as %s" % (data.hex(), echo.hex()))
        logging.info("k2_belt %s: stored values %s -> %s", self.name, d.hex(), data.hex())

    # ---------------- G-code ----------------
    def _summary(self):
        return ("tension %.1f N, slider position %d, ADC %d (cal ADC %d = 140 N, %d = 160 N)"
                % (self.tension, self.place, self.adc, s32(self.cal_raw[:4]), s32(self.cal_raw[4:])))

    def cmd_INFO(self, gcmd):
        self._idle()
        self._read_version()
        self._read_stored()
        self._read_tension()
        gcmd.respond_info("belt %s (0x%02x): hw %s sw %s, %s, target %.0f N"
                          % (self.name, self.addr, self.version[0], self.version[1], self._summary(),
                             self.target_n))

    def cmd_TEST(self, gcmd):
        self._idle()
        self._read_stored()
        self._read_tension()
        lo, hi = self.target_n * (1. - self.test_error), self.target_n * (1. + self.test_error)
        ok = lo < self.tension < hi
        gcmd.respond_info("belt %s: %.1f N, band %.0f-%.0f N: %s"
                          % (self.name, self.tension, lo, hi, "OK" if ok else "OUT OF BAND"))

    def cmd_SET(self, gcmd):
        target = gcmd.get_float('MDL_N', self.target_n, minval=100., maxval=160.)
        eventtime = self.reactor.monotonic()
        ps = self.printer.lookup_object('print_stats', None)
        if ps is not None and ps.get_status(eventtime)['state'] in ('printing', 'paused'):
            raise self._error("not while a print is running")
        toolhead = self.printer.lookup_object('toolhead')
        st = toolhead.get_status(eventtime)
        if any(a not in st['homed_axes'] for a in 'xyz'):
            raise self._error("needs X, Y and Z homed with the bed low; run BELT_TENSION")
        if st['position'][2] < self.min_bed_z:
            raise self._error("bed is at Z%.1f; lower it below Z%.0f first (BELT_TENSION does)"
                              % (st['position'][2], self.min_bed_z))
        self._idle()
        self._read_version()
        self._read_stored()
        place0 = self.place
        self.run_units = 0
        # stock BELT_TENSION: head to the safe position, then every motor off while the module pulls.
        # The reading depends on head position and motor state (2026-11-12: 133.8 N at the home corner with
        # motors on vs 137.6 N here), so the first reading is taken here, as stock does.
        self.gcode.run_script_from_command(
            "G90\nG1 X%.1f Y%.1f F6000\nM400\nM84" % (self.safe_x, self.safe_y))
        self._read_tension(limit=True)
        gcmd.respond_info("belt %s: %.1f N before (head X%.0f Y%.0f, motors off), target %.0f N"
                          " (stock band %.1f-%.1f N)"
                          % (self.name, self.tension, self.safe_x, self.safe_y, target,
                             target * (1 - self.accept), target * (1 + self.accept)))
        try:
            for i in range(2):
                self._run_tension(gcmd, target)
                gcmd.respond_info("belt %s: pass %d: %.1f N, slider +%d units so far"
                                  % (self.name, i + 1, self.tension, self.run_units))
                self._belt_run(gcmd)
                self._read_tension(limit=True)
            if not self._run_tension(gcmd, target):
                raise self._error("not inside %.1f-%.1f N after %d adjustments (stock key718/719)"
                                  % (target * (1 - self.accept), target * (1 + self.accept), MAX_TRIES))
        except Exception:
            if self.run_units:
                logging.info("k2_belt %s: run stopped after %d units; module still stores position %d,"
                             " real position about %d", self.name, self.run_units, place0, self.place)
            raise
        if self.run_units:
            self._store(place0)
        gcmd.respond_info("belt %s: done, %s, slider +%d units"
                          % (self.name, self._summary(), self.run_units))

    def get_status(self, eventtime):
        return {'tension': self.tension, 'place': self.place}


def load_config_prefix(config):
    return K2Belt(config)
