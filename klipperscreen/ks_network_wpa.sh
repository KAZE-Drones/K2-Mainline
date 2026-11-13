#!/bin/sh
# Make KlipperScreen's Network panel work on this OS (wpa_supplicant + systemd-networkd, no
# NetworkManager). Run as root on the printer with wpa_nm.py next to this script. Idempotent.
#  1. ks_includes/wpa_nm.py: wpa_supplicant control-socket back end with SdbusNm's methods
#  2. panels/network.py: use it when sdbus_block (NetworkManager bindings) is missing
#  3. KlipperScreen.service: bind /run/wpa_supplicant into the chroot
#  4. wpa_supplicant: update_config=1 (file + running daemon) so networks added on the screen persist
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
R=/mnt/UDISK/ks-root
KS=$R/opt/KlipperScreen
CONF=/etc/wpa_supplicant/wpa_supplicant-wlan0.conf

[ -f "$HERE/wpa_nm.py" ] || { echo "wpa_nm.py missing next to $0"; exit 1; }
install -m 644 "$HERE/wpa_nm.py" "$KS/ks_includes/wpa_nm.py"

P=$KS/panels/network.py
if ! grep -q "wpa_nm" "$P"; then
    cp -n "$P" "$P.orig"
    python3 - "$P" <<'EOF'
import sys
p = sys.argv[1]
s = open(p).read()
old_enum = "from sdbus_block.networkmanager import enums\n"
old_nm = "from ks_includes.sdbus_nm import SdbusNm\n"
assert old_enum in s and old_nm in s, "network.py imports changed upstream"
s = s.replace(old_enum, "")
s = s.replace(old_nm,
    "try:\n"
    "    from sdbus_block.networkmanager import enums\n"
    "    from ks_includes.sdbus_nm import SdbusNm\n"
    "except ImportError:  # K2: no NetworkManager on this OS, wpa_supplicant back end\n"
    "    from ks_includes.wpa_nm import WpaNm as SdbusNm, enums\n")
open(p, "w").write(s)
EOF
    echo "patched $P (original in network.py.orig)"
fi

U=$(systemctl show -p FragmentPath --value KlipperScreen)
if ! grep -q "/run/wpa_supplicant" "$U"; then
    cp -n "$U" "$U.bak_wpa"
    sed -i 's#^BindPaths=/dev /tmp$#BindPaths=/dev /tmp /run/wpa_supplicant#' "$U"
    grep -q "/run/wpa_supplicant" "$U" || { echo "BindPaths line not found in $U"; exit 1; }
    systemctl daemon-reload
    echo "KlipperScreen.service: /run/wpa_supplicant bound"
fi

if ! grep -q "^update_config=1" "$CONF"; then
    cp -n "$CONF" "$CONF.bak_ks"
    sed -i 's/^update_config=0$/update_config=1/' "$CONF"
    grep -q "^update_config=1" "$CONF" || echo "update_config=1" >> "$CONF"
    wpa_cli -i wlan0 set update_config 1 >/dev/null
    echo "wpa_supplicant: update_config=1"
fi
echo "done; restart KlipperScreen to load: systemctl restart KlipperScreen"
