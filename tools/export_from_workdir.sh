#!/bin/bash
# Copy the publishable part of the K2 Plus work folder into this repo. Allowlist only: a file that is
# not listed below never gets in, so new dumps, logs or private files in the work folder stay out.
#
#   tools/export_from_workdir.sh <work folder> [--deny <file>]
#
# --deny <file>: one private string per line (passwords, ntfy topics, e-mail, ...). The file lives
# OUTSIDE the repo; the export fails if any of its strings shows up in the exported files.
#
# Never exported: eMMC/partition dumps, the stock MCU dump, Creality's firmware, tools and libraries,
# AI models, kernel/boot/rootfs images, klippy logs and bus captures, photos, the full Klipper tree
# (fw/klipper becomes one patch on the upstream commit it is based on).
set -euo pipefail
SRC=$(cd "${1:?usage: $0 <work folder> [--deny <file>]}" && pwd)
DENY=
[ "${2:-}" = --deny ] && DENY=${3:?--deny needs a file}
DST=$(cd "$(dirname "$0")/.." && pwd)
shopt -s nullglob globstar dotglob

# "source[:destination]" (destination relative to the repo; default = same path)
FILES=(
  README.md:PORT_NOTES.md STATUS.md HOST_PORT.md
  config/printer.cfg config/test_main_only.cfg
  klippy/extras/k2_motor.py klippy/extras/k2_belt.py klippy/test_k2_motor.py
  printer_patches/k2_mcu_autorestart.py printer_patches/k2_mcu_blwait.py
  printer_patches/klippy/mcu.py printer_patches/klippy/extras/load_cell_probe.py
  printer_patches/klippy/extras/trigger_analog.py printer_patches/tools/lcmeas.py
  printer_patches/tools/k2_heatcheck.py
  printer_patches/init.d/klipper_mainline
  k2ftp/k2ftp.py k2ftp/k2-ftp.service 'k2ftp/lib/**'
  'updates/*/*.sh' 'updates/*/*.md' 'updates/*/*.conf' 'updates/*/printer.cfg.base*'
  'mcu/*'
  k2ai/build_detect.sh k2ai/build_ncnn.sh k2ai/k2-ai.service k2ai/k2ai.example.json
  k2ai/k2ai_guard.py k2ai/src/k2ai_detect.cpp
  k2fw/k2-fw k2fw/k2_fw_pack.py
  'stock/*.sh' 'stock/*.py'
  slicer/flatten_profiles.py 'slicer/flat/*.json'
  backups/BELT_TENSIONER.md backups/BOOTLOADER.md backups/MOTOR_PROTOCOL.md backups/OS_EXTRACT.md
  backups/RECOVERY.md backups/upstream_bug_load_cell_leak.md backups/motor_param_ids.txt
  'backups/mainline_test/shaper_*/*.csv'
  'backups/os_build/*.md' backups/os_build/Dockerfile.builder 'backups/os_build/*.sh' 'backups/os_build/*.py'
  backups/os_build/kernel.config backups/os_build/kernel.config.fragment
  'backups/os_build/kernel-patches/*.patch' 'backups/os_build/*.dts' backups/os_build/rootfs_packages.txt
  'backups/os_build/bringup/*' 'backups/os_build/klipperscreen/*' 'backups/os_build/rootfs_overlay/**'
  'klipperscreen/*'
  backups/bootlogo/make_bootlogo.py
)

die() { echo "EXPORT FAILED: $*" >&2; exit 1; }
n=0
cd "$SRC"
for entry in "${FILES[@]}"; do
  pat=${entry%%:*}; to=
  [ "$entry" != "$pat" ] && to=${entry#*:}
  matched=0
  for f in $pat; do
    [ -f "$f" ] || continue
    case "$f" in */__pycache__/*|*.pyc|*/__pycache__) continue;; esac
    d="$DST/${to:-$f}"
    mkdir -p "$(dirname "$d")"
    cp "$f" "$d"; n=$((n + 1)); matched=1
  done
  [ $matched = 1 ] || echo "warning: nothing matches $pat" >&2
done

# Klipper MCU changes as one patch on the upstream commit they are based on
if [ -d fw/klipper/.git ]; then
  base=$(git -C fw/klipper rev-parse --short HEAD)
  out="$DST/fw/klipper-$base-k2.patch"
  mkdir -p "$DST/fw"
  {
    echo "K2 Plus MCU changes on top of upstream Klipper (https://github.com/Klipper3d/klipper) commit $base."
    echo "Apply:  git clone https://github.com/Klipper3d/klipper && cd klipper && git checkout $base && git apply $(basename "$out")"
    echo
    git -C fw/klipper diff HEAD
  } > "$out"
  n=$((n + 1))
fi
echo "copied $n files into $DST"

# WSL helper scripts run as root with absolute /home/<user>/ paths: make them user-neutral
for f in "$DST"/backups/os_build/bringup/*.sh; do
  sed -i -E 's#/home/[A-Za-z0-9_.-]+/#${K2_WSL_HOME:-$HOME}/#g' "$f"
done

# The overlay ships placeholders only: no Wi-Fi password, no SSH key.
W="$DST/backups/os_build/rootfs_overlay/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
[ -f "$W" ] && grep -Eq '^[[:space:]]*(psk|password|ssid)=' "$W" && die "Wi-Fi credentials in $W"
K="$DST/backups/os_build/rootfs_overlay/root/.ssh/authorized_keys"
[ -f "$K" ] && grep -Eq '^(ssh-|ecdsa-|sk-)' "$K" && die "an SSH key is in $K (the repo ships the placeholder)"

# Secret scan over the whole repo (this script excluded)
hits=$(grep -rIlE -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e '^[[:space:]]*psk=' -e 'ntfy\.sh/[A-Za-z0-9_-]{6,}' \
       --exclude-dir=.git --exclude=export_from_workdir.sh "$DST" || true)
[ -z "$hits" ] || die "secret-looking content in: $hits"
if [ -n "$DENY" ]; then
  [ -f "$DENY" ] || die "deny file $DENY not found"
  hits=$(grep -rIlF -f <(tr -d '\r' < "$DENY" | grep -v '^[[:space:]]*$') --exclude-dir=.git "$DST" || true)
  [ -z "$hits" ] || die "a private string from the deny file is in: $hits"
fi
echo "secret scan clean"
