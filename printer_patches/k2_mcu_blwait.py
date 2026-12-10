# Patch klippy mcu.py: after klippy resets an MCU, keep the port silent until Creality's bootloader
# (15 s window, listens at 115200 for 0x75) has handed over to the Klipper app.
import sys
p = sys.argv[1]
s = open(p).read()
RESET_OLD = '    def _restart_via_command(self):\n        if ((self._reset_cmd is None and self._config_reset_cmd is None)\n            or not self._clocksync.is_active()):\n            logging.info("Unable to issue reset command on MCU \'%s\'",\n                         self._name)\n            return\n'
RESET_NEW = '    def _restart_via_command(self):\n        if ((self._reset_cmd is None and self._config_reset_cmd is None)\n            or not self._clocksync.is_active()):\n            age = k2_reset_age()\n            if age is not None:\n                # K2: a FIRMWARE_RESTART while klippy still waits out the bootloader window after\n                # the previous reset (2026-12-10: a second tap on the screen 13 s after the first).\n                # The MCU was reset moments ago and is starting: nothing to do, the next start\n                # connects once the window is over.\n                logging.info("K2: MCU \'%s\' was reset %.1f s ago and is still starting:"\n                             " no second reset needed", self._name, age)\n                return\n            logging.info("Unable to issue reset command on MCU \'%s\'",\n                         self._name)\n            return\n'
RESET_HELPER = 'def k2_reset_age(window=16.5):\n    """Seconds since klippy last reset an MCU, if that is within the bootloader window."""\n    try:\n        with open(K2_RESET_STAMP) as f:\n            age = time.time() - float(f.read())\n    except (OSError, ValueError):\n        return None\n    return age if 0. <= age <= window else None\n'
def reset_age_step(s):
    # K2 (2026-12-10): FIRMWARE_RESTART during the bootloader window logs why no reset is sent
    if 'k2_reset_age' in s:
        return s
    assert s.count(RESET_OLD) == 1
    s = s.replace(RESET_OLD, RESET_NEW)
    a = 'def k2_wait_for_bootloader('
    return s.replace(a, RESET_HELPER + a, 1)
if 'k2_wait_for_bootloader' in s:
    s2 = reset_age_step(s)
    if s2 != s:
        open(p, 'w').write(s2); print('patched (reset age)', p)
    else:
        print('already patched', p)
    sys.exit(0)
helper = '''
# K2: Creality's MCU bootloader runs for 15 s after every reset and listens at 115200 baud for 0x75.
# Klippy's reconnect bytes at 230400 can contain that byte when read at 115200, which leaves the
# bootloader waiting for a firmware upload forever (nozzle MCU, 2026-11-12). Record each reset and
# keep the port closed until the window is over.
K2_RESET_STAMP = '/tmp/k2_mcu_reset_time'
def k2_note_reset():
    try:
        with open(K2_RESET_STAMP, 'w') as f:
            f.write('%.3f' % (time.time(),))
    except OSError:
        pass
def k2_wait_for_bootloader(reactor, window=16.5):
    try:
        with open(K2_RESET_STAMP) as f:
            t = float(f.read())
    except (OSError, ValueError):
        return
    left = t + window - time.time()
    if 0. < left <= window:
        logging.info("K2: waiting %.1f s for the MCU bootloader window to close", left)
        reactor.pause(reactor.monotonic() + left)

'''
anchor = '\nclass MCU_trsync:'
if anchor not in s:
    anchor = '\nclass '
i = s.index(anchor)
s = s[:i] + '\n' + helper + s[i:]
old_reset = '''            logging.info("Attempting MCU '%s' reset command", self._name)
            self._reset_cmd.send()
'''
assert old_reset in s
s = s.replace(old_reset, old_reset + '            k2_note_reset()\n', 1)
old_cfg = '''            self._config_reset_cmd.send()
'''
assert s.count(old_cfg) == 1
s = s.replace(old_cfg, old_cfg + '            k2_note_reset()\n', 1)
old_att = '''            elif self._baud:
                rts = self._restart_helper.lookup_attach_uart_rts()
'''
assert old_att in s
s = s.replace(old_att, '''            elif self._baud:
                k2_wait_for_bootloader(self._reactor)
                rts = self._restart_helper.lookup_attach_uart_rts()
''', 1)
if not any(l.strip() in ('import time', ) or l.startswith('import') and ' time' in l for l in s.splitlines()[:30]):
    s = 'import time\n' + s
s = reset_age_step(s)
open(p, 'w').write(s)
print('patched', p)
