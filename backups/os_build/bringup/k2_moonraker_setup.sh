#!/bin/sh
# Moonraker on the K2 mainline Debian, everything big on UDISK. Run as root on the printer.
set -eu
# Moonraker master as of the install on the original printer (2026-11-12). MOONRAKER_REF=master for the newest.
MOONRAKER_REF=${MOONRAKER_REF:-a174710f5de5e4d4689d45c8c92c9dfadf738565}
D=/mnt/UDISK/debian
P=$D/printer_data
export TMPDIR=$D/tmp; mkdir -p $TMPDIR
if [ ! -d $D/moonraker/moonraker ]; then
  curl -fsSL https://github.com/Arksine/moonraker/archive/$MOONRAKER_REF.tar.gz -o $TMPDIR/mr.tgz
  mkdir -p $D/moonraker && tar xzf $TMPDIR/mr.tgz -C $D/moonraker --strip-components=1 && rm $TMPDIR/mr.tgz
fi
mkdir -p $P/logs $P/database $P/comms $P/certs $P/misc $P/systemd
# config and gcodes are REAL folders here, outside /mnt/UDISK/klipper-mainline: Moonraker reserves the
# Klipper source tree and refuses uploads/edits inside it (403 "forbidden by reserved path 'klipper'",
# 2026-11-13). The old paths stay as links so klippy's paths and older scripts keep working.
K=/mnt/UDISK/klipper-mainline
for pair in "config:$K/config" "gcodes:$K/printer_data/gcodes"; do
  name=${pair%%:*}; old=${pair#*:}
  [ -L $P/$name ] && rm $P/$name
  if [ ! -e $P/$name ]; then
    if [ -d $old ] && [ ! -L $old ]; then mv $old $P/$name; else mkdir -p $P/$name; fi
  fi
  if [ ! -e $old ]; then mkdir -p "$(dirname $old)"; ln -s $P/$name $old; fi
done
cat > $P/config/moonraker.conf <<'CFG'
# Moonraker for the K2 mainline Debian (slot A). config + gcodes live in /mnt/UDISK/debian/printer_data
# (links from /mnt/UDISK/klipper-mainline/config and .../printer_data/gcodes).
[server]
host: 0.0.0.0
port: 7125
klippy_uds_address: /tmp/klippy_uds
max_upload_size: 1024

[file_manager]
queue_gcode_uploads: False
enable_object_processing: False
enable_inotify_warnings: False

[database]

[data_store]
temperature_store_size: 600
gcode_store_size: 1000

[machine]
provider: systemd_cli
validate_service: False
validate_config: False

[authorization]
force_logins: False
cors_domains:
  *.local
  *.lan
  *://192.168.1.*
trusted_clients:
  127.0.0.0/8
  192.168.1.0/24
  ::1/128
  FE80::/10

[octoprint_compat]

[history]

[announcements]
subscriptions:

[webcam nozzle]
location: printer
service: mjpegstreamer-adaptive
target_fps: 15
stream_url: /webcam/?action=stream
snapshot_url: /webcam/?action=snapshot

[webcam chamber]
location: printer
service: mjpegstreamer-adaptive
target_fps: 15
stream_url: /webcam2/?action=stream
snapshot_url: /webcam2/?action=snapshot
CFG
cat > /etc/systemd/system/moonraker.service <<'UNIT'
[Unit]
Description=Moonraker API server (K2 mainline)
After=network-online.target klipper-k2.service
Wants=network-online.target
RequiresMountsFor=/mnt/UDISK

[Service]
Type=simple
User=root
Environment=TMPDIR=/mnt/UDISK/debian/tmp
ExecStart=/mnt/UDISK/debian/moonraker-env/bin/python /mnt/UDISK/debian/moonraker/moonraker/moonraker.py -d /mnt/UDISK/debian/printer_data
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now moonraker
sleep 12
systemctl is-active moonraker
curl -s http://127.0.0.1:7125/server/info | head -c 600; echo
