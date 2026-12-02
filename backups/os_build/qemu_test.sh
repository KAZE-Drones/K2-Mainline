#!/bin/bash
# Runs INSIDE the k2os-builder container (see build.sh).
# Smoke test only: boots the SAME kernel binary (zImage WITHOUT the appended K2
# DTB) and a COPY of the rootfs image under `qemu-system-arm -M virt`.
# This proves kernel<->userspace, systemd, fstab, the python stack and the
# service configuration. It is NOT a board test: no T113 peripheral is involved.
set -euo pipefail
W=/w; SRC=/src; T=$W/qemu; LOG=$W/out/qemu_boot.log
rm -rf $T; mkdir -p $T/udisk/klipper-mainline/klippy-glibc $T/udisk/klipper-mainline/config
# stand-in for /mnt/UDISK/klipper-mainline: imports what klippy imports, then exits
cat > $T/udisk/klipper-mainline/klippy-glibc/klippy.py <<'EOF'
import sys, cffi, greenlet, jinja2, serial, markupsafe
import numpy
print("FAKE-KLIPPY OK python", sys.version.split()[0], "cffi", cffi.__version__,
      "greenlet", greenlet.__version__, "jinja2", jinja2.__version__,
      "pyserial", serial.__version__, "numpy", numpy.__version__, "args", sys.argv[1:])
EOF
mkdir -p $T/udisk/klipper-mainline/logs
# GPT disk with the same partition NAMES the real eMMC has (rootfsA, UDISK)
D=$T/disk.img
truncate -s 400M $D
printf 'label: gpt\nstart=2048, size=614400, name=rootfsA\nstart=616448, size=131072, name=UDISK\n' | sfdisk -q $D
# the self-test script goes into a COPY of the rootfs image; the deliverable is untouched
cp $W/out/rootfsA_mainline.ext4 $T/rootfs_test.ext4
debugfs -w $T/rootfs_test.ext4 -R "write $SRC/qemu_selftest.sh /qemu_selftest.sh" >/dev/null 2>&1
dd if=$T/rootfs_test.ext4 of=$D bs=1M seek=1 conv=notrunc status=none
mke2fs -q -t ext4 -L UDISK -d $T/udisk $T/udisk.img 64M
dd if=$T/udisk.img of=$D bs=512 seek=616448 conv=notrunc status=none
timeout 900 qemu-system-arm -M virt,highmem=off -cpu cortex-a7 -smp 2 -m 512 \
  -kernel $W/out/zImage \
  -append "console=ttyAMA0 root=PARTLABEL=rootfsA rootwait rw systemd.run=\"/bin/sh /qemu_selftest.sh\" systemd.run_success_action=poweroff systemd.run_failure_action=poweroff systemd.show_status=1" \
  -drive if=none,file=$D,format=raw,id=hd0 -device virtio-blk-device,drive=hd0 \
  -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
  -nographic -no-reboot > $LOG 2>&1 || echo "qemu exit status $?"
sed -i 's/\r$//' $LOG
grep -a -E "Linux version|Welcome to|SELFTEST|FAKE-KLIPPY|Reached target|Power down|Kernel panic|emergency" $LOG | cut -c1-220
grep -a -q "SELFTEST RESULT: PASS" $LOG && echo "QEMU SMOKE TEST PASSED" || { echo "QEMU SMOKE TEST FAILED"; exit 1; }
