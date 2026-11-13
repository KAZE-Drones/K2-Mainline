#!/bin/sh
# Runs inside the qemu guest (from the fake UDISK) via systemd.run=. Prints to
# the console and powers the guest off. Test-only; not part of the image.
exec > /dev/console 2>&1
fail=0
chk() { # chk "description" command...
  d=$1; shift
  if "$@" >/dev/null 2>&1; then echo "SELFTEST ok   : $d"; else echo "SELFTEST FAIL : $d"; fail=1; fi
}
echo "SELFTEST start: $(uname -srm)"
# bring up the normal boot target (systemd.run replaces the default target)
timeout 240 systemctl start multi-user.target
systemctl start mnt-UDISK.mount
echo "SELFTEST state: $(systemctl is-system-running)"
systemctl --failed --no-legend --plain | sed 's/^/SELFTEST failed-unit: /'
chk "root is ext4 from PARTLABEL=rootfsA" sh -c 'findmnt -n -o SOURCE,FSTYPE / | grep -q ext4 && [ "$(readlink -f /dev/disk/by-partlabel/rootfsA)" = "$(findmnt -n -o SOURCE /)" ]'
chk "/mnt/UDISK mounted from fstab"       mountpoint -q /mnt/UDISK
chk "root password locked"                sh -c 'passwd -S root | grep -q "^root L"'
chk "authorized_keys has no key"          sh -c '! grep -v "^#" /root/.ssh/authorized_keys | grep -q .'
chk "sshd: password auth off"             sh -c 'sshd -T | grep -qx "passwordauthentication no"'
chk "sshd: kbd-interactive off"           sh -c 'sshd -T | grep -qx "kbdinteractiveauthentication no"'
chk "sshd active, host keys generated"    sh -c 'systemctl is-active -q ssh && test -s /etc/ssh/ssh_host_ed25519_key'
chk "serial-getty@ttyS0 enabled"          systemctl is-enabled -q serial-getty@ttyS0.service
chk "getty running on this console"       sh -c 'systemctl is-active -q serial-getty@ttyAMA0.service'
chk "klipper-k2 disabled by default"      sh -c '[ "$(systemctl is-enabled klipper-k2.service)" = disabled ]'
chk "wpa_supplicant@wlan0 enabled"        systemctl is-enabled -q wpa_supplicant@wlan0.service
chk "wpa conf has no network block"       sh -c '! grep -v "^#" /etc/wpa_supplicant/wpa_supplicant-wlan0.conf | grep -q "network="'
chk "modules match running kernel"        test -d /lib/modules/$(uname -r)/kernel
chk "modprobe brcmfmac"                   modprobe brcmfmac
chk "modprobe uvcvideo"                   modprobe uvcvideo
chk "modprobe goodix_ts"                  modprobe goodix_ts
chk "brcmfmac 43456 firmware + nvram"     sh -c 'test -s /lib/firmware/brcm/brcmfmac43456-sdio.bin && test -s /lib/firmware/brcm/brcmfmac43456-sdio.txt'
chk "fw_setenv / fw_printenv installed"   sh -c 'command -v fw_setenv && command -v fw_printenv'
chk "python3 imports klippy deps"         python3 -c "import cffi, greenlet, jinja2, serial, markupsafe, numpy"
chk "cffi can dlopen libc"                python3 -c "import cffi; f=cffi.FFI(); f.cdef('int getpid(void);'); assert f.dlopen(None).getpid() > 0"
# the unit itself, against the stand-in klippy.py on the fake UDISK
systemctl start klipper-k2.service; sleep 3
journalctl -u klipper-k2.service --no-pager -o cat | grep FAKE-KLIPPY || true
chk "klipper-k2 unit ran klippy.py"       sh -c 'journalctl -u klipper-k2.service --no-pager -o cat | grep -q "FAKE-KLIPPY OK"'
echo "SELFTEST mem: $(free -m | awk '/Mem:/{print $3" MiB used of "$2}')  rootfs: $(df -m / | awk 'NR==2{print $3" MiB used, "$4" MiB free"}')"
[ $fail = 0 ] && echo "SELFTEST RESULT: PASS" || echo "SELFTEST RESULT: FAIL"
sync
exit 0
