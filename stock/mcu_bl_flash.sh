#!/bin/sh
# Flash a K2 MCU through Creality's own bootloader, the way /etc/init.d/mcu_update does.
# Never touches the bootloader (0x08000000-0x08002fff): mcu_util only talks to it.
#
#   sh mcu_bl_flash.sh noz  <image.bin> [dry]     nozzle MCU,   /dev/ttyS3, hw noz0_130_G30
#   sh mcu_bl_flash.sh main <image.bin> [dry]     mainboard MCU, /dev/ttyS2, hw mcu0_140_G32
#
# Stock images: /usr/share/klipper/fw/F008/noz0_130_G30-noz0_021_000.bin
#               /usr/share/klipper/fw/F008/mcu0_140_G32-mcu0_022_000.bin
# The bootloader runs first after the MCU rail gets power, waits 15 s for a handshake
# (0x75 at 115200) and otherwise starts the app if its CRC is valid. /usr/bin/mcu_reset.sh
# power-cycles the rail (SoC pin PE12); that resets BOTH MCUs.
D=/mnt/UDISK/klipper-mainline
case "$1" in
    noz)  TTY=/dev/ttyS3; HW=noz0_130_G30; PFX=noz0;;
    main) TTY=/dev/ttyS2; HW=mcu0_140_G32; PFX=mcu0;;
    *) echo "usage: $0 noz|main <image.bin> [dry]"; exit 2;;
esac
IMG=$2
DRY=$3

[ -f "$IMG" ] || { echo "ABORT: image $IMG not found"; exit 1; }
BASE=$(basename "$IMG")
case "$BASE" in
    ${HW}-${PFX}_[0-9][0-9][0-9]_[0-9][0-9][0-9].bin) ;;
    *) echo "ABORT: file name must be ${HW}-${PFX}_NNN_NNN.bin, got $BASE"; exit 1;;
esac
echo "--- image check"
python3 "$D/k2_fw_pack.py" verify "$IMG" || { echo "ABORT: image fails the CRC/length check"; exit 1; }
NAMEVER=$(echo "$BASE" | sed "s/^.*-\(${PFX}_[0-9_]*\)\.bin\$/\1/")
IMGVER=$(dd if="$IMG" bs=1 skip=512 count=12 2>/dev/null)
[ "$NAMEVER" = "$IMGVER" ] || { echo "ABORT: version in file name ($NAMEVER) differs from the image ($IMGVER)"; exit 1; }

echo "--- commands"
echo "  mcu_reset.sh                      # power-cycle the MCU rail (2 s off)"
echo "  mcu_util -i $TTY -c         # handshake with the bootloader"
echo "  mcu_util -i $TTY -g         # read hw/fw version"
echo "  mcu_util -i $TTY -u -f $IMG"
[ "$DRY" = "dry" ] && { echo "DRY RUN: nothing sent"; exit 0; }

if ps w | grep -v grep | grep -q "klippy.py"; then echo "ABORT: a klippy is running; stop it first"; exit 1; fi
[ -d /sys/class/gpio/gpio140 ] || { echo "ABORT: MCU power GPIO (gpio140) not exported"; exit 1; }

echo "--- power-cycling the MCU rail"
/usr/bin/mcu_reset.sh
sleep 1
echo "--- handshake"
mcu_util -i $TTY -c; R=$?
echo "handshake ret=$R"
[ $R -eq 0 ] || { echo "ABORT: no handshake; the bootloader starts the existing app by itself after 15 s"; exit 1; }
V=$(mcu_util -i $TTY -g); R=$?
echo "version before: $V (ret=$R)"
case "$V" in
    ${HW}-*) ;;
    *) echo "ABORT: bootloader reports '$V', expected ${HW}-...; not flashing"; mcu_util -i $TTY -s; exit 1;;
esac
echo "--- update"
mcu_util -i $TTY -u -f "$IMG"; R=$?
echo "update ret=$R"
[ $R -eq 0 ] && echo MCU_FLASH_DONE || echo "MCU_FLASH_FAILED ret=$R (bootloader is intact: run again, or flash the stock image)"
exit $R
