#!/bin/sh
# Remove "Screen DPMS" from KlipperScreen's Settings menu. Run as root on the printer. Idempotent.
# DPMS off stops the LCD's pixel clock and the GC9503CV panel wakes up green until a power cycle
# (backups/os_build/DISPLAY.md 4.2b), so the switch must not be offered. With the entry gone, KlipperScreen
# also stops filling in its default use_dpms = True when the config has no use_dpms line; start-x.sh
# still forces use_dpms False in the config at every start.
set -eu
P=/mnt/UDISK/ks-root/opt/KlipperScreen/ks_includes/config.py
[ -f "$P" ] || { echo "$P not found"; exit 1; }
python3 - "$P" <<'EOF'
import os, re, sys
p = sys.argv[1]
s = open(p).read()
# The settings entry: '{ "use_dpms": { ... } },' inside configurable_options (no nested braces in it).
pat = re.compile(r'\n[ \t]*\{\s*"use_dpms":\s*\{[^{}]*\}\s*\},')
if '"use_dpms": {' not in s:
    print("Screen DPMS option already removed")
    sys.exit(0)
s2, n = pat.subn('', s, count=1)
if n != 1:
    sys.exit("config.py layout changed upstream: Screen DPMS option NOT removed")
if not os.path.exists(p + '.orig'):
    open(p + '.orig', 'w').write(s)
open(p, 'w').write(s2)
print("Screen DPMS option removed from the Settings menu (original in config.py.orig)")
EOF
