#!/bin/bash
# Undo the 2026-11-16 update on the printer: old printer.cfg and KlipperScreen.conf back, FTP and the
# every-boot screen init off, klippy + KlipperScreen restart. Run as root:  sudo bash /mnt/UDISK/k2-updates/k2-update-2026-11-16/rollback.sh
set -euo pipefail
BK=/mnt/UDISK/k2-updates/backup-2026-11-16
API=http://127.0.0.1:7125
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
CFG=$(readlink -f /mnt/UDISK/debian/printer_data/config/printer.cfg)
if [ -f "$BK/printer.cfg" ]; then
  cp -p "$CFG" "$BK/printer.cfg.rolled-back-from"
  cat "$BK/printer.cfg" > "$CFG"
  echo "== printer.cfg restored from $BK/printer.cfg"
fi
KS=/mnt/UDISK/ks-root/opt/ks/KlipperScreen.conf
if [ -f "$BK/KlipperScreen.conf" ] && [ -f "$KS" ]; then
  cat "$BK/KlipperScreen.conf" > "$KS"
  systemctl restart KlipperScreen || true
  echo "== KlipperScreen.conf restored (no Light/Camera buttons, DPMS as before)"
fi
systemctl disable --now -q k2-ftp 2>/dev/null || true
rm -f /etc/systemd/system/k2-ftp.service /etc/systemd/system/k2-panel-init.service.d/10-every-boot.conf
rmdir /etc/systemd/system/k2-panel-init.service.d 2>/dev/null || true
systemctl daemon-reload
echo "== FTP stopped and removed (files stay in /mnt/UDISK/k2ftp); screen init back to FEL boots only"
curl -s -m 10 -X POST "$API/printer/restart" >/dev/null || true
echo "== klippy restarting"
