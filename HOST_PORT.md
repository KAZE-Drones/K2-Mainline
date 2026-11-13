# K2 Plus host port: drop Creality OS, run mainline Linux on the stock T113-i

Source: device tree extracted from `backups/emmc_system_no_udisk.img` (FDT @ 0xd2a000), recon.txt, recon2.txt.

## Hardware map (from the stock DT)

| Block | Stock | Mainline path |
|---|---|---|
| SoC | Allwinner T113-i (sun8iw20, 2x A7), 512 MB | `sun8i-t113s` / `sun20i-d1s` dtsi family |
| eMMC | 30 GB, A/B layout: `bootA`/`bootB` (p4/p5), `rootfsA`/`rootfsB` (p6/p7), `env` (p2), UDISK (p14) | keep partition table, use slot B first |
| Wi-Fi | SDIO `02D0:A9BF` = Broadcom/Cypress 43455 (same as Pi 4) | `brcmfmac` + firmware + **this board's NVRAM** (pull from stock rootfs) |
| Touch | Goodix GT9xx on TWI3 @ 0x14, INT PE15, RST/WAKE PE14 (alt: tlsc6x @ 0x2E) | mainline `goodix` |
| Display | ST7701 480x800 RGB parallel, init over bit-banged 9-bit SPI (`st7701_9bit_spi_tjc_480_800`) | sun4i-drm TCON-LCD + `panel-sitronix-st7701` (SPI variant) |
| Panel GPIOs | `lcd_gpio_0` PE13, `lcd_gpio_1` PB11, `lcd_gpio_2` PB10, `lcd_gpio_3` PB12 (init high), `lcd_gpio_4` PB9 | spi-gpio + panel reset; roles VERIFY (reset / CS / SCK / SDA) |
| Backlight | PWM5, 10 kHz, active high, enable PF0 | `pwm-backlight` |
| Camera | UVC "CREALITY CAM" on USB | crowsnest / ustreamer |
| MCU links | uart2 → ttyS2 (mainboard), uart3 → ttyS3 (nozzle), all 230400 | mainline `sun8i` UART |
| **Motor RS485** | **uart5 → `/dev/ttyS5`, PB4/PB5, 230400 8N1, `uart5_type=2`, no DE/RTS GPIO (transceiver switches direction itself)**. Carries the X/Y/Z/Z1 driver boards (0x81..0x84) and, on stock, the CFS polling | **the new DT must enable uart5 (PB4/PB5 pinmux) so `/dev/ttyS5` exists**; no `rs485-*` properties needed. `k2_motor.py` opens it directly |
| Other UARTs on | uart0 (console), uart4 | uart4 unused by the port (stock `mcu_update` lists ttyS4 as bed MCU, skipped on K2) |

Panel timings: dclk 25 MHz, ht 510, hbp 20, hspw 10, vt 844, vbp 24, vspw 4, 56 x 93 mm.
Refresh: $f = \frac{25\,\text{MHz}}{510 \cdot 844} \approx 58.1\,\text{Hz}$.

## Plan

### 1. Low-risk boot: mainline kernel, stock bootloader, slot B
- Leave boot0 / vendor U-Boot / DRAM init alone at first.
- Build mainline kernel (6.12+ LTS) for armv7 + a `sun8i-t113i-creality-k2.dts` (UARTs, eMMC, USB host, Wi-Fi SDIO, I2C3 touch).
- Write kernel + DTB to `bootB`, Debian (armhf) rootfs to `rootfsB`, flip the vendor U-Boot env to slot B.
- Stock slot A stays bootable. Creality's firmware recovery tool (USB/FEL) + `backups/emmc_system_no_udisk.img` cover a brick.

### 2. Get a shell, then bring up in order
1. Serial console (uart0) + Ethernet-over-USB or Wi-Fi.
2. `/dev/ttyS2`, `/dev/ttyS3` talking to the stock MCU firmware (stock klippy can still run here as a sanity check).
3. USB camera.
4. Touch (goodix).
5. Display: hardest piece. Need the ST7701 init sequence. Two ways:
   - pull it from the stock kernel image (`lcd_driver_name` table is compiled in),
   - or logic-analyze PB9..PB12 / PE13 during stock boot.

### 3. Software
- Mainline Klipper + `k2_motor.py`, Moonraker, Mainsail, crowsnest, KlipperScreen.
- KlipperScreen on 512 MB is workable (Xorg modesetting or Wayland/cage); trim services.
- MCU firmware over SWD (no Creality bootloader needed).

### 4. Later
- Replace vendor U-Boot with mainline U-Boot (T113 DRAM init is upstream), then the device is fully Creality-free.

## To pull from the stock image before wiping anything
- Wi-Fi firmware + NVRAM: search rootfsA for `nvram*.txt`, `fw_bcm*`, `*43455*`, `/etc/wifi`, `/lib/firmware`.
- Stock kernel image (bootA) for the ST7701 init table and full DT.
- `/etc/init.d/mcu_update` (already in recon2) and `/usr/bin/mcu_util` for reference.

## Motor boards: new finding
Stock `motor_control.cfg` pushes **FOC PID/LESO parameters** to the X/Y/Z/Z1/E driver boards (`*_controller_pos_loop_pid_param_kp`, speed/current loop kp/ki, LESO b0k/wp/ws/wd). The boards may not store these. When sniffing, capture a **full klippy start** (not just MOTOR_STALL_MODE): restart klipper with `[k2_sniff]` loaded and keep everything from config through "Printer is ready". `k2_motor.py` will replay those frames as a `seq_init` on `klippy:ready`.

Update 2026-11-11: captured, see `backups/MOTOR_PROTOCOL.md`. The X/Y/Z/Z1 boards are on **host RS485 (uart5, `/dev/ttyS5`)**, not on the main MCU; only the extruder board goes through `nozzle_mcu`. Parameter writes are lost on power cycle and stock re-checks them at every start.

## Status 2026-11-11

- Mainline klippy runs on the **stock OS** from `/mnt/UDISK/klipper-mainline` and has printed (86% of a Benchy, ASA 260/100). What the stock host needed is listed in README.md ("Printer-side changes"). The limits found are the host's, and a Debian port inherits them: 2 cores, 488 MB RAM, slow Python. Load cell at 640 samples/s, trsync timeout 150 ms, klippy unpinned at nice -15.
- Camera: `ai_capture` + `ffmpeg` snapshots must write to tmpfs (a 6 MB BMP on the eMMC stalls klippy). The WebRTC server on :8000 (libpeer, `cname:pear`) answers the SDP exchange but an aiortc client never completes DTLS; not solved.
- A first image exists in `backups/os_build/` (Linux 6.12.117 + `sun8i-t113i-creality-k2.dts`, Debian 13 armhf rootfs, build scripts, `OS_BUILD.md`). **Not flashed.** Checked only in QEMU. Open before any flash:
  - No automatic fallback to the other slot was found in the U-Boot env or binary; a failed boot needs the serial console or FEL.
  - The active stock slot is **B**; the image targets slot A.
  - As built nobody can log in (root locked, no SSH key, no Wi-Fi config): run `customize_image.sh` first.
  - Display left as TODO; Wi-Fi uses the vendor firmware blob under brcmfmac, untested.
  - The build agent reports that the stock boot images do contain the vendor DTB, which contradicts `backups/OS_EXTRACT.md` section 4; not re-checked.
