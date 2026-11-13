#!/bin/sh
# Run MAINLINE klippy on the stock Creality OS (interim test host).
# Stops the stock klipper service first. Does not touch /usr/share/klipper.
#
#   sh run_mainline.sh            run in the foreground (Ctrl-C to stop)
#   sh run_mainline.sh bg         start in the background, wait for ready, print a report
#
# Needs the main MCU to be running mainline firmware (fw/build/mainline_main.bin).
# Undo with restore_stock.sh.
D=/mnt/UDISK/klipper-mainline
CFG=${K2_CFG:-$D/config/test_main_only.cfg}
LOG=$D/logs/klippy.log
UDS=/tmp/klippy_uds_mainline
PIDF=/tmp/klippy_mainline.pid
PY=/usr/bin/python3
export K2_UDS=$UDS

[ -f "$D/klippy/klippy.py" ] || { echo "ABORT: $D/klippy not installed"; exit 1; }
[ -f "$CFG" ] || { echo "ABORT: config $CFG not found"; exit 1; }
if [ -f "$PIDF" ] && kill -0 "$(cat $PIDF)" 2>/dev/null; then
    echo "ABORT: mainline klippy already running (pid $(cat $PIDF)); run restore_stock.sh first"; exit 1
fi

echo "--- stopping stock klipper"
/etc/init.d/klipper stop
i=0
while ps w | grep -v grep | grep -q "/usr/share/klipper/klippy/klippy.py"; do
    i=$((i+1)); [ $i -gt 20 ] && { echo "ABORT: stock klippy still running"; exit 1; }
    sleep 1
done
mkdir -p "$D/logs"
[ -f "$LOG" ] && mv "$LOG" "$LOG.prev"
rm -f "$UDS"

if [ "$1" != "bg" ]; then
    echo "--- mainline klippy in the foreground; log: $LOG"
    exec $PY "$D/klippy/klippy.py" "$CFG" -l "$LOG" -a "$UDS"
fi

echo "--- starting mainline klippy in the background; log: $LOG"
# busybox here has no nohup/setsid: ignore HUP in a subshell so klippy outlives the ssh session
(trap "" HUP; exec $PY "$D/klippy/klippy.py" "$CFG" -l "$LOG" -a "$UDS") >"$D/logs/klippy.stdout" 2>&1 </dev/null &
echo $! > "$PIDF"
echo "pid $(cat $PIDF)"
STATE=none
i=0
while [ $i -lt 45 ]; do
    i=$((i+1)); sleep 2
    kill -0 "$(cat $PIDF)" 2>/dev/null || { STATE=exited; break; }
    R=$($PY "$D/kctl.py" info 2>/dev/null)
    case "$R" in
        *'"state": "ready"'*) STATE=ready; break;;
        *'"state": "error"'*) STATE=error; break;;
        *'"state": "shutdown"'*) STATE=shutdown; break;;
    esac
done
echo "=== STATE after $((i*2)) s: $STATE"
echo "=== info";  $PY "$D/kctl.py" info
echo "=== temperatures / mcu"
$PY "$D/kctl.py" query heater_bed "heater_generic chamber_heater" "temperature_sensor mcu_temp" mcu toolhead
echo "=== log: MCU, k2_motor, errors"
grep -n -i -E "Loaded MCU|MCU 'mcu' config|Configured MCU|k2_motor|error|shutdown|Traceback|Unable|Printer is ready|Start printer" "$LOG" | cut -c1-260 | head -150
[ -s "$D/logs/klippy.stdout" ] && { echo "=== stdout/stderr"; tail -20 "$D/logs/klippy.stdout"; }
echo RUN_MAINLINE_DONE state=$STATE
