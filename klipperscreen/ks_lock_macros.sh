#!/bin/sh
# No Macros button while a job is printing or paused. Run as root on the printer. Idempotent.
# During a job KlipperScreen shows the job screen, whose menu is [menu __print]; its Macros entry is switched
# off here. KlipperScreen's menu conditions cannot tell printing from idle (only "paused"), so the entry is
# disabled outright. Macros stays in the main menu (More), which KlipperScreen only shows with no job running.
set -eu
C=/mnt/UDISK/ks-root/opt/ks/KlipperScreen.conf
[ -f "$C" ] || { echo "$C not found"; exit 1; }
python3 - "$C" <<'EOF'
import sys
p = sys.argv[1]
s = open(p).read()
if '[menu __print macros]' in s:
    print("Macros already off during prints")
    sys.exit(0)
block = ("# No Macros while a job is printing or paused (2026-12-11): the job screen's menu leaves it out.\n"
         "[menu __print macros]\n"
         "name: {{ gettext('Macros') }}\n"
         "icon: custom-script\n"
         "panel: gcode_macros\n"
         "enable: False\n\n")
M = '#~# --- Do not edit below this line'
i = s.find(M)
s = s[:i].rstrip('\n') + '\n\n' + block + s[i:] if i >= 0 else s.rstrip('\n') + '\n\n' + block
open(p, 'w').write(s)
print("Macros off during prints (KlipperScreen job menu)")
EOF
