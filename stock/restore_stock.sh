#!/bin/sh
# Stop mainline klippy (started by run_mainline.sh) and start the stock klipper service again.
# The main MCU must already be back on the stock firmware (backups/mcu0_stock_full.bin over SWD),
# otherwise stock klippy will fail to connect to it.
#   sh restore_stock.sh           stop mainline klippy, start stock klipper
#   sh restore_stock.sh stoponly  stop mainline klippy only (e.g. before reflashing the MCU)
D=/mnt/UDISK/klipper-mainline
PIDF=/tmp/klippy_mainline.pid

if [ -f "$PIDF" ]; then
    P=$(cat "$PIDF")
    if kill -0 "$P" 2>/dev/null; then
        echo "--- stopping mainline klippy (pid $P)"
        kill "$P"
        i=0
        while kill -0 "$P" 2>/dev/null; do
            i=$((i+1)); [ $i -gt 10 ] && { kill -9 "$P"; break; }
            sleep 1
        done
    fi
    rm -f "$PIDF"
fi
# Anything left running from the mainline tree (e.g. a foreground run)
for P in $(ps w | grep -v grep | grep "$D/klippy/klippy.py" | awk '{print $1}'); do
    echo "--- killing leftover mainline klippy pid $P"; kill "$P"; sleep 1; kill -9 "$P" 2>/dev/null
done
rm -f /tmp/klippy_uds_mainline
ps w | grep -v grep | grep "klippy.py" || echo "no klippy running"
[ "$1" = "stoponly" ] && { echo RESTORE_STOCK_DONE stoponly; exit 0; }

echo "--- starting stock klipper"
/etc/init.d/klipper start
sleep 3
ps w | grep -v grep | grep "/usr/share/klipper/klippy/klippy.py" | cut -c1-120 || echo "WARNING: stock klippy not running"
echo RESTORE_STOCK_DONE
