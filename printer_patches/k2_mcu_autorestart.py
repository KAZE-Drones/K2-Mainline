# Patch klippy mcu.py: an MCU still in shutdown when klippy starts (e.g. the host rebooted while the MCU
# was shut down) gets one automated firmware restart, like a config CRC mismatch, instead of stopping
# klippy with "Can not update MCU ... config as it is shutdown". _check_restart() does nothing when the
# start was already a firmware restart, so this cannot loop.
import sys
p = sys.argv[1]
s = open(p).read()
if 'K2: MCU shutdown at startup' in s:
    print('already patched', p); sys.exit(0)
old = """        if config_params['is_shutdown']:
            raise error("Can not update MCU '%s' config as it is shutdown" % (
                self._name,))
"""
new = """        if config_params['is_shutdown']:
            # K2: MCU shutdown at startup -> one automated firmware restart
            self._conn_helper.get_restart_helper()._check_restart(
                "MCU shutdown at startup")
            raise error("Can not update MCU '%s' config as it is shutdown" % (
                self._name,))
"""
assert s.count(old) == 1, s.count(old)
s = s.replace(old, new)
open(p, 'w').write(s)
print('patched', p)
