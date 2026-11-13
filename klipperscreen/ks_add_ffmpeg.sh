#!/bin/sh
# Timelapse needs ffmpeg, but the root filesystem has ~15 MB free. Install Debian's ffmpeg into the
# KlipperScreen chroot on UDISK (mpv already brought most libav* libraries there) and give Moonraker a
# launcher that runs it with the chroot's own loader and libraries: /mnt/UDISK/k2tl/ffmpeg.
# Run as root on the printer. Same mount/cleanup pattern as ks_add_mpv.sh.
set -eu
R=/mnt/UDISK/ks-root
for d in proc sys dev; do mountpoint -q $R/$d || mount --bind /$d $R/$d; done
trap 'for d in dev sys proc; do umount $R/$d 2>/dev/null || true; done' EXIT
cp /etc/resolv.conf $R/etc/resolv.conf
chroot $R apt-get update -qq
DEBIAN_FRONTEND=noninteractive chroot $R apt-get install -y -qq --no-install-recommends ffmpeg
chroot $R apt-get clean
mkdir -p /mnt/UDISK/k2tl
cat > /mnt/UDISK/k2tl/ffmpeg <<'EOF'
#!/bin/sh
# ffmpeg from the KlipperScreen chroot (Debian trixie armhf), run with that tree's loader and libraries.
R=/mnt/UDISK/ks-root
exec $R/lib/arm-linux-gnueabihf/ld-linux-armhf.so.3 \
  --library-path $R/usr/lib/arm-linux-gnueabihf:$R/lib/arm-linux-gnueabihf:$R/usr/lib/arm-linux-gnueabihf/pulseaudio \
  $R/usr/bin/ffmpeg "$@"
EOF
chmod 755 /mnt/UDISK/k2tl/ffmpeg
/mnt/UDISK/k2tl/ffmpeg -hide_banner -version | head -1
du -shx $R
