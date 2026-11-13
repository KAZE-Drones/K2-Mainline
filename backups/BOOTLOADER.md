# Creality K2 MCU bootloader and `mcu_util` (analysed 2026-11-11)

Sources: `/etc/init.d/mcu_update` (in `recon2.txt`), `/usr/bin/mcu_util` and `/usr/bin/mcu_reset.sh` from the stock root filesystem (copies in `stock_fw/`), the mainboard bootloader from `mcu0_stock_full.bin` (first 0x3000 bytes, disassembled), Creality's open `K2_Series_Klipper` tree (`tool/host_crc16.c`, `src/command.c`, linker script), and `/tmp/mcu_update.log` on the printer.
The nozzle MCU's own bootloader has never been read; where this says "bootloader" in detail it is the mainboard one, and the nozzle one is assumed to be the same code with a different CRC.

## How the bootloader is entered
- Not by a klippy command, DTR or a magic string to the app. **The bootloader always runs first after a reset.**
- It initialises two UARTs at **115200 baud** and waits up to **15 000 ms** for the byte `0x75` (`u`) on either.
  - Byte received: it enters its command loop and stays there until told to start the app.
  - Timeout: it checks the app CRC; if valid it jumps to the app at 0x08003000, if not it waits for a handshake forever.
- The host opens that window by power-cycling the MCU rail: `/usr/bin/mcu_reset.sh` with no argument drives SoC pin PE12 (`gpio140`, 0 = on) high for 2 s. At boot, `mcu_update` (init order 13) reaches the bootloaders before any app has started.
- Consequence for mainline at 0x3000: after any MCU reset (including klippy's `reset` command) the app starts 15 s later unless the host sends the start command.

## `mcu_util`
- 13.9 KB ARM binary, no flash read-back command. Serial port 115200 8N1.
- Options: `-i port`, `-c` handshake, `-g` get version, `-u -f file` update (starts the app afterwards unless `-n`), `-s` start app, `-t` / `-e` enter/exit transparent mode (bridge to the extruder driver board), `-d` inter-byte delay, `-q`, `-v`.
- `-H` / `-F` (`--ignore-hw-ver`, `--ignore-fw-ver`) are accepted and ignored. **`mcu_util` does not look at the file name or compare versions.** All version logic is in the `mcu_update` shell script.
- Update states (from its strings): identify, get_version, get_sector_size, update_request, app_len, app_data with per-block checksum and retries, start_app.

## `mcu_update` (what stock does at every boot)
- Nozzle MCU is `/dev/ttyS3`, mainboard `/dev/ttyS2`; RS485 slaves on `/dev/ttyS5` via `mcu_util_485`.
- Per MCU: `mcu_util -i <tty> -c`, then `-g`, which returns `<hw>-<fw>`, e.g. `noz0_130_G30-noz0_021_000`.
- It looks for exactly one `<hw>*.bin` in `/usr/share/klipper/fw/F008/` and compares characters 18..24 of the two names (the `NNN_NNN` part). Different (or forced) → `mcu_util -i <tty> -u -f <file>`; same → `mcu_util -i <tty> -s`.
- So with stock OS booting, **any nozzle firmware whose version differs from 021_000 is replaced by stock at the next boot.** That is also the simplest stock restore.

## Image format the bootloader requires
| Image offset | Content |
|---|---|
| 0x000 | vector table (app linked at 0x08003000) |
| 0x200 | 12 character firmware version, e.g. `noz0_021_000` (this is what `-g` reports after the `-`) |
| 0x20C | CRC16, little endian |
| 0x20E | image length in bytes, little endian 32 bit |
| 0x212..0x21F | zero |

- CRC16, initial value 0, MSB first, over the whole image with the 6 bytes at 0x20C treated as zero.
- Polynomial: **0x8005 for the nozzle image** (`CONFIG_USE_NEW_CRC16`), **0x1021 (CCITT) for the mainboard images**.
- The hardware string (`noz0_130_G30`, `mcu0_140_G32`) lives in the bootloader, not in the image.
- Checked with `stock/k2_fw_pack.py verify` against Creality's own files:

| File | Size | Version | Stored CRC | Result |
|---|---|---|---|---|
| `noz0_130_G30-noz0_021_000.bin` | 30,872 | `noz0_021_000` | 0x9b3b | matches, polynomial 0x8005 |
| `mcu0_140_G32-mcu0_022_000.bin` | 30,948 | `mcu0_022_000` | 0x0eae | matches, polynomial 0x1021 |
| `mcu0_130_G32-mcu0_020_000.bin` | 28,812 | `mcu0_020_000` | 0x8079 | matches, polynomial 0x1021 |

- The mainboard bootloader's CRC routine was disassembled and does exactly this (CRC up to the slot, six zero bytes, CRC of the rest, length from the slot).

## Mainline nozzle image
- `mcu/mainline_nozzle.config`: `STM32_FLASH_START_3000` (new Kconfig entry), `STM32_CREALITY_BL_HEADER` (reserves the block at 0x200 and writes `noz0_099_000`), transparent UART.
- Built image: vector table at 0x08003000, header at 0x08003200.
- Packaged by `stock/k2_fw_pack.py pack ... --crc new` as `fw/build/noz0_130_G30-noz0_099_000.bin`: 42,992 bytes, CRC 0x2524, sha256 `24daba2e…5228`.
- Mainline's startup resets the clock tree before configuring it (`SystemInit()` then a full write of `RCC->CFGR`), so the 120 MHz PLL the bootloader may leave running is undone.

## Flash and restore commands (`stock/nozzle_flash.sh`)
```
mcu_reset.sh                       # power-cycle the MCU rail, bootloaders wait 15 s
mcu_util -i /dev/ttyS3 -c          # handshake
mcu_util -i /dev/ttyS3 -g          # must report noz0_130_G30-...
mcu_util -i /dev/ttyS3 -u -f <image>
```
- Mainline image: `/mnt/UDISK/klipper-mainline/fw/noz0_130_G30-noz0_099_000.bin`
- Stock restore: `/usr/share/klipper/fw/F008/noz0_130_G30-noz0_021_000.bin`
- Recovery if a flashed app misbehaves: the bootloader is untouched, so power-cycle the rail and flash again within 15 s. A wrong CRC leaves the bootloader waiting indefinitely, which is also recoverable the same way.

## Not established
- The nozzle bootloader's exact code (never dumped). Its CRC polynomial is inferred from Creality's nozzle image.
- Whether `mcu_reset.sh` also removes power from the motor driver boards.
- What `-t` transparent mode does on the wire.
