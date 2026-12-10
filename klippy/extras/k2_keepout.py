# k2_keepout: rectangular XY keep-out zones for MAINLINE Klipper.
# Klipper only knows per-axis limits. On the K2 Plus the space behind the bed is not clear everywhere: on
# 2026-12-10 jogging X- at Y~375 ran the head into something at the back-left (X board 0x81 tripped its
# protection, klippy shut down). A move whose straight XY path crosses a zone is refused with a normal
# "Move out of range" style error, before anything moves, like a move past position_max.
#
# Config (machine coordinates, the same ones as position_min/max; a G-code offset does not shift them):
#   [k2_keepout]
#   zone_back_left: -10, 352, 80, 390     # x_min, y_min, x_max, y_max; any number of zone_* lines
#
# Rules:
# - Only the XY path is checked; Z-only and extruder-only moves are never refused.
# - A move that STARTS inside a zone is allowed (so the head can always be driven out of one).
# - Homing moves are not checked (homing works with a made-up start position).
# - KEEPOUT [ENABLE=0|1] switches the check off/on until the next restart, and lists the zones.


class K2Keepout:
    def __init__(self, config):
        self.printer = config.get_printer()
        self.zones = []
        for name in config.get_prefix_options('zone_'):
            vals = config.getfloatlist(name, count=4)
            x0, y0, x1, y1 = vals
            if x1 <= x0 or y1 <= y0:
                raise config.error("k2_keepout %s: need x_min < x_max and y_min < y_max" % name)
            self.zones.append((name[5:], x0, y0, x1, y1))
        self.enabled = True
        self.homing = 0
        self.printer.register_event_handler("klippy:connect", self._connect)
        self.printer.register_event_handler("homing:homing_move_begin", self._home_begin)
        self.printer.register_event_handler("homing:homing_move_end", self._home_end)
        gcode = self.printer.lookup_object('gcode')
        gcode.register_command('KEEPOUT', self.cmd_KEEPOUT,
                               desc="Keep-out zones: KEEPOUT [ENABLE=0|1]")

    def _home_begin(self, hmove):
        self.homing += 1

    def _home_end(self, hmove):
        self.homing = max(0, self.homing - 1)

    def _connect(self):
        kin = self.printer.lookup_object('toolhead').get_kinematics()
        orig = kin.check_move

        def check_move(move):
            orig(move)
            self.check(move)
        kin.check_move = check_move

    def hit(self, sx, sy, ex, ey):
        """Name of the first zone the segment (sx,sy)->(ex,ey) enters, or None."""
        for name, x0, y0, x1, y1 in self.zones:
            if x0 <= sx <= x1 and y0 <= sy <= y1:
                continue                       # starts inside: let it leave
            # Liang-Barsky: does the segment touch the closed rectangle?
            t0, t1 = 0., 1.
            dx, dy = ex - sx, ey - sy
            ok = True
            for p, q in ((-dx, sx - x0), (dx, x1 - sx), (-dy, sy - y0), (dy, y1 - sy)):
                if p == 0.:
                    if q < 0.:
                        ok = False
                        break
                    continue
                r = q / p
                if p < 0.:
                    t0 = max(t0, r)
                else:
                    t1 = min(t1, r)
                if t0 > t1:
                    ok = False
                    break
            if ok:
                return name
        return None

    def check(self, move):
        if not self.enabled or self.homing or not self.zones:
            return
        if not move.axes_d[0] and not move.axes_d[1]:
            return
        sp, ep = move.start_pos, move.end_pos
        name = self.hit(sp[0], sp[1], ep[0], ep[1])
        if name is not None:
            raise move.move_error("Move into keep-out zone '%s' (k2_keepout)" % name)

    def cmd_KEEPOUT(self, gcmd):
        en = gcmd.get_int('ENABLE', None, minval=0, maxval=1)
        if en is not None:
            self.enabled = bool(en)
        lines = ["keep-out %s" % ("on" if self.enabled else "OFF until restart")]
        for name, x0, y0, x1, y1 in self.zones:
            lines.append("  %s: X %.1f..%.1f  Y %.1f..%.1f" % (name, x0, x1, y0, y1))
        gcmd.respond_info("\n".join(lines))

    def get_status(self, eventtime):
        return {'enabled': self.enabled,
                'zones': {n: [x0, y0, x1, y1] for n, x0, y0, x1, y1 in self.zones}}


def load_config(config):
    return K2Keepout(config)
