#!/bin/sh
# X client for KlipperScreen inside /mnt/UDISK/ks-root (run by xinit from KlipperScreen.service).
# The K2 panel is mounted with its top to the left: rotate 90 degrees clockwise (DISPLAY.md section 8).
xrandr -o right 2>/dev/null || true
# No DPMS/screensaver: DPMS off stops the TCON pixel clock, and the GC9503CV comes back green (stays green
# until a power cycle; Linux has no driver to re-init it). DISPLAY.md 4.2b.
xset -dpms; xset s off; xset s noblank
# KlipperScreen turns DPMS back on by itself when its config has no use_dpms line (its built-in default
# is True), or when "Screen DPMS" was switched on in its Settings (saved as "#~# use_dpms = True" below
# the do-not-edit line, which overrides [main]). Force it off in both places at every start.
CONF=/opt/ks/KlipperScreen.conf
if [ -f "$CONF" ]; then
    sed -i -E 's/^((#~#[[:space:]]*)?use_dpms[[:space:]]*[=:]).*/\1 False/' "$CONF"
    if ! grep -qE '^use_dpms[[:space:]]*[=:]' "$CONF"; then
        if grep -q '^\[main\]' "$CONF"; then
            sed -i '0,/^\[main\]/s//[main]\nuse_dpms: False/' "$CONF"
        else
            sed -i '1i [main]\nuse_dpms: False\n' "$CONF"
        fi
    fi
fi
# Goodix touch: match the rotation (libinput 3x3 matrix, row-major). Verified/adjusted on the printer.
TOUCH_MATRIX="${TOUCH_MATRIX:-0 1 0 -1 0 1 0 0 1}"
for id in $(xinput list --id-only 2>/dev/null); do
    case "$(xinput list --name-only "$id" 2>/dev/null)" in
        *oodix*) xinput set-prop "$id" "Coordinate Transformation Matrix" $TOUCH_MATRIX ;;
    esac
done
exec /usr/bin/python3 /opt/KlipperScreen/screen.py -c /opt/ks/KlipperScreen.conf -l /var/log/KlipperScreen.log
