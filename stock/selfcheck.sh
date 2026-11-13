#!/bin/sh
# Check that the mainline klippy install can run on this printer. Changes nothing outside its own folder.
D=/mnt/UDISK/klipper-mainline
PY=/usr/bin/python3
echo "--- libc"; ls -l /lib/libc.so.6; /lib/libc.so.6 2>/dev/null | head -1
echo "--- python"; $PY -V
echo "--- python modules"
$PY - <<'EOF'
import importlib
for m in ('cffi', 'greenlet', 'jinja2', 'markupsafe', 'serial'):
    try:
        mod = importlib.import_module(m)
        print('  %-11s %s' % (m, getattr(mod, '__version__', getattr(mod, 'VERSION', 'ok'))))
    except Exception as e:
        print('  %-11s MISSING: %s' % (m, e))
EOF
# The prebuilt helper must look newer than its sources or klippy tries to run gcc
touch "$D/klippy/chelper/c_helper.so"
echo "--- chelper"
cd "$D/klippy" && $PY - <<'EOF'
import chelper
ffi, lib = chelper.get_ffi()
tq = lib.trapq_alloc()
print('  chelper.get_ffi() ok; trapq_alloc ->', tq != ffi.NULL, '; get_monotonic ->', lib.get_monotonic() > 0)
lib.trapq_free(tq)
EOF
echo "chelper exit=$?"
echo "--- klippy import"
cd "$D/klippy" && $PY - <<'EOF'
import sys
sys.argv = ['klippy.py']
import klippy, mcu, msgproto, reactor, extras.k2_motor
print('  klippy modules import ok, python', sys.version.split()[0])
EOF
echo "klippy import exit=$?"
ls -l "$D"; df -h /mnt/UDISK | tail -1
echo SELFCHECK_DONE
