#!/bin/bash
# Runs on the printer as root, on the new Debian system, started by install/4_setup.sh. Safe to run again.
set -euo pipefail
R=/mnt/UDISK/k2install
REPO=$R/repo
D=/mnt/UDISK/debian
K=/mnt/UDISK/klipper-mainline
P=$D/printer_data
KS=/mnt/UDISK/ks-root
API=http://127.0.0.1:7125
say() { printf '\n--- %s\n' "$*"; }

say "Waiting for the clock (package downloads need the right date)"
for _ in $(seq 1 30); do
  [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && break
  sleep 2
done

say "Time zone: ${TIMEZONE:-UTC}"
TZN=${TIMEZONE:-UTC}
if [ -f "/usr/share/zoneinfo/$TZN" ]; then
  timedatectl set-timezone "$TZN"
else
  echo "unknown time zone '$TZN' (see /usr/share/zoneinfo): left at $(timedatectl show -p Timezone --value)"
fi

say "System packages (their files live on UDISK, the system partition is small)"
mkdir -p $D/apt/lists/partial $D/apt/cache/archives/partial $D/tmp $D/pip-cache
cat > /etc/apt/apt.conf.d/99k2-udisk <<EOF
Dir::State::lists "$D/apt/lists";
Dir::Cache "$D/apt/cache";
Acquire::Languages "none";
EOF
export DEBIAN_FRONTEND=noninteractive TMPDIR=$D/tmp PIP_CACHE_DIR=$D/pip-cache
apt-get -q update
apt-get -q -y --no-install-recommends install gpiod v4l-utils sudo nginx-light ustreamer curl unzip \
  python3-tornado python3-serial-asyncio python3-pil python3-distro python3-libnacl python3-paho-mqtt \
  python3-zeroconf python3-dbus-fast python3-ldap3 python3-periphery python3-venv python3-pip
apt-get clean

say "User k2 (SSH key only, passwordless sudo)"
id k2 >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo,dialout,video k2
passwd -l k2 >/dev/null
install -d -m 700 -o k2 -g k2 /home/k2/.ssh
install -m 600 -o k2 -g k2 /root/.ssh/authorized_keys /home/k2/.ssh/authorized_keys
echo "k2 ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/k2
chmod 440 /etc/sudoers.d/k2

say "Klipper"
systemctl stop klipper-k2 2>/dev/null || true
mkdir -p $K/logs
rm -rf $K/klippy-glibc
tar xzf $R/klippy-glibc.tgz -C $K
chown -R root:root $K/klippy-glibc
# klippy tries to run gcc if the helper looks older than its sources
touch $K/klippy-glibc/chelper/c_helper.so
[ -e /usr/local/sbin/k2-fw ] || { [ -f /mnt/UDISK/k2fw/k2-fw ] && install -m 755 /mnt/UDISK/k2fw/k2-fw /usr/local/sbin/k2-fw; } || true

say "Moonraker"
[ -x $D/moonraker-env/bin/python ] || python3 -m venv --system-site-packages $D/moonraker-env
$D/moonraker-env/bin/pip install -q --disable-pip-version-check --extra-index-url https://www.piwheels.org/simple \
  --only-binary streaming-form-data streaming-form-data inotify-simple preprocess-cancellation importlib_metadata apprise
sh $REPO/backups/os_build/bringup/k2_moonraker_setup.sh
# Let devices on this printer's own network use the web interface without a login
C=$P/config/moonraker.conf
sed -i '/^  192\.168\.1\.0\/24$/d' $C
for n in $(ip -4 route show proto kernel scope link | awk '{print $1}' | sort -u); do
  grep -qxF "  $n" $C || sed -i "/^trusted_clients:/a\\  $n" $C
done
[ -f $P/config/printer.cfg ] || install -m 644 $REPO/config/printer.cfg $P/config/printer.cfg

say "Mainsail and cameras"
sh $REPO/backups/os_build/bringup/k2_mainsail_setup.sh

say "Printer screen"
systemctl stop KlipperScreen 2>/dev/null || true
if [ ! -f $KS/usr/bin/xinit ]; then
  mkdir -p $KS
  tar xpf $R/ks-root.tar -C $KS --numeric-owner
fi
mkdir -p $KS/opt/ks
rm -rf $KS/opt/KlipperScreen
tar xzf $R/KlipperScreen.tgz -C $KS/opt
chown -R root:root $KS/opt/KlipperScreen
[ -f $KS/opt/ks/KlipperScreen.conf ] || install -m 644 $REPO/backups/os_build/klipperscreen/KlipperScreen.conf $KS/opt/ks/KlipperScreen.conf
install -m 755 $REPO/backups/os_build/klipperscreen/start-x.sh $KS/opt/ks/start-x.sh
# No "Screen DPMS" switch in the screen's Settings: DPMS leaves the panel green (DISPLAY.md 4.2b)
sh $REPO/klipperscreen/ks_no_dpms.sh
# No Macros button on the job screen while printing or paused
sh $REPO/klipperscreen/ks_lock_macros.sh
sh $REPO/backups/os_build/klipperscreen/ks_add_mpv.sh
sh $REPO/klipperscreen/ks_add_ffmpeg.sh
# Wi-Fi tab on the screen. Not needed on an Ethernet-only printer, so a failure here does not stop the install.
sh $REPO/klipperscreen/ks_network_wpa.sh || echo "note: the screen's Wi-Fi tab was not set up"

say "Timelapse"
sh $REPO/klipperscreen/tl_install.sh

say "Starting everything"
systemctl daemon-reload
systemctl enable -q klipper-k2 moonraker KlipperScreen
systemctl restart moonraker
systemctl restart klipper-k2
state=down
for _ in $(seq 1 60); do
  state=$(curl -s -m 5 $API/printer/info | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"]["state"])' 2>/dev/null || echo down)
  [ "$state" = ready ] && break
  sleep 3
done
systemctl restart KlipperScreen
if [ "$state" != ready ]; then
  echo "Klipper is not ready (state: $state). Last lines of its log:"
  tail -n 25 $K/logs/klippy.log || true
  exit 1
fi
say "Klipper is ready"
