#!/bin/bash
# Put YOUR ssh public key and/or Wi-Fi config into a COPY of the rootfs image
# before flashing. No root needed (uses debugfs from e2fsprogs).
#
#   customize_image.sh rootfsA_mainline.ext4 [--key id_ed25519.pub] [--wpa wpa_supplicant-wlan0.conf]
#
# Writes <image>.custom next to the image; the original is not modified.
# The sha256 of the result differs from the one in OS_BUILD.md (expected).
set -euo pipefail
IMG=${1:?image}; shift
OUT=$IMG.custom
KEY=; WPA=
while [ $# -gt 0 ]; do
  case $1 in
    --key) KEY=$2; shift 2 ;;
    --wpa) WPA=$2; shift 2 ;;
    *) echo "unknown option $1"; exit 1 ;;
  esac
done
[ -n "$KEY$WPA" ] || { echo "nothing to do: give --key and/or --wpa"; exit 1; }
DEBUGFS=$(command -v debugfs || echo /usr/sbin/debugfs)
E2FSCK=$(command -v e2fsck || echo /usr/sbin/e2fsck)
cp "$IMG" "$OUT"
put() { # put LOCALFILE /path/in/image
  "$DEBUGFS" -w "$OUT" -R "rm $2" >/dev/null 2>&1 || true
  "$DEBUGFS" -w "$OUT" -f - >/dev/null <<EOF
write $1 $2
sif $2 mode 0100600
sif $2 uid 0
sif $2 gid 0
EOF
}
if [ -n "$KEY" ]; then
  grep -q -E '^(ssh-|ecdsa-|sk-)' "$KEY" || { echo "$KEY does not look like a public key"; exit 1; }
  ! grep -q "PRIVATE KEY" "$KEY" || { echo "$KEY is a PRIVATE key, refusing"; exit 1; }
  put "$KEY" /root/.ssh/authorized_keys
  echo "installed $(grep -c . "$KEY") key line(s) as /root/.ssh/authorized_keys"
fi
if [ -n "$WPA" ]; then
  put "$WPA" /etc/wpa_supplicant/wpa_supplicant-wlan0.conf
  echo "installed $WPA as /etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
fi
"$E2FSCK" -fn "$OUT" >/dev/null && echo "fsck clean: $OUT"
sha256sum "$OUT"
