// Image header required by the Creality K2 bootloader.
//
// The bootloader (0x08000000-0x08002fff) starts the application at
// 0x08003000 only if the 32 byte block at image offset 0x200 holds:
//   +0x00  12 character firmware version, e.g. "noz0_099_000"
//   +0x0c  CRC16 of the image (little endian), computed with these 6 bytes as zero
//   +0x0e  image length in bytes (little endian, 32 bit)
// The CRC and length are zero here and are filled in after the build by
// stock/k2_fw_pack.py (same job as Creality's tool/host_crc16.c).
//
// This file may be distributed under the terms of the GNU GPLv3 license.

#include "autoconf.h" // CONFIG_STM32_CREALITY_FW_VERSION

const char creality_header[32]
    __attribute__((section(".creality_header"), used)) =
    CONFIG_STM32_CREALITY_FW_VERSION;
