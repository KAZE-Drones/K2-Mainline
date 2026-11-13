#!/bin/bash
# Start the mainline kernel straight from RAM over FEL (nothing written to the eMMC, no
# boot slot changed: a reset comes back up in the normal boot slot) and record its
# USB console (g_serial -> /dev/ttyACM0) to /root/felboot_<time>.log.
#   k2felboot.sh [seconds to record, default 600]
# v8 (2026-11-13): load at 0x42000000 (K2_ADDR). The v8 kernel loaded at 0x41000000 stops before its first
# printk (v7 did not); at 0x42000000 it boots. K2_IMG picks another image.
set -u
K=${K2_IMG:-${K2_WSL_HOME:-$HOME}/k2os/out/zImage-dtb-fel}
SPL=${K2_WSL_HOME:-$HOME}/k2rescue/k2spl_stop1.bin     # DRAM init only (returns to FEL, no eMMC access)
LOG=/root/felboot_$(date +%Y%m%d_%H%M%S).log
T=${1:-600}
modprobe cdc_acm 2>/dev/null
timeout 5 sunxi-fel version || { echo "board not in FEL mode"; exit 1; }
timeout 60 sunxi-fel spl $SPL || { echo "SPL failed"; exit 1; }
timeout 5 sunxi-fel version >/dev/null || { echo "FEL did not come back after SPL"; exit 1; }
ls -l $K
timeout 120 sunxi-fel -p write ${K2_ADDR:-0x42000000} $K || { echo "kernel upload failed"; exit 1; }
# Safety net (K2_WDT=0 to skip): any reset lands in FEL (Creality boot0 checks RTC GP[2]), and a
# 16 s watchdog catches a kernel that freezes before its sunxi_wdt driver takes over and feeds it.
if [ "${K2_WDT:-1}" = 1 ]; then
  sunxi-fel writel 0x07090108 0x5aa5a55a
  sunxi-fel writel 0x020500b4 0x16aa0001
  sunxi-fel writel 0x020500b8 0x16aa00b1
  echo "watchdog 16 s + FEL flag armed"
fi
timeout 10 sunxi-fel exe ${K2_ADDR:-0x42000000}
echo "kernel started $(date +%T); waiting for the USB console" | tee $LOG
end=$(( $(date +%s) + T ))
while [ $(date +%s) -lt $end ]; do
  if [ -e /dev/ttyACM0 ]; then
    timeout 3 stty -F /dev/ttyACM0 raw -echo 115200 2>/dev/null
    echo "--- console attached $(date +%T)" >> $LOG
    timeout $(( end - $(date +%s) )) cat /dev/ttyACM0 >> $LOG
  fi
  sleep 1
done
echo "--- end $(date +%T)" >> $LOG
echo $LOG
