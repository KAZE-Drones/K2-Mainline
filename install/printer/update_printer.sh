#!/bin/bash
# Bring an installed printer up to this repo checkout, ON the printer, as root:
#   sudo bash install/printer/update_printer.sh [--force] [--tz America/Chicago]
# Run it from a copy of the repo on the printer (e.g. /mnt/UDISK/k2install/repo, where step 4 puts it).
#  1. Klipper (host side): the K2 extras (k2_motor, k2_belt, k2_keepout, load cell) and the patched mcu.py,
#     the same files and patches as install/2_build.sh.
#  2. Printer screen: start-x.sh (DPMS forced off), no "Screen DPMS" switch in KlipperScreen's Settings, and
#     no Macros button on the job screen (printing or paused).
#  3. printer.cfg: replaced by config/printer.cfg, keeping the live SAVE_CONFIG block. A section or include
#     that only the live file has would be lost: the script lists them and stops; move them into
#     config/local/*.cfg next to printer.cfg (read last, overrides), or rerun with --force to drop them.
#  4. --tz: the time zone (logs, screen). Optional.
#  5. Restarts klipper, moonraker and the screen, waits for Klipper to be ready.
# Backups of everything replaced: /mnt/UDISK/k2-updates/backup-<date>/. Refuses while printing or paused.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd)
KL=/mnt/UDISK/klipper-mainline/klippy-glibc
KS=/mnt/UDISK/ks-root
API=http://127.0.0.1:7125
FORCE=0; TZN=
while [ $# -gt 0 ]; do
  case $1 in
    --force) FORCE=1;;
    --tz) TZN=${2:?--tz needs a zone name, e.g. America/Chicago}; shift;;
    *) echo "unknown option $1"; exit 2;;
  esac
  shift
done
say() { printf '\n== %s\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
for f in config/printer.cfg klippy/extras/k2_keepout.py printer_patches/klippy/mcu.py \
         backups/os_build/klipperscreen/start-x.sh klipperscreen/ks_no_dpms.sh klipperscreen/ks_lock_macros.sh; do
  [ -f "$REPO/$f" ] || { echo "$REPO/$f missing: run this from a full repo checkout"; exit 1; }
done
[ -d "$KL/extras" ] || { echo "$KL not found: is this an installed K2 Mainline printer?"; exit 1; }

state=$(curl -s -m 5 "$API/printer/objects/query?print_stats=state" | python3 -c \
  'import json,sys; print(json.load(sys.stdin)["result"]["status"]["print_stats"]["state"])' 2>/dev/null || echo unknown)
case $state in printing|paused) echo "printer is $state: not updating now"; exit 1;; esac
say "printer state: $state, repo: $REPO ($(git -C "$REPO" log -1 --format='%h %s' 2>/dev/null || echo 'no git'))"

CFG=$(readlink -f /mnt/UDISK/debian/printer_data/config/printer.cfg)
BK=/mnt/UDISK/k2-updates/backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BK/klippy/extras"

# ---- 3a. printer.cfg check first: nothing is changed if it would lose something ----
say "printer.cfg: $CFG"
set +e
python3 - "$CFG" "$REPO/config/printer.cfg" "$CFG.new" "$FORCE" <<'PY'
import re, sys
live, new, out, force = sys.argv[1:]
M = '#*# <---------------------- SAVE_CONFIG'
def split(p):
    t = open(p).read()
    i = t.find(M)
    return (t, '') if i < 0 else (t[:i], t[i:])
def heads(body):
    return [l.strip() for l in body.splitlines() if re.match(r'\s*\[[^\]]+\]', l)]
lb, block = split(live)
nb, _ = split(new)
lost = [h for h in heads(lb) if h not in heads(nb)]
if lost and force != '1':
    print("Only the live printer.cfg has these (they would be lost):")
    for h in lost:
        print("   ", h)
    print("Move them (with their lines) into config/local/<name>.cfg next to printer.cfg, then run again.")
    print("Or run again with --force to drop them (the live file is backed up either way).")
    sys.exit(3)
for h in lost:
    print("  dropped (--force):", h)
open(out, 'w').write(nb.rstrip() + '\n' + ('\n' + block if block else ''))
PY
r=$?
set -e
[ $r = 0 ] || { rm -f "$CFG.new"; [ $r = 3 ] && exit 3; echo "printer.cfg check failed ($r)"; exit 1; }

# ---- 1. Klipper host files (as install/2_build.sh) ----
say "Klipper: K2 extras and mcu.py"
cp -p "$KL/mcu.py" "$BK/klippy/"
for f in k2_motor.py k2_belt.py k2_keepout.py $(cd "$REPO/printer_patches/klippy/extras" && ls *.py); do
  [ ! -f "$KL/extras/$f" ] || cp -p "$KL/extras/$f" "$BK/klippy/extras/"
done
cp "$REPO"/klippy/extras/k2_motor.py "$REPO"/klippy/extras/k2_belt.py "$REPO"/klippy/extras/k2_keepout.py "$KL/extras/"
cp "$REPO"/printer_patches/klippy/extras/*.py "$KL/extras/"
cp "$REPO/printer_patches/klippy/mcu.py" "$KL/mcu.py"
python3 "$REPO/printer_patches/k2_mcu_blwait.py" "$KL/mcu.py"
python3 "$REPO/printer_patches/k2_mcu_autorestart.py" "$KL/mcu.py"
find "$KL" -name __pycache__ -prune -exec rm -rf {} +

# ---- 2. printer screen ----
if [ -d "$KS/opt/KlipperScreen" ]; then
  say "Screen: DPMS off, no Screen DPMS switch, no Macros during a print"
  mkdir -p "$BK/ks"; cp -p "$KS/opt/ks/start-x.sh" "$KS/opt/ks/KlipperScreen.conf" "$BK/ks/" 2>/dev/null || true
  install -m 755 "$REPO/backups/os_build/klipperscreen/start-x.sh" "$KS/opt/ks/start-x.sh"
  sh "$REPO/klipperscreen/ks_no_dpms.sh"
  sh "$REPO/klipperscreen/ks_lock_macros.sh"
fi

# ---- 3b. printer.cfg ----
cp -p "$CFG" "$BK/printer.cfg"
mkdir -p "$(dirname "$CFG")/local"
cat "$CFG.new" > "$CFG"; rm -f "$CFG.new"
say "printer.cfg replaced (live one in $BK/printer.cfg); printer-only files: $(dirname "$CFG")/local/"

# ---- 4. time zone ----
if [ -n "$TZN" ]; then
  if [ -f "/usr/share/zoneinfo/$TZN" ]; then timedatectl set-timezone "$TZN"; say "time zone: $TZN"
  else echo "unknown time zone '$TZN': left at $(timedatectl show -p Timezone --value)"; fi
fi

# ---- 5. restart ----
say "restarting klipper, moonraker, screen"
systemctl restart klipper-k2 moonraker
ok=0
for _ in $(seq 1 60); do
  sleep 3
  st=$(curl -s -m 5 "$API/printer/info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["state"])' 2>/dev/null || echo down)
  [ "$st" = ready ] && { ok=1; break; }
done
systemctl restart KlipperScreen 2>/dev/null || true
if [ $ok = 1 ]; then
  say "Klipper ready. Keep-out zones:"
  curl -s -m 5 "$API/printer/objects/query?k2_keepout" | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["result"]["status"].get("k2_keepout"))' || true
  say "done. Backups: $BK"
else
  echo "Klipper is NOT ready:"
  curl -s -m 5 "$API/printer/info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"].get("state_message"))' || true
  echo "Undo: cp $BK/printer.cfg $CFG; cp $BK/klippy/mcu.py $KL/; cp $BK/klippy/extras/*.py $KL/extras/;"
  echo "      systemctl restart klipper-k2"
  exit 1
fi
