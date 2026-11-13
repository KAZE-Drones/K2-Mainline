#!/bin/bash
# Guarded FEL run for the K2 host board (T113-i / R528).
#   k2guard.sh selftest      : set the boot0 "early jump fel" flag, reset by watchdog, expect FEL back by itself
#   k2guard.sh run <spl.bin> : same flag + 16 s watchdog armed, run the SPL; if it hangs, the watchdog resets,
#                              Creality boot0 sees RTC GP[2]=0x5aa5a55a, clears it and jumps to FEL.
# Breadcrumbs from the SPL: RTC GP[3]=progress, GP[4]=last mmc cmd|count<<8, GP[5]=mmc end code.
RTC=0x07090100
fel() { timeout 15 sunxi-fel "$@"; }
up() { timeout 4 sunxi-fel version 2>/dev/null | grep -q AWUSBFEX; }
waitup() { for i in $(seq 1 $1); do up && return 0; sleep 2; done; return 1; }
gp() { fel hexdump $RTC 32 | head -2; }
arm_flag() { fel writel 0x07090108 0x5aa5a55a; }
clr_flag() { fel writel 0x07090108 0; }
clr_bc() { fel writel 0x0709010c 0; fel writel 0x07090110 0; fel writel 0x07090114 0; }
up || { echo "NOT_IN_FEL"; exit 2; }
case "$1" in
selftest)
  echo "before:"; gp
  arm_flag
  echo "flag set:"; gp
  fel writel 0x020500b4 0x16aa0001        # wdt cfg: whole system reset
  fel writel 0x020500b8 0x16aa0001        # wdt mode: 0.5 s, enable
  sleep 3
  if waitup 30; then echo "SELFTEST_FEL_BACK"; echo "after:"; gp; else echo "SELFTEST_NO_FEL"; fi
  ;;
run)
  B="$2"; [ -f "$B" ] || { echo "no such file $B"; exit 2; }
  clr_bc; arm_flag
  fel writel 0x020500b4 0x16aa0001
  fel writel 0x020500b8 0x16aa00b1        # 16 s, enable (the SPL kicks it and disarms before returning)
  T0=$(date +%s)
  timeout 40 sunxi-fel spl "$B"; RC=$?
  if up; then
    fel writel 0x020500b8 0x16aa0000; clr_flag
    echo "SPL_RETURNED rc=$RC after $(( $(date +%s)-T0 )) s"
    python3 /root/k2st.py
  else
    echo "SPL_DID_NOT_RETURN rc=$RC, waiting for watchdog -> boot0 -> FEL"
    if waitup 45; then echo "RECOVERED_TO_FEL after $(( $(date +%s)-T0 )) s"; else echo "STUCK_NEEDS_BUTTON"; exit 3; fi
  fi
  echo "breadcrumbs (GP3 progress, GP4 last cmd|count<<8, GP5 end code):"; gp
  ;;
esac
