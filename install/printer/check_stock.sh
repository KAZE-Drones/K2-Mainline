#!/bin/sh
# Runs on the printer's STOCK system. Changes nothing. Stops the install if this printer is not one the
# port is known to work on, or if it is not safe to write the Debian slot right now.
bad=0
ok()   { echo "  ok    $1"; }
fail() { echo "  FAIL  $1"; bad=1; }
env_get() { fw_printenv "$1" 2>/dev/null | cut -d= -f2-; }
part()    { basename "$(readlink -f "/dev/by-name/$1" 2>/dev/null)"; }

[ -d /usr/share/klipper/fw/F008 ] && ok "K2 Plus (model F008)" || fail "this is not a K2 Plus running Creality's firmware"

b=$(env_get board)
[ "$b" = CR0CN240110C10 ] && ok "host board $b" || fail "host board is '$b', the port was made for CR0CN240110C10"

p=$(sed -n 's/.*lcm_id=\([^ ]*\).*/\1/p' /proc/cmdline)
case "$p" in
  gc9503cv_ue_480_800) ok "screen $p";;
  "") echo "  note  could not read the screen type; the port was made for gc9503cv_ue_480_800";;
  *) fail "screen is '$p', the port was made for gc9503cv_ue_480_800";;
esac

[ -f /lib/firmware/nvram_ap6256.txt ] && ok "Wi-Fi module AP6256" || fail "Wi-Fi firmware for the AP6256 not found"
command -v fw_setenv >/dev/null && ok "boot slot tool" || fail "fw_setenv not found"
for t in mcu_util mcu_reset.sh; do
  [ -x "/usr/bin/$t" ] && ok "$t" || fail "/usr/bin/$t not found"
done

s=$(env_get boot_partition)
if [ "$s" = bootB ]; then
  ok "stock is running from slot B, so slot A is free"
else
  fail "stock is running from '$s'. It must run from slot B. Switch with:  fw_setenv boot_partition bootB; fw_setenv root_partition rootfsB; reboot   then start this step again"
fi

check_part() { # name device sectors
  d=$(part "$1")
  if [ "$d" != "$2" ]; then fail "$1 is '$d', expected $2"; return; fi
  n=$(cat "/sys/class/block/$d/size" 2>/dev/null)
  [ "$n" = "$3" ] && ok "$1 = $d" || fail "$1 has $n sectors, expected $3"
  grep -q "^/dev/$d " /proc/mounts && fail "$1 is in use"
}
check_part bootA mmcblk0p4 32768
check_part rootfsA mmcblk0p6 614400

free=$(df -k /mnt/UDISK 2>/dev/null | awk 'NR==2 {print $4}')
[ "${free:-0}" -gt 2097152 ] && ok "free space on UDISK" || fail "needs 2 GB free on /mnt/UDISK"

st=$(wget -q -T 3 -O - 'http://127.0.0.1:7125/printer/objects/query?print_stats=state' 2>/dev/null)
case "$st" in *'"printing"'*|*'"paused"'*) fail "a print is running";; esac

[ $bad = 0 ] && echo "  All checks passed."
exit $bad
