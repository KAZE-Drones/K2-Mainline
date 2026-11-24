#!/bin/bash
# Top-level rebuild, run in WSL Ubuntu:   bash build.sh [kernel|rootfs|qemu|all]
# Needs Docker. Works in ~/k2os (WSL filesystem); results are copied back next
# to this script. Nothing here touches the printer.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)          # .../backups/os_build
BACKUPS=$(dirname "$HERE")
W=${W:-$HOME/k2os}
KVER=${KVER:-6.12.117}
KSHA=${KSHA:-74e99aa5e60e242e0a165fed8cb2ea0d054bf7a401f01861d403d75733456613}
mkdir -p "$W"
docker image inspect k2os-builder >/dev/null 2>&1 || \
  docker build -t k2os-builder - < "$HERE/Dockerfile.builder"
# Only os_build/ and os_extract/ are visible to the container (not parts/, no private data).
RUN="docker run --rm -v $W:/w -v $HERE:/src:ro -v $BACKUPS/os_extract:/os_extract:ro -e KVER=$KVER -e KSHA=$KSHA"
step=${1:-all}
case $step in kernel|rootfs|qemu|all) ;; *) echo "usage: $0 [kernel|rootfs|qemu|all]"; exit 1 ;; esac

if [ $step = kernel ] || [ $step = all ]; then
  $RUN --user "$(id -u):$(id -g)" -e HOME=/tmp k2os-builder bash /src/build_kernel.sh
fi
if [ $step = rootfs ] || [ $step = all ]; then
  # --privileged: registers qemu-arm in binfmt_misc (WSL-VM wide, gone after
  # `wsl --shutdown`) and chroots into the armhf tree.
  $RUN --privileged -e OWNER="$(id -u):$(id -g)" k2os-builder bash /src/build_rootfs.sh
fi
if [ $step = qemu ] || [ $step = all ]; then
  $RUN --user "$(id -u):$(id -g)" k2os-builder bash /src/qemu_test.sh
fi

cp "$W/out/sun8i-t113i-creality-k2.dtb" "$W/out/kernel.config" "$W/out/zImage-dtb-fel" "$HERE/" 2>/dev/null || true
for f in bootA_mainline.img rootfsA_mainline.ext4 qemu_boot.log rootfs_packages.txt; do
  [ -f "$W/out/$f" ] && cp "$W/out/$f" "$HERE/"
done
# after "kernel" alone the rootfs image does not exist yet
(cd "$HERE" && sha256sum $(ls bootA_mainline.img rootfsA_mainline.ext4 2>/dev/null) | tee SHA256SUMS)
