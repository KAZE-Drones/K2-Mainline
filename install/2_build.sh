#!/bin/bash
# Step 2 of 4, on your PC (Linux or WSL, with Docker). Builds everything into dist/. Does not touch the
# printer. First run: about an hour. W=<folder> changes the work folder (default ~/k2os).
. "$(dirname "$0")/common.sh"

KLIPPER_COMMIT=29d4ec2d6d840ee839333306003a400da186d41d
KLIPPERSCREEN_COMMIT=26d262522b9bd9fe7d67f67d3c6f90aa156d1b07
export W=${W:-$HOME/k2os}

for t in docker git python3; do command -v $t >/dev/null || die "$t is not installed"; done
docker info >/dev/null 2>&1 || die "Docker is not running"
case "$ROOT" in /mnt/[a-z]/*) die "clone this repo inside Linux (for example ~/K2-Mainline), not on a Windows drive";; esac
E=$ROOT/backups/os_extract
for f in vendor_d2a000.dtb wifi/fw_bcm43456c5_ag.bin wifi/nvram_ap6256.txt; do
  [ -s "$E/$f" ] || die "$f is missing. Run step 1 first."
done
mkdir -p "$W" "$DIST"

say "1/5 Linux kernel and Debian system"
bash "$ROOT/backups/os_build/build.sh" kernel
bash "$ROOT/backups/os_build/build.sh" rootfs

say "2/5 Printer screen system"
if [ ! -s "$W/out/ks-root.tar" ]; then
  docker run --rm --privileged -v "$W:/w" -v "$ROOT/backups/os_build:/src:ro" -e OWNER="$(id -u):$(id -g)" \
    k2os-builder bash /src/build_ks_root.sh
fi
ln -f "$W/out/ks-root.tar" "$DIST/ks-root.tar" 2>/dev/null || cp "$W/out/ks-root.tar" "$DIST/ks-root.tar"
KS=$W/KlipperScreen-k2
[ -d "$KS/.git" ] || git clone -q https://github.com/KlipperScreen/KlipperScreen "$KS"
git -C "$KS" checkout -q "$KLIPPERSCREEN_COMMIT"
tar --exclude=.git --transform 's#^KlipperScreen-k2#KlipperScreen#' -czf "$DIST/KlipperScreen.tgz" -C "$W" KlipperScreen-k2

say "3/5 Printer board firmware (main board and toolhead)"
K=$W/klipper-k2
[ -d "$K/.git" ] || git clone -q https://github.com/Klipper3d/klipper "$K"
# A stopped earlier run can leave files owned by root (the compile runs as root in a container)
docker run --rm -v "$W:/w" ubuntu:24.04 sh -c "mkdir -p /w/mcu-out; chown -R $(id -u):$(id -g) /w/klipper-k2 /w/mcu-out"
git -C "$K" reset -q --hard "$KLIPPER_COMMIT"
git -C "$K" clean -fdxq
git -C "$K" apply "$ROOT/fw/klipper-29d4ec2-k2.patch"
rm -rf "$W/mcu-out"; mkdir -p "$W/mcu-out"
# Same compiler as the firmware running on the original printer (Arm GCC 13.2 from Ubuntu 24.04).
docker run --rm -v "$K:/k" -v "$ROOT/mcu:/mcu:ro" -v "$W/mcu-out:/o" ubuntu:24.04 bash -euc '
  trap "chown -R '"$(id -u):$(id -g)"' /o /k" EXIT
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends make cpp gcc-arm-none-eabi libnewlib-arm-none-eabi python3 git >/dev/null
  git config --global --add safe.directory /k
  cd /k
  for n in main_bl nozzle; do
    cp /mcu/mainline_$n.config /tmp/$n.config
    make -s KCONFIG_CONFIG=/tmp/$n.config OUT=/o/$n/ olddefconfig
    make -s -j"$(nproc)" KCONFIG_CONFIG=/tmp/$n.config OUT=/o/$n/
  done'
rm -f "$DIST"/mcu0_*.bin "$DIST"/noz0_*.bin
python3 "$ROOT/k2fw/k2_fw_pack.py" pack "$W/mcu-out/main_bl/klipper.bin" mcu0_140_G32 "$DIST" --crc old
python3 "$ROOT/k2fw/k2_fw_pack.py" pack "$W/mcu-out/nozzle/klipper.bin" noz0_130_G30 "$DIST" --crc new

say "4/5 Klipper with the K2 changes"
G=$W/klippy-out/klippy-glibc
rm -rf "$W/klippy-out"; mkdir -p "$W/klippy-out"
git -C "$K" archive "$KLIPPER_COMMIT" klippy | tar x -C "$W/klippy-out"
mv "$W/klippy-out/klippy" "$G"
cp "$ROOT"/klippy/extras/k2_motor.py "$ROOT"/klippy/extras/k2_belt.py "$ROOT"/klippy/extras/k2_keepout.py "$G/extras/"
cp "$ROOT/printer_patches/klippy/mcu.py" "$G/mcu.py"
cp "$ROOT"/printer_patches/klippy/extras/*.py "$G/extras/"
python3 "$ROOT/printer_patches/k2_mcu_blwait.py" "$G/mcu.py"
python3 "$ROOT/printer_patches/k2_mcu_autorestart.py" "$G/mcu.py"
echo 29d4ec2-k2port > "$G/.version"
SRC=$(python3 - "$G/chelper/__init__.py" <<'PY'
import ast, sys
for n in ast.parse(open(sys.argv[1]).read()).body:
    if isinstance(n, ast.Assign) and getattr(n.targets[0], 'id', '') == 'SOURCE_FILES':
        print(' '.join(ast.literal_eval(n.value)))
PY
)
[ -n "$SRC" ] || die "could not read the Klipper helper source list"
docker run --rm --user "$(id -u):$(id -g)" -v "$G/chelper:/c" -w /c k2os-builder sh -euc "
  arm-linux-gnueabihf-gcc -Wall -g -O2 -shared -fPIC -flto -fwhole-program -fno-use-linker-plugin -o c_helper.so $SRC
  arm-linux-gnueabihf-strip --strip-debug c_helper.so"
tar -czf "$DIST/klippy-glibc.tgz" -C "$W/klippy-out" klippy-glibc

say "5/5 Adding your SSH key and Wi-Fi to the system image"
cp "$ROOT/backups/os_build/bootA_mainline.img" "$DIST/bootA.img"
cp "$ROOT/backups/os_build/rootfsA_mainline.ext4" "$DIST/rootfsA.ext4"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp "$KEY.pub" "$T/key.pub"
args=(--key /t/key.pub)
if [ -n "$WIFI_NAME" ]; then
  WIFI_NAME="$WIFI_NAME" WIFI_PASSWORD="$WIFI_PASSWORD" WIFI_COUNTRY="$WIFI_COUNTRY" python3 - > "$T/wpa.conf" <<'PY'
import hashlib, os
ssid = os.environ['WIFI_NAME'].encode()
pw = os.environ['WIFI_PASSWORD'].encode()
if not 8 <= len(pw) <= 63:
    raise SystemExit('The Wi-Fi password must be 8 to 63 characters')
psk = hashlib.pbkdf2_hmac('sha1', pw, ssid, 4096, 32).hex()
print('ctrl_interface=DIR=/run/wpa_supplicant\nupdate_config=1\ncountry=%s\n' % os.environ['WIFI_COUNTRY'])
print('network={\n    ssid=%s\n    scan_ssid=1\n    psk=%s\n}' % (ssid.hex(), psk))
PY
  args+=(--wpa /t/wpa.conf)
fi
chmod -R a+rX "$T"
docker run --rm --user "$(id -u):$(id -g)" -v "$DIST:/o" -v "$T:/t:ro" -v "$ROOT/backups/os_build:/src:ro" \
  k2os-builder bash /src/customize_image.sh /o/rootfsA.ext4 "${args[@]}"
mv "$DIST/rootfsA.ext4.custom" "$DIST/rootfsA.ext4"
(cd "$DIST" && sha256sum bootA.img rootfsA.ext4 mcu0_*.bin noz0_*.bin > SHA256SUMS)

say "Step 2 done. Everything is in dist/"
ls -lh "$DIST"
echo "Next:  bash install/3_flash.sh"
