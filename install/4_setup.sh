#!/bin/bash
# Step 4 of 4, on your PC, once the printer has rebooted into Debian. Installs Klipper, Moonraker, Mainsail,
# the printer screen, cameras and FTP. Safe to run again if it stops part way. Heats and moves nothing.
. "$(dirname "$0")/common.sh"

say "Waiting for the printer to come back on Debian (up to 10 minutes)"
up=0
for _ in $(seq 1 40); do
  if on_debian 'grep -q trixie /etc/os-release' 2>/dev/null; then up=1; break; fi
  sleep 15
done
if [ $up = 0 ]; then
  cat >&2 <<EOF

STOPPED: no answer from Debian at $PRINTER_IP.
 - The address may have changed. Look for a device named k2-mainline on your router, put the new address
   in install/config, and run this step again.
 - If the printer shows Creality's screen, it had no network and went back to stock by itself.
   Check WIFI_NAME and WIFI_PASSWORD in install/config (or plug in Ethernet), then run steps 2 and 3 again.
EOF
  exit 1
fi

R=/mnt/UDISK/k2install
say "Copying files to the printer"
on_debian "mkdir -p $R/repo"
tar -C "$ROOT" -czf - backups/os_build/bringup backups/os_build/klipperscreen klipperscreen config/printer.cfg \
    install/printer | on_debian "tar xzf - -C $R/repo"
for f in klippy-glibc.tgz KlipperScreen.tgz ks-root.tar; do
  if [ -s "$DIST/$f" ]; then send on_debian "$DIST/$f" "$R/$f"; else die "dist/$f is missing. Run step 2."; fi
done

say "Installing on the printer (20-40 minutes, it downloads packages)"
on_debian "TIMEZONE='$TIMEZONE' bash $R/repo/install/printer/setup_debian.sh" || die "see the message above. You can run this step again."

say "Installing the latest update (FTP, screen buttons, heat check)"
bash "$ROOT/updates/2026-11-16/push.sh" --build-only
N=k2-update-2026-11-16
send on_debian "$ROOT/updates/dist/$N.tgz" "/tmp/$N.tgz"
on_debian "cd /tmp && rm -rf $N && tar xzf $N.tgz && bash $N/install.sh" || die "the update did not finish. You can run this step again."

say "Locking down SSH"
as_k2 'sudo -n true' || die "could not log in as user k2. Root login was left on so you can fix this."
on_debian "systemctl disable -q k2-failsafe 2>/dev/null || true
  rm -f $R/ks-root.tar $R/klippy-glibc.tgz $R/KlipperScreen.tgz
  sed -i 's/^PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config.d/10-k2-keyonly.conf
  systemctl reload ssh"

say "Done"
cat <<EOF
  Web interface:  http://$PRINTER_IP
  SSH:            ssh -i $KEY k2@$PRINTER_IP
  FTP (read-only): user k2, the password printed above. It is only shown once.

Now do the first-run checks in the README before your first print.
EOF
