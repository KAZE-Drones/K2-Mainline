# k2_sniff: log every non-motion MCU command and query response on STOCK K2 firmware.
# Also logs digital-output commands for the X/Y/Z/Z1 dir/step pins (address discovery).
# Purpose: capture the closed-loop motor board protocol that motor_control_wrapper.so speaks
# (transparent_send frames + any GPIO pin juggling), so it can be replayed on mainline.
#
# Install (stock firmware, rooted):
#   cp k2_sniff.py /usr/share/klipper/klippy/extras/
#   add  [k2_sniff]  as the FIRST section of printer.cfg, restart klipper
# Use:
#   SNIFF_MARK TEXT=stall1   then   MOTOR_STALL_MODE DATA=1
#   grep K2SNIFF /mnt/UDISK/printer_data/logs/klippy.log
#
# GPLv3, same as Klipper.
import logging
import re
import mcu

# High-rate / motion traffic we never want in the log
NOISY = {
    'queue_step', 'set_next_step_dir', 'reset_step_clock', 'stepper_get_position',
    'stepper_stop_on_trigger', 'endstop_home', 'endstop_query_state',
    'trsync_start', 'trsync_set_timeout', 'trsync_trigger', 'trsync_query_state',
    'queue_pwm_out',
    'get_clock', 'get_uptime', 'get_config', 'identify', 'emergency_stop',
    'query_analog_in', 'query_lis2dw', 'query_lis2dw_status', 'debug_nop',
}

# Digital-output commands are logged only for the motor boards' dir/step pins on
# the main MCU (stock drives them around the address broadcast at klippy start).
DIGITAL = {
    'set_digital_out', 'config_digital_out', 'update_digital_out', 'queue_digital_out',
    'set_digital_out_pwm_cycle',
}
WATCH_MCU = 'mcu'
WATCH_PINS = {'PB5', 'PB6', 'PB7', 'PB8', 'PB9', 'PB10', 'PA1', 'PB15'}
_watch_oids = {}       # oid -> pin, from config_digital_out lines on WATCH_MCU
_serial_names = {}     # id(serial) -> mcu name

_patched = False


def _fmt(data):
    out = []
    for v in data:
        if isinstance(v, (bytes, bytearray)):
            out.append(bytes(v).hex())
        elif isinstance(v, (list, tuple)):
            try:
                out.append(bytes(v).hex())
            except (TypeError, ValueError):
                out.append(repr(v))
        else:
            out.append(repr(v))
    return ' '.join(out)


def _fmt_params(p):
    if not isinstance(p, dict):
        return repr(p)
    return ' '.join('%s=%s' % (k, bytes(v).hex() if isinstance(v, (bytes, bytearray, list)) else v)
                    for k, v in p.items() if not k.startswith('#'))


def _patch():
    global _patched
    if _patched:
        return
    _patched = True

    cw_send = mcu.CommandWrapper.send

    def cw_send_log(self, data=(), minclock=0, reqclock=0):
        name = self._cmd.name
        if name in DIGITAL:
            if _serial_names.get(id(self._serial)) == WATCH_MCU and data:
                first = data[0]
                pin = first if first in WATCH_PINS else _watch_oids.get(first)
                if pin is not None:
                    logging.info("K2SNIFF gpio %s (%s) | %s", self._cmd.msgformat, pin, _fmt(data))
        elif name not in NOISY:
            logging.info("K2SNIFF tx %s | %s", self._cmd.msgformat, _fmt(data))
        return cw_send(self, data, minclock, reqclock)
    mcu.CommandWrapper.send = cw_send_log

    cq_send = mcu.CommandQueryWrapper.send

    def cq_send_log(self, data=(), minclock=0, reqclock=0):
        name = self._cmd.name
        if name in NOISY:
            return cq_send(self, data, minclock, reqclock)
        logging.info("K2SNIFF qtx %s | %s", self._cmd.msgformat, _fmt(data))
        try:
            res = cq_send(self, data, minclock, reqclock)
        except Exception as e:
            logging.info("K2SNIFF qerr %s | %s", name, e)
            raise
        logging.info("K2SNIFF qrx %s | %s", self._response, _fmt_params(res))
        return res
    mcu.CommandQueryWrapper.send = cq_send_log

    add_cfg = mcu.MCU.add_config_cmd

    def add_cfg_log(self, cmd, *args, **kw):
        mcu_name = self.get_name()
        _serial_names[id(self._serial)] = mcu_name
        name = cmd.split()[0] if cmd else ''
        if mcu_name == WATCH_MCU:
            words = set(re.findall(r'[A-Za-z0-9_]+', cmd))
            m = re.search(r'(?<![a-z_])oid=(\d+)', cmd)
            oid = int(m.group(1)) if m else None
            if name == 'config_digital_out' and words & WATCH_PINS and oid is not None:
                _watch_oids[oid] = sorted(words & WATCH_PINS)[0]
            if words & WATCH_PINS or (name in DIGITAL and oid in _watch_oids):
                logging.info("K2SNIFF cfgpin %s | %s | %s %s", mcu_name, cmd, args, kw)
        if name not in NOISY and ('transparent' in cmd or 'gpio' in cmd or 'motor' in cmd):
            logging.info("K2SNIFF cfg %s | %s", mcu_name, cmd)
        return add_cfg(self, cmd, *args, **kw)
    mcu.MCU.add_config_cmd = add_cfg_log


class K2Sniff:
    def __init__(self, config):
        _patch()
        gcode = config.get_printer().lookup_object('gcode')
        gcode.register_command('SNIFF_MARK', self.cmd_MARK,
                               desc="Write a marker line into klippy.log")

    def cmd_MARK(self, gcmd):
        text = gcmd.get('TEXT', 'mark')
        logging.info("K2SNIFF ===== %s =====", text)
        gcmd.respond_info("K2SNIFF marker: %s" % text)


def load_config(config):
    return K2Sniff(config)
