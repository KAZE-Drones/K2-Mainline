#!/bin/sh
# Install moonraker-timelapse (mainsail-crew) for the K2 mainline Moonraker. Run as root on the printer
# after ks_add_ffmpeg.sh (ffmpeg launcher /mnt/UDISK/k2tl/ffmpeg). Idempotent.
set -eu
# moonraker-timelapse main as of the install on the original printer. TIMELAPSE_REF=main for the newest.
TIMELAPSE_REF=${TIMELAPSE_REF:-c7fff11e542b95e0e15b8bb1443cea8159ac0274}
D=/mnt/UDISK/debian
T=$D/moonraker-timelapse
export TMPDIR=$D/tmp
if [ ! -f $T/component/timelapse.py ]; then
  curl -fsSL https://github.com/mainsail-crew/moonraker-timelapse/archive/$TIMELAPSE_REF.tar.gz -o $TMPDIR/tl.tgz
  mkdir -p $T && tar xzf $TMPDIR/tl.tgz -C $T --strip-components=1 && rm $TMPDIR/tl.tgz
fi
ls $T/component $T/klipper_macro
ln -sf $T/component/timelapse.py $D/moonraker/moonraker/components/timelapse.py
ln -sf $T/klipper_macro/timelapse.cfg $D/printer_data/config/timelapse.cfg
mkdir -p $D/printer_data/timelapse $D/tmp/timelapse
C=$D/printer_data/config/moonraker.conf
if ! grep -q "^\[timelapse\]" $C; then
  cp -a $C $C.bak_tl
  cat >> $C <<'CFG'

[timelapse]
# moonraker-timelapse (mainsail-crew). ffmpeg runs from the KlipperScreen chroot via this launcher
# (the root filesystem is full).
output_path: /mnt/UDISK/debian/printer_data/timelapse/
frame_path: /mnt/UDISK/debian/tmp/timelapse/
ffmpeg_binary_path: /mnt/UDISK/k2tl/ffmpeg
camera: chamber
CFG
fi
grep -n -A7 "^\[timelapse\]" $C
