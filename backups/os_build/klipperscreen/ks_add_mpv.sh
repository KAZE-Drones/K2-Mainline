#!/bin/sh
# Add mpv + python3-mpv to the KlipperScreen chroot (/mnt/UDISK/ks-root) so its camera panel works.
# Run as root on the printer with KlipperScreen stopped. 2026-11-12: the panel failed with
# "No module named 'mpv'" and KlipperScreen then quit.
set -eu
R=/mnt/UDISK/ks-root
[ -d $R/opt/KlipperScreen ] || { echo "no chroot at $R"; exit 1; }
cleanup() {
  for m in dev/pts dev sys proc; do mountpoint -q $R/$m && umount -l $R/$m || true; done
}
trap cleanup EXIT
mount -t proc proc $R/proc
mount -t sysfs sys $R/sys
mount --bind /dev $R/dev
mount --bind /dev/pts $R/dev/pts
cp /etc/resolv.conf $R/etc/resolv.conf
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
chroot $R apt-get -q update
chroot $R apt-get -q -y --no-install-recommends install mpv python3-mpv
chroot $R apt-get clean
rm -rf $R/var/lib/apt/lists/*
chroot $R python3 -c "import mpv; print('python mpv', mpv.__version__ if hasattr(mpv, '__version__') else 'ok')"
du -shx $R
