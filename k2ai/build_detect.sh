#!/bin/bash
# Cross-build k2ai-detect for the K2 T113 (armv7 hard-float, Debian 13 glibc). Run in WSL:
#   docker run --rm -v ~/k2ai:/w -v "$PWD/k2ai":/src:ro debian:trixie bash /src/build_detect.sh
# Needs ~/k2ai/ncnn-armhf from build_ncnn.sh (static ncnn, OpenMP).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
apt-get -qq install -y --no-install-recommends g++-arm-linux-gnueabihf ca-certificates curl >/dev/null
cd /w
[ -f stb_image.h ] || curl -fsSL -o stb_image.h https://raw.githubusercontent.com/nothings/stb/master/stb_image.h
arm-linux-gnueabihf-g++ -O2 -march=armv7-a -mfpu=neon-vfpv4 -mfloat-abi=hard -fopenmp -std=c++14 \
  -I/w -I/w/ncnn-armhf/include/ncnn /src/src/k2ai_detect.cpp /w/ncnn-armhf/lib/libncnn.a \
  -static-libstdc++ -static-libgcc -lpthread -o /w/k2ai-detect
arm-linux-gnueabihf-strip /w/k2ai-detect
ls -la /w/k2ai-detect
arm-linux-gnueabihf-readelf -d /w/k2ai-detect | grep NEEDED
