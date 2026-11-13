#!/bin/bash
# Runs INSIDE the k2os-builder container (privileged, qemu-arm binfmt registered in the WSL VM):
# Debian trixie armhf chroot for X11 + KlipperScreen, unpacked on the printer at /mnt/UDISK/ks-root.
# Output: /w/out/ks-root.tar (no KlipperScreen source in it; that is cloned and copied separately).
set -euo pipefail
OUT=/w/out/ks-root.tar
PKGS=xserver-xorg-core,xserver-xorg-input-libinput,xinit,x11-xserver-utils,xinput
PKGS=$PKGS,python3,python3-gi,python3-gi-cairo,python3-cairo,gir1.2-gtk-3.0,librsvg2-common
PKGS=$PKGS,python3-jinja2,python3-requests,python3-websocket,python3-netifaces,fonts-dejavu-core,ca-certificates
mmdebstrap --mode=root --architectures=armhf --variant=minbase --include=$PKGS \
  --dpkgopt='path-exclude=/usr/share/man/*' \
  --dpkgopt='path-exclude=/usr/share/doc/*' \
  --dpkgopt='path-include=/usr/share/doc/*/copyright' \
  --dpkgopt='path-exclude=/usr/share/locale/*' \
  --dpkgopt='path-exclude=/usr/share/info/*' \
  --aptopt='Apt::Install-Recommends "false"' \
  trixie $OUT http://deb.debian.org/debian 2>&1 | grep -v -E "^(I: |Get:|Unpacking|Setting up|Selecting|Preparing)" | tail -15
chown ${OWNER:-0:0} $OUT
ls -l $OUT
