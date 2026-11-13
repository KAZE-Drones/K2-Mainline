#!/usr/bin/env python3
# Package / check a firmware image for the Creality K2 MCU bootloader.
# Does the same job as Creality's tool/host_crc16.c (K2_Series_Klipper):
#
#   image offset 0x200  12 character firmware version, e.g. "noz0_021_000"
#   image offset 0x20C  CRC16, little endian
#   image offset 0x20E  image length in bytes, little endian 32 bit
#
# The CRC is taken over the whole image with the 6 bytes at 0x20C..0x211 as
# zero, initial value 0, MSB first. Two polynomials are in use:
#   new  0x8005  (CONFIG_USE_NEW_CRC16: nozzle MCU images)
#   old  0x1021  (CCITT: mainboard MCU images)
#
#   k2_fw_pack.py verify <image.bin>
#   k2_fw_pack.py pack <klipper.bin> <hw_version> <out_dir> [--crc new|old]
#       e.g. pack out/klipper.bin noz0_130_G30 fw/build --crc new
#       writes <out_dir>/<hw_version>-<fw version from the image>.bin
import struct, sys, os

SLOT = 0x20C
VER = 0x200
POLY = {'new': 0x8005, 'old': 0x1021}


def crc16(data, poly):
    crc = 0
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ poly) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def zeroed(img):
    return img[:SLOT] + bytes(6) + img[SLOT + 6:]


def version_of(img):
    return img[VER:VER + 12].decode('ascii', 'replace')


def verify(path):
    img = open(path, 'rb').read()
    if len(img) < SLOT + 6:
        print('%s: too short' % path)
        return 1
    crc, length = struct.unpack('<HI', img[SLOT:SLOT + 6])
    sp, reset = struct.unpack('<II', img[:8])
    match = [n for n, p in POLY.items() if crc16(zeroed(img), p) == crc]
    print('%s' % os.path.basename(path))
    print('  size %d, stored length %d (%s)' % (len(img), length, 'ok' if length == len(img) else 'MISMATCH'))
    print('  version "%s"' % version_of(img))
    print('  vectors: SP 0x%08x  reset 0x%08x' % (sp, reset))
    print('  stored CRC 0x%04x: %s' % (crc, ('matches %s CRC16' % match[0]) if match else 'NO MATCH'))
    return 0 if match and length == len(img) else 1


def pack(src, hw, outdir, kind):
    img = bytearray(open(src, 'rb').read())
    ver = version_of(img)
    if not (len(ver) == 12 and ver[4] == '_' and ver[8] == '_' and ver.isascii() and ver.replace('_', '').isalnum()):
        print('no valid 12 character version at 0x200 (got %r): was the image built with the header?' % ver)
        return 1
    if any(img[VER + 12:VER + 32]):
        print('bytes after the version string at 0x20C..0x21F are not zero; refusing')
        return 1
    sp, reset = struct.unpack('<II', img[:8])
    if not (0x20000000 < sp <= 0x20010000 and 0x08003000 < reset < 0x08020000 and reset & 1):
        print('vector table does not look like an app at 0x08003000 (SP 0x%08x reset 0x%08x)' % (sp, reset))
        return 1
    while len(img) % 4:
        img.append(0xFF)
    crc = crc16(zeroed(bytes(img)), POLY[kind])
    img[SLOT:SLOT + 6] = struct.pack('<HI', crc, len(img))
    out = os.path.join(outdir, '%s-%s.bin' % (hw, ver))
    open(out, 'wb').write(img)
    print('wrote %s: %d bytes, %s CRC16 0x%04x' % (out, len(img), kind, crc))
    return verify(out)


def main():
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == 'verify':
        return verify(a[1])
    if len(a) >= 4 and a[0] == 'pack':
        kind = 'new'
        if '--crc' in a:
            kind = a[a.index('--crc') + 1]
        return pack(a[1], a[2], a[3], kind)
    print(__doc__ or 'usage: k2_fw_pack.py verify <bin> | pack <bin> <hw> <outdir> [--crc new|old]')
    return 2


if __name__ == '__main__':
    sys.exit(main())
