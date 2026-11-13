#!/bin/sh
# X client for KlipperScreen inside /mnt/UDISK/ks-root (run by xinit from KlipperScreen.service).
# The K2 panel is mounted with its top to the left: rotate 90 degrees clockwise (DISPLAY.md section 8).
xrandr -o right 2>/dev/null || true
# No DPMS/screensaver: whether the GC9503CV survives DPMS off/on is untested (DISPLAY.md 4.2b).
xset -dpms; xset s off; xset s noblank
# Goodix touch: match the rotation (libinput 3x3 matrix, row-major). Verified/adjusted on the printer.
TOUCH_MATRIX="${TOUCH_MATRIX:-0 1 0 -1 0 1 0 0 1}"
for id in $(xinput list --id-only 2>/dev/null); do
    case "$(xinput list --name-only "$id" 2>/dev/null)" in
        *oodix*) xinput set-prop "$id" "Coordinate Transformation Matrix" $TOUCH_MATRIX ;;
    esac
done
exec /usr/bin/python3 /opt/KlipperScreen/screen.py -c /opt/ks/KlipperScreen.conf -l /var/log/KlipperScreen.log
