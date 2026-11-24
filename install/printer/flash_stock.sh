#!/bin/sh
# Runs on the printer's STOCK system, started by install/3_flash.sh. The boot slot only changes at the very
# end, after everything else worked. K2_DEV and K2_INSTALL exist for testing on files instead of partitions.
I=${K2_INSTALL:-/mnt/UDISK/k2install}
K=${K2_KLIPPER:-/mnt/UDISK/klipper-mainline}
F=${K2_FW:-/mnt/UDISK/k2fw}
DEV=${K2_DEV:-/dev/by-name}

die() {
  echo
  echo "STOPPED: $*"
  echo "The printer is still set to boot stock. Switch it off and on: stock restores its own MCU firmware."
  exit 1
}
cd "$I" || die "$I not found"
sha256sum -c SHA256SUMS >/dev/null 2>&1 || die "the copied files are damaged"
MAIN=$(ls mcu0_140_G32-mcu0_*.bin 2>/dev/null)
NOZ=$(ls noz0_130_G30-noz0_*.bin 2>/dev/null)
[ -n "$MAIN" ] && [ -n "$NOZ" ] || die "MCU firmware files not found"
[ "$(fw_printenv boot_partition 2>/dev/null)" = "boot_partition=bootB" ] || die "not running from slot B"

echo "--- checking the MCU images"
sh "$K/mcu_bl_flash.sh" main "$I/$MAIN" dry >/dev/null || die "main MCU image failed its check"
sh "$K/mcu_bl_flash.sh" noz "$I/$NOZ" dry >/dev/null || die "toolhead MCU image failed its check"

echo "--- stopping Creality's Klipper"
/etc/init.d/klipper stop >/dev/null 2>&1
n=0
while ps w | grep -v grep | grep -q "klippy.py"; do
  n=$((n + 1)); [ $n -gt 20 ] && die "Klipper did not stop"
  sleep 1
done

write() { # <image> <partition>
  echo "--- writing $2"
  dd if="$1" of="$DEV/$2" bs=1M 2>/dev/null || die "writing $2 failed"
  sync
  echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
  mb=$(( $(wc -c < "$1") / 1048576 ))
  want=$(sha256sum "$1" | cut -d' ' -f1)
  got=$(dd if="$DEV/$2" bs=1M count=$mb 2>/dev/null | sha256sum | cut -d' ' -f1)
  [ "$want" = "$got" ] || die "$2 did not read back correctly"
  echo "    verified"
}
write bootA.img bootA
write rootfsA.ext4 rootfsA

echo "--- flashing the main board MCU"
sh "$K/mcu_bl_flash.sh" main "$I/$MAIN" || die "main MCU flash failed (its bootloader is intact)"
sleep 2
echo "--- flashing the toolhead MCU"
sh "$K/mcu_bl_flash.sh" noz "$I/$NOZ" || die "toolhead MCU flash failed (its bootloader is intact)"

echo "--- keeping Creality's MCU tools for later firmware updates"
mkdir -p "$F"
for t in /usr/bin/mcu_util /usr/bin/mcu_util_485 /usr/bin/mcu_reset.sh /usr/lib/libCrLog.so /usr/lib/libjson-c.so.5; do
  [ -e "$t" ] && cp -L "$t" "$F/"
done
chmod 755 "$F/k2-fw" "$F/mcu_util" "$F/mcu_util_485" "$F/mcu_reset.sh" 2>/dev/null

echo "--- switching to slot A"
if ! fw_setenv boot_partition bootA || ! fw_setenv root_partition rootfsA ||
   [ "$(fw_printenv boot_partition)" != "boot_partition=bootA" ]; then
  fw_setenv boot_partition bootB; fw_setenv root_partition rootfsB
  die "could not set the boot slot"
fi
rm -f "$I/bootA.img" "$I/rootfsA.ext4"
sync
echo "--- rebooting into Debian"
# busybox here has no nohup: ignore HUP so the reboot survives the SSH session ending
(trap "" HUP; sleep 3; reboot) >/dev/null 2>&1 </dev/null &
exit 0
