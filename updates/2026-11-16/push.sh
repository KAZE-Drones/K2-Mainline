#!/bin/bash
# From the PC (Git Bash or WSL): build the 2026-11-16 update bundle and install it on the printer over SSH.
#   bash updates/2026-11-16/push.sh --build-only                 only make updates/dist/k2-update-2026-11-16.tgz
#   bash updates/2026-11-16/push.sh <printer address> [install.sh options, e.g. --panel-now]
# SSH as user k2 with the key in $K2_KEY (default ~/.ssh/k2_printer_ed25519); install.sh runs with sudo.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$HERE/../.." && pwd)
N=k2-update-2026-11-16
KEY=${K2_KEY:-$HOME/.ssh/k2_printer_ed25519}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
D=$T/$N
mkdir -p "$D/k2ftp"
cp "$HERE/install.sh" "$HERE/rollback.sh" "$HERE/README.md" "$HERE"/printer.cfg.base* \
   "$HERE/k2-panel-init-every-boot.conf" "$D/"
cp "$P/config/printer.cfg" "$D/printer.cfg"
cp "$P/backups/os_build/klipperscreen/KlipperScreen.conf" "$D/KlipperScreen.conf"
cp "$P/printer_patches/tools/k2_heatcheck.py" "$D/"
cp -r "$P/k2ftp/k2ftp.py" "$P/k2ftp/k2-ftp.service" "$P/k2ftp/lib" "$D/k2ftp/"
find "$D" -name __pycache__ -prune -exec rm -rf {} +
# Linux line endings, whatever the Windows checkout did
find "$D" -type f \( -name '*.sh' -o -name '*.py' -o -name '*.cfg' -o -name '*.base' -o -name '*.service' \
  -o -name '*.conf' -o -name '*.md' -o -name 'printer.cfg.base*' \) -exec sed -i 's/\r$//' {} +
mkdir -p "$P/updates/dist"
tar czf "$P/updates/dist/$N.tgz" -C "$T" "$N"
echo "bundle: $P/updates/dist/$N.tgz ($(du -k "$P/updates/dist/$N.tgz" | cut -f1) KB)"
[ "${1:-}" = --build-only ] && exit 0
HOST=${1:?usage: push.sh <printer address> [install options] | --build-only}
shift
scp -i "$KEY" -o ConnectTimeout=10 "$P/updates/dist/$N.tgz" "k2@$HOST:/tmp/"
ssh -i "$KEY" -o ConnectTimeout=10 "k2@$HOST" \
  "cd /tmp && rm -rf $N && tar xzf $N.tgz && sudo bash $N/install.sh $*"
