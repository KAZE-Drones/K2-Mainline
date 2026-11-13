#!/bin/bash
# Runs INSIDE the k2os-builder container (see build.sh). Builds mainline
# 6.12.y zImage + modules, appends the K2 DTB, packs bootA_mainline.img.
set -euo pipefail
W=/w                       # ~/k2os on the WSL side
SRC=/src                   # backups/os_build (read-only)
KVER=${KVER:?set KVER, e.g. 6.12.117}
KSHA=${KSHA:-}
J=${J:-$(nproc)}
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- KBUILD_BUILD_USER=k2 KBUILD_BUILD_HOST=k2os
export KBUILD_BUILD_TIMESTAMP="${KBUILD_BUILD_TIMESTAMP:-2026-11-11 00:00:00 UTC}"
cd $W
if [ ! -d linux-$KVER ]; then
  [ -f linux-$KVER.tar.xz ] || wget -q https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KVER.tar.xz
  [ -z "$KSHA" ] || echo "$KSHA  linux-$KVER.tar.xz" | sha256sum -c -
  tar xf linux-$KVER.tar.xz
fi
K=$W/linux-$KVER
# K2 kernel patches (applied once; a patch that is already in reverses cleanly and is skipped)
for p in $SRC/kernel-patches/*.patch; do
  [ -f "$p" ] || continue
  if patch -d $K -p1 -R --dry-run -s -f < "$p" >/dev/null 2>&1; then echo "patch already applied: $(basename $p)"
  else patch -d $K -p1 -s -f < "$p" && echo "patch applied: $(basename $p)"; fi
done
O=$W/kbuild
mkdir -p $O $W/out
DTSDIR=$K/arch/arm/boot/dts/allwinner
cp $SRC/sun8i-t113i-creality-k2.dts $DTSDIR/
cp $SRC/sun8i-t113i-creality-k2-fel.dts $DTSDIR/
grep -q creality-k2 $DTSDIR/Makefile || \
  sed -i 's/^\tsun8i-t113s-mangopi-mq-r-t113.dtb \\/\tsun8i-t113s-mangopi-mq-r-t113.dtb \\\n\tsun8i-t113i-creality-k2.dtb \\/' $DTSDIR/Makefile
grep -q creality-k2-fel $DTSDIR/Makefile || \
  sed -i 's/sun8i-t113i-creality-k2\.dtb /sun8i-t113i-creality-k2.dtb sun8i-t113i-creality-k2-fel.dtb /' $DTSDIR/Makefile
make -C $K O=$O sunxi_defconfig >/dev/null
(cd $O && $K/scripts/kconfig/merge_config.sh -m -O $O .config $SRC/kernel.config.fragment >/dev/null)
make -C $K O=$O olddefconfig >/dev/null
# report fragment options that did not stick
while read -r l; do
  case "$l" in CONFIG_*=*) grep -qxF "$l" $O/.config || echo "CONFIG NOT APPLIED: $l";; esac
done < $SRC/kernel.config.fragment
# The make output is filtered for the console, but a failed build must stop here: otherwise the
# previous zImage gets packed with the new DTBs (2026-11-12: old kernel + OTG tree = VBUS into the PC).
rc=0
make -C $K O=$O -j$J zImage modules allwinner/sun8i-t113i-creality-k2.dtb allwinner/sun8i-t113i-creality-k2-fel.dtb \
  > $O/k2-build.log 2>&1 || rc=$?
grep -E "warning|error|Error|DTC|Kernel: " $O/k2-build.log || true
[ $rc -eq 0 ] || { echo "KERNEL BUILD FAILED (make exit $rc), nothing packed; see $O/k2-build.log"; exit 1; }
test -f $O/arch/arm/boot/zImage
rm -rf $W/out/modules
make -C $K O=$O modules_install INSTALL_MOD_PATH=$W/out/modules INSTALL_MOD_STRIP=1 >/dev/null
DTB=$O/arch/arm/boot/dts/allwinner/sun8i-t113i-creality-k2.dtb
cp $DTB $W/out/sun8i-t113i-creality-k2.dtb
cp $O/arch/arm/boot/zImage $W/out/zImage
cp $O/.config $W/out/kernel.config
make -s -C $K O=$O kernelrelease > $W/out/kernelrelease
cat $O/arch/arm/boot/zImage $DTB > $W/out/zImage-dtb
# FEL test boot: same kernel, FEL variant DTB (no PSCI, timer frequency given)
cat $O/arch/arm/boot/zImage $O/arch/arm/boot/dts/allwinner/sun8i-t113i-creality-k2-fel.dtb > $W/out/zImage-dtb-fel
# Android boot image, header fields copied from the stock bootA (parse_bootimg.py).
# The dtb SECTION carries the unmodified vendor DTB exactly as stock does, so the
# vendor U-Boot sees what it expects; the kernel ignores it and uses the appended one.
mkbootimg --header_version 2 --pagesize 2048 --board sun8i_arm \
  --base 0x40000000 --kernel_offset 0x00008000 --ramdisk_offset 0x01000000 \
  --second_offset 0x00f00000 --tags_offset 0x00000100 --dtb_offset 0x01187a00 \
  --kernel $W/out/zImage-dtb --dtb /os_extract/vendor_d2a000.dtb \
  -o $W/out/bootA_mainline.img
# mkbootimg writes 0 for ramdisk_addr/second_addr when those payloads are absent;
# stock has base+offset there. Patch both so the header matches stock field for
# field (the id hash does not cover the address fields). Then zero-pad to the
# full 16 MiB partition size like the stock image.
python3 - $W/out/bootA_mainline.img <<'EOF'
import struct, sys
p = sys.argv[1]
with open(p, "r+b") as f:
    f.seek(20); f.write(struct.pack("<I", 0x41000000))   # ramdisk_addr
    f.seek(28); f.write(struct.pack("<I", 0x40f00000))   # second_addr
    f.seek(0, 2)
    assert f.tell() <= 16 * 1024 * 1024, "boot image larger than the 16 MiB partition"
    f.truncate(16 * 1024 * 1024)
EOF
SZ=$(stat -c %s $W/out/bootA_mainline.img)
[ $SZ -eq 16777216 ] || { echo "boot image size wrong: $SZ"; exit 1; }
# the decompressed kernel must end below the address U-Boot puts the dtb section at
ISZ=$(stat -c %s $O/arch/arm/boot/Image)
[ $((0x40008000 + ISZ)) -lt $((0x41187a00)) ] || { echo "Image too large: $ISZ"; exit 1; }
# ...and the self-relocated decompressor (sits right above the decompressed image)
# must stay below the OP-TEE region at 0x41900000; keep 1 MiB of slack.
ZSZ=$(stat -c %s $W/out/zImage-dtb)
[ $((0x40008000 + ISZ + ZSZ + 0x100000)) -lt $((0x41900000)) ] || { echo "kernel would reach OP-TEE memory"; exit 1; }
echo "Image (decompressed) $ISZ bytes, ends at $(printf 0x%x $((0x40008000 + ISZ)))"
echo "kernel $(cat $W/out/kernelrelease): zImage $(stat -c %s $W/out/zImage), dtb $(stat -c %s $DTB), bootimg $SZ bytes"
