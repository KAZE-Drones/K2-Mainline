#!/bin/sh
# Mainsail + nginx + camera streams (ustreamer: nozzle cam /webcam/, chamber cam /webcam2/) on the K2 mainline
# Debian. Run as root, with k2-cam@.service and k2-cam-*.default from bringup/ in the same directory.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
for f in k2-cam@.service k2-cam-nozzle.default k2-cam-chamber.default; do
  [ -f "$HERE/$f" ] || { echo "missing $HERE/$f (copy bringup/ next to this script)"; exit 1; }
done
# The Mainsail release that was current when the port was installed. MAINSAIL_VERSION=latest for the newest.
MAINSAIL_VERSION=${MAINSAIL_VERSION:-v2.19.0}
D=/mnt/UDISK/debian
C=/mnt/UDISK/debian/printer_data/config/moonraker.conf
sed -i '/^enable_inotify_warnings:/d; /^  \*:\/\/192\.168\.1\.\*$/d' $C
mkdir -p /mnt/UDISK/klipper-mainline/docs
export TMPDIR=$D/tmp
if [ ! -f $D/mainsail/index.html ]; then
  if [ "$MAINSAIL_VERSION" = latest ]; then U=https://github.com/mainsail-crew/mainsail/releases/latest/download/mainsail.zip
  else U=https://github.com/mainsail-crew/mainsail/releases/download/$MAINSAIL_VERSION/mainsail.zip; fi
  curl -fsSL "$U" -o $TMPDIR/mainsail.zip
  rm -rf $D/mainsail.new && mkdir -p $D/mainsail.new && unzip -q $TMPDIR/mainsail.zip -d $D/mainsail.new && rm $TMPDIR/mainsail.zip
  rm -rf $D/mainsail && mv $D/mainsail.new $D/mainsail
fi
chmod -R a+rX $D/mainsail; chmod a+x /mnt/UDISK /mnt/UDISK/debian
cat > /etc/nginx/conf.d/upstreams.conf <<'NG'
upstream apiserver { ip_hash; server 127.0.0.1:7125; }
upstream nozzlecam { server 127.0.0.1:8080; }
upstream chambercam { server 127.0.0.1:8081; }
NG
cat > /etc/nginx/sites-available/mainsail <<'NG'
map $http_upgrade $connection_upgrade { default upgrade; '' close; }
server {
    listen 80 default_server;
    access_log /var/log/nginx/mainsail-access.log;
    error_log /var/log/nginx/mainsail-error.log;
    gzip on; gzip_vary on; gzip_proxied any; gzip_proxied expired no-cache no-store private auth;
    gzip_comp_level 4; gzip_buffers 16 8k; gzip_http_version 1.1;
    gzip_types text/plain text/css text/xml text/javascript application/javascript application/x-javascript application/json application/xml;
    root /mnt/UDISK/debian/mainsail;
    index index.html;
    server_name _;
    client_max_body_size 0;
    proxy_request_buffering off;
    location / { try_files $uri $uri/ /index.html; }
    location = /index.html { add_header Cache-Control "no-store, no-cache, must-revalidate"; }
    location /websocket { proxy_pass http://apiserver/websocket; proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection $connection_upgrade;
        proxy_set_header Host $http_host; proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for; proxy_read_timeout 86400; }
    location ~ ^/(printer|api|access|machine|server)/ { proxy_pass http://apiserver$request_uri;
        proxy_http_version 1.1; proxy_set_header Host $http_host; proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for; proxy_set_header X-Scheme $scheme; }
    location /webcam/ { postpone_output 0; proxy_buffering off; proxy_ignore_headers X-Accel-Buffering;
        access_log off; error_log off; proxy_pass http://nozzlecam/; }
    location /webcam2/ { postpone_output 0; proxy_buffering off; proxy_ignore_headers X-Accel-Buffering;
        access_log off; error_log off; proxy_pass http://chambercam/; }
}
NG
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/mainsail /etc/nginx/sites-enabled/mainsail
nginx -t 2>&1 | tail -1
systemctl reload nginx
# cameras: ustreamer, MJPEG passthrough from the camera (no CPU encode), one instance per camera, found by
# its /dev/v4l/by-id path. The chamber cam is on USB port 0 and only exists while the Micro USB is unplugged.
systemctl disable --now k2-nozzlecam 2>/dev/null || true
rm -f /etc/systemd/system/k2-nozzlecam.service
install -m 644 "$HERE/k2-cam@.service" /etc/systemd/system/k2-cam@.service
install -m 644 "$HERE/k2-cam-nozzle.default" /etc/default/k2-cam-nozzle
install -m 644 "$HERE/k2-cam-chamber.default" /etc/default/k2-cam-chamber
systemctl daemon-reload
systemctl enable --now k2-cam@nozzle k2-cam@chamber
systemctl restart moonraker
sleep 8
echo "nginx $(systemctl is-active nginx) moonraker $(systemctl is-active moonraker) nozzle cam $(systemctl is-active k2-cam@nozzle) chamber cam $(systemctl is-active k2-cam@chamber)"
curl -s -o /dev/null -w "mainsail index %{http_code}\n" http://127.0.0.1/
curl -s -o /dev/null -w "api via nginx %{http_code}\n" http://127.0.0.1/server/info
curl -s -o /tmp/snap.jpg -w "nozzle snapshot %{http_code} %{size_download} bytes\n" "http://127.0.0.1/webcam/?action=snapshot"
curl -s -o /tmp/snap2.jpg -w "chamber snapshot %{http_code} %{size_download} bytes\n" "http://127.0.0.1/webcam2/?action=snapshot"
