#!/bin/sh
# Put a boot logo on a K2 Plus that runs K2 Mainline. Run on the printer as root:
#   sh install_bootlogo.sh <bootlogo.bmp>     install a logo made by make_bootlogo.py
#   sh install_bootlogo.sh --restore          put back the logo that was there before the first install
#
# The logo is the file bootlogo.bmp on the bootloader's small FAT partition "boot-resource". This script
# only replaces that one file, and only if the partition and both files look exactly as expected. The
# first run keeps the old logo in /mnt/UDISK/bootlogo/bootlogo_before.bmp.
#
# NOT YET RUN AS A SCRIPT: on the original printer the logo was replaced by hand. Every check below stops
# before anything is written, so a mismatch leaves the printer as it was.
set -eu
SIZE=1152054                       # 480 x 800, 24 bit, 54 byte header
KEEP=/mnt/UDISK/bootlogo
M=/run/k2-bootres
die() { echo "STOPPED: $*" >&2; exit 1; }
is_logo() { # <file>: right size, BMP magic, 480 x 800, 24 bit, uncompressed
  [ "$(wc -c < "$1")" = "$SIZE" ] || return 1
  [ "$(od -An -tx1 -N2 "$1" | tr -d ' ')" = 424d ] || return 1
  [ "$(od -An -tu4 -j18 -N8 "$1" | tr -s ' ')" = " 480 800" ] || return 1
  [ "$(od -An -tu2 -j28 -N2 "$1" | tr -d ' ')" = 24 ] && [ "$(od -An -tu4 -j30 -N4 "$1" | tr -d ' ')" = 0 ]
}
[ "$(id -u)" = 0 ] || die "run this with sudo"
[ $# = 1 ] || die "usage: install_bootlogo.sh <bootlogo.bmp> | --restore"
if [ "$1" = --restore ]; then NEW=$KEEP/bootlogo_before.bmp; else NEW=$1; fi
[ -f "$NEW" ] || die "$NEW not found"
is_logo "$NEW" || die "$NEW is not a 480x800 24-bit BMP of $SIZE bytes. Make it with make_bootlogo.py."

DEV=
for d in /dev/disk/by-partlabel/boot-resource /dev/by-name/boot-resource; do
  [ -e "$d" ] && { DEV=$d; break; }
done
[ -n "$DEV" ] || die "partition boot-resource not found"
grep -q " $M " /proc/mounts && umount "$M"
mkdir -p "$M"
trap 'umount "$M" 2>/dev/null || true; rmdir "$M" 2>/dev/null || true' EXIT
mount -t vfat -o ro "$DEV" "$M" || die "could not mount $DEV as FAT. Nothing was changed."
OLD=$M/bootlogo.bmp
[ -f "$OLD" ] || die "no bootlogo.bmp on $DEV. Nothing was changed."
is_logo "$OLD" || die "the current bootlogo.bmp is not in the expected format. Nothing was changed."
if cmp -s "$NEW" "$OLD"; then echo "This logo is already installed."; exit 0; fi
mkdir -p "$KEEP"
[ -f "$KEEP/bootlogo_before.bmp" ] || { cp "$OLD" "$KEEP/bootlogo_before.bmp"; sync; echo "old logo kept in $KEEP/bootlogo_before.bmp"; }
is_logo "$KEEP/bootlogo_before.bmp" || die "the kept copy of the old logo is damaged. Nothing was changed."

mount -o remount,rw "$M" || die "could not make $DEV writable. Nothing was changed."
# Same size as the old file, so it is written over the same space.
cp "$NEW" "$OLD"
sync
mount -o remount,ro "$M"
echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
if cmp -s "$NEW" "$OLD"; then
  echo "Boot logo installed. It shows at the next power-on."
else
  echo "The logo did not read back correctly. Putting the old one back." >&2
  mount -o remount,rw "$M"; cp "$KEEP/bootlogo_before.bmp" "$OLD"; sync
  die "old logo restored"
fi
