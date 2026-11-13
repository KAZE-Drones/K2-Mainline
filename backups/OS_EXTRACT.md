# What the OS port needs, pulled from `emmc_system_no_udisk.img` (2026-11-11)

Read-only work on copies. Nothing here was read from or written to the printer.
Files are in `backups/parts/` (raw partitions) and `backups/os_extract/`.

## 1. Partitions extracted (`backups/parts/`)

`boot-resource`, `env`, `env-redund`, `bootA`, `bootB`, `rootfsA`, `rootfsB`, `private`, `rootfs_data`, cut by the GPT in the image.
`private` and `rootfs_data` hold this printer's own data; keep them private.

## 2. The active slot is B, not A

- U-Boot env: `boot_partition=bootB`, `root_partition=rootfsB`, `version=1.1.7.0`, `old_version=1.1.6.4`.
- rootfsB is `tina.112052.20260919` (matches the running system in recon.txt); rootfsA is the older `20260731` build.
- **HOST_PORT.md plans to put mainline on slot B and keep A as the fallback. That would overwrite the running system and fall back to the older 1.1.6.4 image.** Use slot A for the experiment, or accept that the fallback is the older firmware.

## 3. Vendor U-Boot env (`os_extract/env.txt`, `env-redund.txt`)

- Format: 4-byte CRC32 + 1 flag byte + `key=value\0` list, env size 0x20000 (`/etc/fw_env.config` agrees). CRC verified on both copies.
- `env` has flag 39, `env-redund` has flag 38, so `env` is the newer copy. The only difference is `swu_next=reboot` in the older one.

| Variable | Value |
|---|---|
| `bootcmd` | `run setargs_nand boot_normal` |
| `boot_normal` | `sunxi_flash read 43000000 ${boot_partition};bootm 43000000` |
| `boot_partition` / `root_partition` | `bootB` / `rootfsB` (slot selection) |
| `setargs_nand` | builds bootargs with `root=${nand_root}`, `partitions=${partitions}`; see env.txt for the full line |
| `nand_root` / `mmc_root` | `/dev/ubiblock0_5` / `/dev/mmcblk0p5` (static defaults; the live root is rootfsB = mmcblk0p7, so U-Boot must rewrite it from `root_partition` at boot. Not verified.) |
| `console` | `ttyS0,115200` |
| `bootdelay` | `0` |
| `board` | `CR0CN240110C10` |
| `swu_software`, `swu_param`, `swu_next` | OTA (swupdate) state |

Slot switching is two variables: `boot_partition` and `root_partition`.

## 4. Kernel (`os_extract/bootA_kernel.bin`, `bootB_kernel.bin`, `boot?_Image`)

- `bootA`/`bootB` are Android boot images, header v2, name `sun8i_arm`, page 2048, kernel load 0x40008000, no ramdisk, no second stage, empty cmdline.
- Kernel is an ARM zImage, 5,359,896 bytes in both slots, gzip payload at offset 16008, 12,916,924 bytes decompressed.
- `Linux version 5.4.61 (112052@...) (Linaro GCC 5.3-2016.05) #1 SMP PREEMPT`. A and B are different builds (hashes differ).
- No DTB inside the boot image. The device tree comes from the bootloader area.

## 5. Vendor device tree (`os_extract/vendor_d2a000.dtb`)

- Four FDT blobs sit before the first partition: 0xcd7708 (20,784 bytes), **0xd2a000 (59,915 bytes)**, 0x10dcf38 (21,724), 0x112e000 (59,915). The two large ones are byte-identical (primary and backup); the small ones look like U-Boot's own trees.
- No `.dtb` file exists in the root filesystem.
- UARTs: serial0 (0x2500000), 2, 3, 4, 5 are `okay`; serial1 is disabled. serial5 (`/dev/ttyS5`) has no RS485 property in the tree.
- **`/dev/ttyS5` is the RS485 bus to the X/Y/Z/Z1 motor boards** (see MOTOR_PROTOCOL.md). HOST_PORT.md lists uart4/uart5 as "ignore"; uart5 must be kept at 230400.

## 6. Display

Device tree (`lcd0@5461000`): `lcd_driver_name = st7701_9bit_spi_tjc_480_800`, 480 x 800, dclk 25 MHz, PWM channel 5 at 10 kHz, backlight enable PF0.

Pin roles, read from the driver code (`gpio_set(io, value)` calls in the SPI write routine and reset function):

| DT entry | Pin | Role |
|---|---|---|
| `lcd_gpio_0` | PE13 | panel reset (high, 50 ms, low, 50 ms, high, 180 ms) |
| `lcd_gpio_1` | PB11 | SPI clock, idles low, data latched on the rising edge |
| `lcd_gpio_2` | PB10 | SPI data out |
| `lcd_gpio_3` | PB12 | SPI chip select, active low (DT default high) |
| `lcd_gpio_4` | PB9 | not driven by the init code |

SPI word: 9 bits, MSB first, bit 8 = 0 for command and 1 for data, one CS pulse per word.

ST7701 init: the kernel has **three** panel drivers and no data table; the sequence is code. I disassembled each driver's init function and recorded the constant passed to every SPI write, in order. All writes resolved (242 / 219 / 250 words, none guessed). Full sequences with delays and raw words: **`os_extract/st7701_init.txt`**.

| Driver | Words | Notes |
|---|---|---|
| `st7701_9bit_spi_tjc_480_800` | 242 | the one the stored device tree names |
| `st7701_9bit_spi_tjc_lc6_480_800` | 219 | starts with two software resets (0x01) |
| `st7701_9bit_spi_dc_480_800` | 250 | contains a lone 0x0FF word between EB and ED, recorded as found |

Open point: U-Boot also contains these panel names plus `st7701_spi_read_data` and a fourth name `st7701_9bit_spi_tjc_lc_480_800`, which suggests it identifies the panel at boot and may rewrite `lcd_driver_name`. The stored tree says `tjc`; which variant this unit actually runs is not proven by the image. `cat /proc/device-tree/soc@3000000/lcd0@5461000/lcd_driver_name` on the printer would settle it (a read, but not on the approved list, so not run).

Open-flow order in the driver: reset/power function, panel init, then 200 ms, TCON enable, then 150 ms, backlight.

`/usr/bin/display-server`: 19.7 MB stripped ARM ELF, LVGL v8, draws to `/dev/fb0`, reads touch from `/dev/input/event0` (also references `/dev/input/by-id/usb_keyboard`). Links libfreetype, libpng16, libjpeg, libprotobuf-c, libjson-c; no DRM or Wayland.

## 7. Wi-Fi (`os_extract/wifi/`)

| File | Use |
|---|---|
| `fw_bcm43456c5_ag.bin` (629,344 bytes) | firmware for this board's chip |
| `nvram_ap6256.txt` (2,440 bytes) | **this board's NVRAM** ("AP6256_NVRAM_V1.3_10092019", xtal 37.4 MHz, `ccode=DE`) |
| `fw_bcm43438a1.bin`, `nvram_ap6212a.txt` | for the other module the image supports (AP6212A); not this unit |
| `etc_wifi/` | stock wpa_supplicant / hostapd templates (no credentials; those live in the overlay) |

- The module is an **AP6256 (BCM43456)**, SDIO id `02D0:A9BF`, not a plain 43455. Stock uses the vendor `bcmdhd.ko` (copied to `os_extract/modules/` with `gt9xxnew_ts.ko` and `tlsc6x.ko`, all built for 5.4.61).
- For mainline `brcmfmac` the usual names are `brcmfmac43456-sdio.bin` and `brcmfmac43456-sdio.txt`, with the NVRAM above as the `.txt`. That naming is from memory, not checked here; whether this vendor firmware blob works with `brcmfmac` is also untested (a linux-firmware 43456 blob plus this NVRAM is the usual route).
- No Bluetooth firmware (`.hcd`) is in the image.

## 8. Still open

- Which ST7701 variant the unit runs (one read on the printer).
- How U-Boot turns `root_partition` into the kernel `root=` argument.
- RS485 direction control on uart5: nothing in the device tree; not investigated in the kernel.
- The device tree was not decompiled to `.dts` (no `dtc` in WSL); properties above were read with a small FDT parser.
