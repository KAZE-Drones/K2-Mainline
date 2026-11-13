# Builder image for the K2 Plus mainline kernel + rootfs (see OS_BUILD.md)
FROM debian:trixie
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential gcc-arm-linux-gnueabihf libc6-dev-armhf-cross flex bison bc libssl-dev libelf-dev \
    device-tree-compiler mmdebstrap qemu-user-static qemu-system-arm \
    e2fsprogs python3 wget curl ca-certificates xz-utils kmod cpio rsync file mkbootimg \
    debian-archive-keyring fakeroot git u-boot-tools binutils lz4 gzip fdisk util-linux arch-test \
 && rm -rf /var/lib/apt/lists/*
