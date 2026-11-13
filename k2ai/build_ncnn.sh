#!/bin/bash
# Cross-build ncnn (static, CPU only) for the K2 T113 (armv7 hard-float, NEON). Runs in debian:trixie.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
apt-get -qq install -y --no-install-recommends g++-arm-linux-gnueabihf cmake ninja-build git ca-certificates make >/dev/null
cd /w
[ -d ncnn ] || git clone -q --depth 1 https://github.com/Tencent/ncnn
git -C ncnn log -1 --format="ncnn %h %cs"
mkdir -p build-armhf && cd build-armhf
cmake -G Ninja -DCMAKE_TOOLCHAIN_FILE=../ncnn/toolchains/arm-linux-gnueabihf.toolchain.cmake \
  -DCMAKE_BUILD_TYPE=Release -DNCNN_VULKAN=OFF -DNCNN_BUILD_TOOLS=OFF -DNCNN_BUILD_EXAMPLES=OFF \
  -DNCNN_BUILD_BENCHMARK=OFF -DNCNN_BUILD_TESTS=OFF -DNCNN_SHARED_LIB=OFF -DNCNN_OPENMP=ON \
  -DCMAKE_INSTALL_PREFIX=/w/ncnn-armhf ../ncnn >/dev/null
ninja >/dev/null && ninja install >/dev/null
ls -la /w/ncnn-armhf/lib/
