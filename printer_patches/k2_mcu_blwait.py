# Patch klippy mcu.py: after klippy resets an MCU, keep the port silent until Creality's bootloader
# (15 s window, listens at 115200 for 0x75) has handed over to the Klipper app.
import sys
p = sys.argv[1]
s = open(p).read()
if 'k2_wait_for_bootloader' in s:
    print('already patched', p); sys.exit(0)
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
open(p, 'w').write(s)
print('patched', p)
