#!/bin/sh
# First-boot safety net for a new install (slot A). Logs the boot to UDISK. If neither Wi-Fi nor Ethernet
# gets an address, it switches the U-Boot slot back to stock (B) and reboots, but only if the environment
# reads back sane first. install/4_setup.sh disables this service once the install has worked.
L=/mnt/UDISK/klipper-mainline/logs/debian_boot.log
mkdir -p "$(dirname "$L")"
snap() {
  { echo "=== $(date) up $(cut -d" " -f1 /proc/uptime)s: $1"; ip -4 addr; ip route; ls /dev/ttyS* /dev/mmcblk0* /dev/video* 2>&1 | tr "\n" " "; echo; nproc; fw_printenv boot_partition root_partition 2>&1; dmesg | tail -n 400; journalctl -b -u wpa_supplicant@wlan0 -u systemd-networkd -u ssh --no-pager 2>&1 | tail -n 80; } >> "$L" 2>&1
  sync
}
sleep 45; snap "t+45"
i=0
while [ $i -lt 48 ]; do
  if ip -4 addr show wlan0 2>/dev/null | grep -q "inet " || ip -4 addr show eth0 2>/dev/null | grep -q "inet "; then
    snap "network up"; exit 0
  fi
  sleep 10; i=$((i+1))
done
snap "no network after 8 min"
if [ "$(fw_printenv boot_partition 2>/dev/null)" = "boot_partition=bootA" ]; then
  fw_setenv boot_partition bootB && fw_setenv root_partition rootfsB
  echo "slot set back to B: $(fw_printenv boot_partition root_partition 2>&1 | tr "\n" " ")" >> "$L"; sync
  systemctl reboot
else
  echo "env did not read back as bootA, NOT touching it, staying up" >> "$L"; sync
fi
