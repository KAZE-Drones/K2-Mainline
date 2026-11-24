#!/bin/bash
# Runs INSIDE the k2os-builder container as root, --privileged (see build.sh).
# Debian stable armhf minbase -> /w/out/rootfsA_mainline.ext4 (exactly 300 MiB).
# Needs build_kernel.sh to have run first (modules).
set -euo pipefail
W=/w; SRC=/src
R=$W/rootfs
SUITE=${SUITE:-trixie}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
IMG=$W/out/rootfsA_mainline.ext4
IMG_MIB=300
KREL=$(cat $W/out/kernelrelease)
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1794355200}   # 2026-11-11 00:00 UTC

# --- qemu-user for armhf chroots
mountpoint -q /proc/sys/fs/binfmt_misc || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-arm ]; then
  printf '%s' ':qemu-arm:M::\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-arm-static:F' \
    > /proc/sys/fs/binfmt_misc/register
fi

PKGS=systemd-sysv,systemd-timesyncd,systemd-resolved,udev,dbus,kmod,netbase,iproute2,iputils-ping
PKGS=$PKGS,wpasupplicant,iw,wireless-regdb,firmware-brcm80211,openssh-server,ca-certificates
PKGS=$PKGS,libubootenv-tool,e2fsprogs,procps,less,nano,usbutils,tzdata,kexec-tools
PKGS=$PKGS,python3,python3-cffi,python3-greenlet,python3-jinja2,python3-serial,python3-markupsafe,python3-numpy

# The debootstrap result is cached as a tarball; REFRESH=1 re-downloads it.
BASE=$W/cache/base-$SUITE-armhf.tar
mkdir -p $W/cache
[ "${REFRESH:-0}" = 1 ] && rm -f $BASE
[ -s $BASE ] || \
mmdebstrap --mode=root --architectures=armhf --variant=minbase \
  --components=main,non-free-firmware --include=$PKGS \
  --dpkgopt='path-exclude=/usr/share/man/*' \
  --dpkgopt='path-exclude=/usr/share/doc/*' \
  --dpkgopt='path-include=/usr/share/doc/*/copyright' \
  --dpkgopt='path-exclude=/usr/share/locale/*' \
  --dpkgopt='path-exclude=/usr/share/info/*' \
  --aptopt='Apt::Install-Recommends "false"' \
  $SUITE $BASE $MIRROR 2>&1 | grep -v -E "^(I: |Get:|Unpacking|Setting up|Selecting|Preparing)" | tail -20
rm -rf $R; mkdir -p $R
tar -xpf $BASE -C $R --numeric-owner
test -x $R/usr/bin/python3
# firmware-brcm80211 carries every Broadcom chip; keep only the 4345x SDIO family
find $R/usr/lib/firmware \( -type f -o -type l \) ! -name "*4345*" -delete
find $R/usr/lib/firmware -type d -empty -delete

# --- overlay (configuration, placeholders, units)
cp -a --no-preserve=ownership $SRC/rootfs_overlay/. $R/
chown -R 0:0 $R/etc $R/root
# The overlay is read from an NTFS mount where every mode shows as 777. That left /root
# world-writable and sshd refused the key ("bad ownership or modes for directory /root",
# FEL boot 2026-11-12). Normalise everything the overlay touched, then tighten.
(cd $SRC/rootfs_overlay && find . -mindepth 1) | while read -r p; do
  if [ -d "$R/$p" ]; then chmod 755 "$R/$p"
  elif [ -f "$R/$p" ]; then case "$p" in ./usr/local/sbin/*|./usr/local/bin/*) chmod 755 "$R/$p";; *) chmod 644 "$R/$p";; esac; fi
done
chmod 700 $R/root
chmod 700 $R/root/.ssh; chmod 600 $R/root/.ssh/authorized_keys
chmod 600 $R/etc/wpa_supplicant/wpa_supplicant-wlan0.conf
echo k2-mainline > $R/etc/hostname
printf '127.0.0.1 localhost\n127.0.1.1 k2-mainline\n::1 localhost ip6-localhost ip6-loopback\n' > $R/etc/hosts
mkdir -p $R/mnt/UDISK

# --- Wi-Fi firmware: AP6256 = BCM43456 (brcmfmac asks for brcmfmac43456-sdio.*;
#     the 43455 names are added too in case the chip id maps there)
FW=$R/usr/lib/firmware/brcm
mkdir -p $FW/k2-vendor
cp /os_extract/wifi/fw_bcm43456c5_ag.bin /os_extract/wifi/nvram_ap6256.txt $FW/k2-vendor/
for chip in 43456 43455; do
  cp /os_extract/wifi/nvram_ap6256.txt "$FW/brcmfmac$chip-sdio.creality,k2-plus.txt"
done
cp /os_extract/wifi/nvram_ap6256.txt $FW/brcmfmac43456-sdio.txt
if [ ! -e $FW/brcmfmac43456-sdio.bin ]; then
  # Debian ships no 43456 blob: use the vendor (bcmdhd) one. UNTESTED with brcmfmac.
  cp /os_extract/wifi/fw_bcm43456c5_ag.bin $FW/brcmfmac43456-sdio.bin
  echo "note: brcmfmac43456-sdio.bin = vendor fw_bcm43456c5_ag.bin"
else
  echo "note: brcmfmac43456-sdio.bin comes from Debian firmware-brcm80211"
fi
chmod 644 $FW/*.txt $FW/brcmfmac43456-sdio.bin $FW/k2-vendor/*
ls $FW | grep -E "43456|creality|k2-vendor|43455-sdio.(bin|clm_blob)" | sed "s/^/  fw: /"

# --- kernel modules
mkdir -p $R/usr/lib/modules
rm -rf $R/usr/lib/modules/$KREL
cp -a --no-preserve=ownership $W/out/modules/lib/modules/$KREL $R/usr/lib/modules/
rm -f $R/usr/lib/modules/$KREL/build $R/usr/lib/modules/$KREL/source
depmod -b $R/usr $KREL 2>/dev/null || depmod -b $R $KREL

# --- in-chroot configuration
chroot $R /bin/sh -e <<'EOF'
passwd -l root >/dev/null
systemctl enable systemd-networkd systemd-resolved systemd-timesyncd ssh \
  k2-ssh-hostkeys.service wpa_supplicant@wlan0.service serial-getty@ttyS0.service >/dev/null 2>&1
systemctl enable klipper-k2.service >/dev/null 2>&1  # proven on the printer 2026-11-12
systemctl enable k2-panel-init.service >/dev/null 2>&1  # LCD init when U-Boot did not do it
systemctl enable k2-failsafe.service >/dev/null 2>&1  # no network 8 min after boot -> back to stock (install/4_setup.sh turns it off)
systemctl enable KlipperScreen.service >/dev/null 2>&1  # runs only if /mnt/UDISK/ks-root exists (build_ks_root.sh)
systemctl mask systemd-networkd-wait-online.service >/dev/null 2>&1
rm -f /etc/ssh/ssh_host_*
: > /etc/machine-id
rm -f /var/lib/dbus/machine-id
apt-get clean
rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /var/log/*.log /var/log/apt/* /tmp/* /usr/lib/python3*/__pycache__ 2>/dev/null || true
find /usr/lib/python3* /usr/lib/python3/dist-packages -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null || true
find /usr/lib/python3/dist-packages/numpy -type d \( -name tests -o -name _examples \) -prune -exec rm -rf {} + 2>/dev/null || true
dpkg-query -W -f '${Package} ${Version}\n' > /tmp/pkgs
EOF
mv $R/tmp/pkgs $W/out/rootfs_packages.txt
printf 'deb %s %s main non-free-firmware\ndeb http://security.debian.org/debian-security %s-security main non-free-firmware\n' \
  "$MIRROR" "$SUITE" "$SUITE" > $R/etc/apt/sources.list
echo "rootfs tree: $(du -sm --apparent-size $R | cut -f1) MiB apparent, $(du -sm $R | cut -f1) MiB on disk"

# --- ext4 image, exactly the size of the rootfsA partition
rm -f $IMG
mke2fs -q -t ext4 -b 4096 -L rootfsA -m 1 -U 4b324d4c-0000-4000-8000-726f6f746641 \
  -O ^orphan_file,^metadata_csum_seed -E lazy_itable_init=0,lazy_journal_init=0,hash_seed=4b324d4c-0000-4000-8000-726f6f746641 \
  -d $R $IMG ${IMG_MIB}M
e2fsck -fn $IMG
[ $(stat -c %s $IMG) -le $((IMG_MIB*1048576)) ]
dumpe2fs -h $IMG 2>/dev/null | grep -E "Block count|Free blocks|Block size|Filesystem features"
chown ${OWNER:-0:0} $IMG $W/out/rootfs_packages.txt
echo "rootfs image done: $(stat -c %s $IMG) bytes"
