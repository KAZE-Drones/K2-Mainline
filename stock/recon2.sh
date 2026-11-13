#!/bin/sh
# K2 Plus recon, part 2: MCU updater, device tree, partitions, display/Wi-Fi drivers. Read-only.
s() { echo; echo "=== $*"; }

s mcu_update;   cat /etc/init.d/mcu_update
s init_klipper; cat /etc/init.d/klipper
s init_moonraker; cat /etc/init.d/moonraker
s dt_model;     cat /proc/device-tree/model; echo; ls /proc/device-tree/
s dtb_files;    find / -name "*.dtb" 2>/dev/null; ls /boot 2>/dev/null
s partitions;   cat /proc/partitions; ls -l /dev/by-name 2>/dev/null || ls -l /dev/block/by-name
s emmc_size;    echo "mmcblk0 sectors: $(cat /sys/block/mmcblk0/size)"; cat /sys/block/mmcblk0/device/name 2>/dev/null
s dmesg_drivers; dmesg | grep -iE "panel|lcd|dsi|tcon|drm|disp|wlan|wifi|sdio|aic|rtl|xr8|goodix"
s lsmod;        lsmod
s wlan_uevent;  cat /sys/class/net/wlan0/device/uevent 2>/dev/null
s tools;        which dd gzip sha256sum md5sum 2>&1
