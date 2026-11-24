#!/bin/bash
# K2 Plus update 2026-11-16. Runs ON the printer as root from the unpacked bundle (push.sh does all of it):
#   sudo bash install.sh                  printer.cfg + read-only FTP + heat-check tool + screen buttons,
#                                         then klippy (and KlipperScreen) restart
#   sudo bash install.sh --panel-now      also re-initialise the screen once, right now (green screen test)
#   sudo bash install.sh --panel-boot     also re-initialise the screen at every boot (after --panel-now worked)
#   sudo bash install.sh --force-config   install printer.cfg even if the live one is not the expected base
#   sudo bash install.sh --screen-only    only the printer screen (Move Z buttons, Light, Camera, no DPMS):
#                                         printer.cfg, FTP and klippy are not touched, whatever the config is
# Undo everything: sudo bash /mnt/UDISK/k2-updates/k2-update-2026-11-16/rollback.sh
# Nothing here heats or moves the printer. Refuses to run while printing or paused.
set -euo pipefail
B=$(cd "$(dirname "$0")" && pwd)
N=k2-update-2026-11-16
U=/mnt/UDISK/k2-updates
BK=$U/backup-2026-11-16
API=http://127.0.0.1:7125
PANEL_NOW=0; PANEL_BOOT=0; FORCE=0; SCREEN_ONLY=0
for a in "$@"; do
  case $a in
    --panel-now) PANEL_NOW=1;; --panel-boot) PANEL_BOOT=1;; --force-config) FORCE=1;; --screen-only) SCREEN_ONLY=1;;
    *) echo "unknown option $a"; exit 2;;
  esac
done
say() { echo "== $*"; }
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }

state=$(curl -s -m 5 "$API/printer/objects/query?print_stats=state" | python3 -c \
  'import json,sys; print(json.load(sys.stdin)["result"]["status"]["print_stats"]["state"])' 2>/dev/null || echo unknown)
case $state in printing|paused) echo "printer is $state: not updating now"; exit 1;; esac
say "printer state: $state"
mkdir -p "$U" "$BK"
# keep the bundle on UDISK, so rollback.sh is there after /tmp is cleared
[ "$B" = "$U/$N" ] || { rm -rf "${U:?}/$N"; cp -r "$B" "$U/$N"; }

RESTART=0; NEWPW=; D=/mnt/UDISK/k2ftp
if [ $SCREEN_ONLY = 0 ]; then

# ---- 1. printer.cfg (the SAVE_CONFIG block of the live file is kept) ----
CFG=$(readlink -f /mnt/UDISK/debian/printer_data/config/printer.cfg)
say "printer.cfg: $CFG"
[ -f "$BK/printer.cfg" ] || cp -p "$CFG" "$BK/printer.cfg"
set +e
# accepted bases: the 2026-11-13 file (printer.cfg.base) and this update's first release (printer.cfg.base-a)
python3 - "$CFG" "$B/printer.cfg" "$CFG.new" "$FORCE" "$B"/printer.cfg.base* <<'PY'
import sys
live, new, out, force, *bases = sys.argv[1:]
M = '#*# <---------------------- SAVE_CONFIG'
def split(p):
    t = open(p).read()
    i = t.find(M)
    return (t, '') if i < 0 else (t[:i], t[i:])
norm = lambda s: s.rstrip() + '\n'
lb, block = split(live)
if norm(lb) == norm(split(new)[0]):
    sys.exit(4)                       # already this update's printer.cfg (second run, e.g. --panel-boot)
if all(norm(lb) != norm(split(b)[0]) for b in bases) and force != '1':
    sys.exit(3)
open(out, 'w').write(norm(split(new)[0]) + ('\n' + block if block else ''))
PY
r=$?
set -e
RESTART=1
if [ $r = 4 ]; then
  say "printer.cfg already up to date"
  RESTART=0
elif [ $r = 3 ]; then
  echo "The live printer.cfg is not the expected base (changed on the printer since 2026-11-13):"
  python3 - "$CFG" "$B/printer.cfg.base" <<'PY' > "$BK/drift.diff" || true
import sys, difflib
M = '#*# <---------------------- SAVE_CONFIG'
a = open(sys.argv[2]).read().split(M)[0].splitlines(1); b = open(sys.argv[1]).read().split(M)[0].splitlines(1)
sys.stdout.writelines(difflib.unified_diff(a, b, 'expected base', 'live printer.cfg'))
PY
  cat "$BK/drift.diff"
  echo "NOT installed. Merge these changes into the new printer.cfg, or rerun with --force-config (drops them;"
  echo "the live file stays in $BK/printer.cfg)."
  exit 3
elif [ $r = 0 ]; then
  cat "$CFG.new" > "$CFG"; rm -f "$CFG.new"
  say "printer.cfg installed (backup $BK/printer.cfg)"
else
  echo "printer.cfg merge failed ($r)"; exit 1
fi

# ---- 2. read-only FTP ----
say "read-only FTP"
D=/mnt/UDISK/k2ftp
mkdir -p "$D"
rm -rf "$D/lib"
cp -r "$B/k2ftp/lib" "$B/k2ftp/k2ftp.py" "$D/"
chown -R root:root "$D/lib" "$D/k2ftp.py"; chmod -R a+rX "$D"; chmod 755 "$D/k2ftp.py"
NEWPW=
if [ ! -s "$D/k2ftp.json" ]; then
  NEWPW=$(python3 "$D/k2ftp.py" --set-password | sed 's/.*new password: //')
fi
chown k2: "$D/k2ftp.json"; chmod 600 "$D/k2ftp.json"
for d in gcodes timelapse logs; do
  p=/mnt/UDISK/debian/printer_data/$d
  [ -d "$p" ] || { echo "  note: $p does not exist (yet)"; continue; }
  runuser -u k2 -- test -r "$p" -a -x "$p" || echo "  WARNING: user k2 cannot read $p (FTP will show it empty)"
done
avail=$(df --output=avail -k /etc | tail -1)
[ "$avail" -gt 64 ] || { echo "root fs full ($avail KB free): k2-ftp.service not installed"; exit 1; }
install -m 644 "$B/k2ftp/k2-ftp.service" /etc/systemd/system/k2-ftp.service
systemctl daemon-reload
systemctl enable -q k2-ftp
systemctl restart k2-ftp
ftp_up=0
for i in $(seq 1 15); do                 # python start-up takes 2-3 s on this SoC
  sleep 1
  systemctl is-active -q k2-ftp && ss -ltn | grep -q ':21 ' && { ftp_up=1; break; }
done
[ $ftp_up = 1 ] && say "FTP running on port 21" \
  || { echo "  FTP did not start:"; journalctl -u k2-ftp -n 20 --no-pager; }

# ---- 3. heat-check tool ----
install -m 755 "$B/k2_heatcheck.py" "$U/k2_heatcheck.py"
say "heat check: python3 $U/k2_heatcheck.py   (heats! only with GO)"

# ---- 4. screen ----
if [ $PANEL_NOW = 1 ]; then
  say "screen: sending the panel init now"
  /usr/local/sbin/k2-panel-init --force || echo "  panel init failed"
fi
if [ $PANEL_BOOT = 1 ]; then
  mkdir -p /etc/systemd/system/k2-panel-init.service.d
  install -m 644 "$B/k2-panel-init-every-boot.conf" /etc/systemd/system/k2-panel-init.service.d/10-every-boot.conf
  systemctl daemon-reload
  say "screen: panel init at every boot"
fi

fi  # end of the part --screen-only skips

# ---- 5. screen buttons (Move Z, Light, Camera) and no DPMS: KlipperScreen.conf; its auto-saved #~# block is kept ----
KS=/mnt/UDISK/ks-root/opt/ks/KlipperScreen.conf
KS_RESTART=0
if [ -f "$KS" ]; then
  [ -f "$BK/KlipperScreen.conf" ] || cp -p "$KS" "$BK/KlipperScreen.conf"
  set +e
  python3 - "$KS" "$B/KlipperScreen.conf" <<'PY'
import sys
live, new = sys.argv[1:]
t = open(live).read()
i = t.find('#~# --- Do not edit below this line')
block = t[i:] if i >= 0 else ''
nl = chr(10)
out = open(new).read().rstrip() + nl + (nl + block if block else '')
if out == t:
    sys.exit(4)
open(live, 'w').write(out)
PY
  r=$?
  set -e
  case $r in
    0) say "screen: Move Z buttons swapped, Light + Camera on the main menu, DPMS off"; KS_RESTART=1;;
    4) say "screen: buttons already in place";;
    *) echo "  KlipperScreen.conf not updated ($r)";;
  esac
else
  echo "  $KS not found: screen buttons skipped"
fi

if [ $SCREEN_ONLY = 1 ]; then
  [ $KS_RESTART = 1 ] && systemctl restart KlipperScreen && say "KlipperScreen restarted"
  say "done (screen only)"
  exit 0
fi

# ---- 6. klippy restart with the new config ----
if [ $RESTART = 1 ]; then
  say "restarting klippy"
  curl -s -m 10 -X POST "$API/printer/restart" >/dev/null || true
fi
ok=0
for i in $(seq 1 45); do
  sleep 2
  st=$(curl -s -m 5 "$API/printer/info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["state"])' 2>/dev/null || echo down)
  [ "$st" = ready ] && { ok=1; break; }
done
if [ $ok = 1 ]; then
  curl -s -m 5 "$API/printer/objects/query?configfile=settings" | python3 -c '
import json, sys
s = json.load(sys.stdin)["result"]["status"]["configfile"]["settings"]
h = s["heater_generic chamber_heater"]
print("== klippy ready; chamber heater control %s Kp %s Ki %s Kd %s; light auto-off %s min" % (
    h["control"], h.get("pid_kp"), h.get("pid_ki"), h.get("pid_kd"),
    s["gcode_macro _light_vars"]["variable_auto_off_min"]))'
  if [ $KS_RESTART = 1 ]; then
    systemctl restart KlipperScreen && say "KlipperScreen restarted"
  fi
else
  echo "klippy is NOT ready:"
  curl -s -m 5 "$API/printer/info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"].get("state_message"))' || true
  echo "check it, or undo with: sudo bash $U/$N/rollback.sh"
  exit 1
fi
if [ -n "$NEWPW" ]; then
  echo "== FTP login: user k2, password $NEWPW   (shown once; only a hash is stored on the printer)"
  echo "   new password any time: sudo python3 $D/k2ftp.py --set-password && sudo chown k2: $D/k2ftp.json"
fi
say "done"
