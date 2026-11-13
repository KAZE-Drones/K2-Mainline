#!/bin/sh
# K2 Plus recon for the mainline Klipper port. Run on the printer as root (stock firmware):
#   sh /mnt/UDISK/recon.sh > /mnt/UDISK/recon.txt 2>&1
s() { echo; echo "=== $*"; }

s kernel;   uname -a
s cpu;      head -40 /proc/cpuinfo
s mem;      free
s os;       cat /etc/openwrt_release /etc/os-release 2>/dev/null
s storage;  df -h; cat /proc/mtd 2>/dev/null; ls -la /dev/mmcblk* /dev/by-name 2>/dev/null

s python;   which python3; python3 -V
for m in cffi greenlet jinja2 markupsafe serial numpy msgspec can; do
  python3 -c "import $m; print('$m', getattr($m, '__version__', 'ok'))" 2>&1 | tail -1
done
s toolchain; which gcc cc make git opkg 2>&1

s init;     ls -la /etc/init.d/; for f in /etc/init.d/klipper /etc/init.d/moonraker; do echo "--- $f"; cat "$f"; done
s procs;    ps w | grep -v '\['
s ports;    netstat -tlnp 2>/dev/null || ss -tlnp 2>/dev/null

s serial;   ls -la /dev/ttyS* /dev/ttyUSB* /dev/ttyACM* 2>/dev/null

s camera
ls -la /dev/video* /dev/media* 2>/dev/null
for d in /sys/class/video4linux/*; do [ -e "$d/name" ] && echo "$d: $(cat $d/name)"; done
which v4l2-ctl ustreamer mjpg_streamer go2rtc 2>&1
lsusb 2>/dev/null
grep -E "^(T|P|S):" /sys/kernel/debug/usb/devices 2>/dev/null | head -60

s display
ls -la /dev/fb* /dev/dri 2>/dev/null
for a in virtual_size bits_per_pixel name; do echo "fb0 $a: $(cat /sys/class/graphics/fb0/$a 2>/dev/null)"; done
cat /proc/bus/input/devices

s klipper_tree; ls -la /usr/share/klipper 2>/dev/null; ls -laR /usr/share/klipper/fw 2>/dev/null | head -60

s mcu_flash_tooling
find / \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
  \( -iname '*upgrade*' -o -iname '*mcu_util*' -o -iname '*fw_update*' -o -iname '*burn*' -o -iname '*iap*' \) -print 2>/dev/null | head -60
grep -rl -E "mcu0_|noz0_|\.bin" /etc/init.d /usr/bin /usr/sbin 2>/dev/null | head -20

s klippy_log
L=/mnt/UDISK/printer_data/logs/klippy.log
grep -i -E "Loaded MCU|mcu '.*' config|fw_ver|version|upgrade" "$L" 2>/dev/null | head -40
