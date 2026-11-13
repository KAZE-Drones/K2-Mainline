# K2 Plus → mainline Klipper

Goal: stock Creality OS stays (kernel, camera daemon, Wi-Fi). Everything Klipper-side gets replaced: mainline klippy, mainline-based MCU firmware, open replacement for `motor_control`, KlipperScreen-class UI, no CFS.

## What the stock firmware actually is (from the source)

| Piece | Stock | Port plan |
|---|---|---|
| Main MCU | GD32F303RET6, `/dev/ttyS2` @ 230400, app @ 0x8003000 | Rebuild from open tree, FW_VER 099 |
| Nozzle MCU | GD32F303CBT6, `/dev/ttyS3` @ 230400 | Same |
| X/Y/Z/Z1 motion | Plain step/dir/enable from main MCU | Works unchanged |
| X/Y homing | Motor board stall outputs on PB11/PB12 | Same pins as endstops |
| Motor board config | `motor_control_wrapper.so`. X/Y/Z/Z1 boards (0x81..0x84) on the **host RS485 port `/dev/ttyS5` @ 230400**; extruder board (0x81) through `nozzle_mcu` `transparent_send`. The main MCU carries no motor-board UART traffic (captured 2026-11-11, `backups/MOTOR_PROTOCOL.md`) | `k2_motor.py`: host-serial `rs485` bus + `nozzle_mcu` transparent bus (`release=0`) |
| Stall mode | `MOTOR_STALL_MODE DATA=1` before homing, `DATA=2` after | Same command name, frames replayed |
| Z homing | prtouch_v3 strain gauge (closed `.o` + `.so`) | Phase 1: two optical switches PA15/PA8 at Z max as per-stepper endstops. Phase 2: CS1237 driver + `load_cell_probe` |
| Bed probe ADC | CS1237 (config reg 0x3C = 1280 SPS / PGA 128) | New bulk sensor driver |
| Accelerometer | LIS2DW on nozzle MCU, soft SPI | Mainline `[lis2dw]` |
| Camera | Creality WebRTC daemon on :8000, independent of klippy | Keep daemon, go2rtc in front |
| CFS | `box_wrapper.so` | Dropped |

## Phases

### 0. Safety net + recon
1. Grab Creality's firmware recovery tool and a known-good OTA image first ([wiki](https://wiki.creality.com/en/k2-flagship-series/k2-plus/firmware-flashing)).
2. Root (Settings > General > root), back up `/mnt/UDISK/printer_data` and `/usr/share/klipper`.
3. `sh stock/recon.sh > /mnt/UDISK/recon.txt 2>&1`. Need from it: SoC, python modules, how MCU fw gets flashed (look for the updater binary and `/usr/share/klipper/fw`), camera device, framebuffer + touch input.

### 1. Capture the motor board protocol (stock fw)
1. Copy `stock/k2_sniff.py` to `/usr/share/klipper/klippy/extras/`, put `[k2_sniff]` as the first section of `printer.cfg`, restart.
2. Run, one at a time with a `SNIFF_MARK TEXT=...` before each:
   `MOTOR_STALL_MODE DATA=1`, `MOTOR_STALL_MODE DATA=2`, `G28`, `MOTOR_CHECK_PROTECTION_AFTER_HOME DATA=11`, `MOTOR_CLEAR_ERR_WARN_CODE NUM=0 DATA=5`
3. `grep K2SNIFF /mnt/UDISK/printer_data/logs/klippy.log > sniff.txt`
4. Done 2026-11-11: results in `backups/MOTOR_PROTOCOL.md`. Stall/clear/check frames are UART-only; the dir/step pins are only driven around the address broadcast at klippy start.
5. Done: frames are in `config/printer.cfg` (`[k2_motor]`). Stock klippy also logs its own RS485 traffic (`retries = N, cmd = ...`), so klippy.log alone shows the X/Y/Z/Z1 frames.

### 2. MCU firmware

**Current path (2026-11-11): plain mainline Klipper, STM32F103 target, no Creality bootloader.**
The GD32F303 is a register clone of the STM32F103; both boards have an 8 MHz crystal (Creality `gd32f30x.c`: HXTAL/2 × 30 = 120 MHz), which mainline runs as 8 MHz → 72 MHz.

- Source: `fw/klipper` = mainline Klipper at commit **`29d4ec2d6d840ee839333306003a400da186d41d`** (2026-11-10), plus `mcu/mainline_transparent.patch` for the nozzle MCU only.
- Build (WSL/Linux, `arm-none-eabi-gcc`): `make KCONFIG_CONFIG=<config> OUT=<dir>/ olddefconfig && make KCONFIG_CONFIG=<config> OUT=<dir>/`.

| | Main MCU (GD32F303RET6) | Nozzle MCU (GD32F303CBT6) |
|---|---|---|
| Config | `mcu/mainline_main.config` | `mcu/mainline_nozzle.config` |
| Target | STM32F103, 8 MHz crystal, flash start 0x08000000 (no bootloader) | same |
| Host link | USART2 PA3/PA2 @ 230400 | USART2 PA3/PA2 @ 230400 |
| Initial pins | `!PB1,!PB2,!PB3,!PB4,!PA0,PB0,PA12,!PC8,!PC12` (from the stock dictionary) | `!PB1,!PB3,!PB8,!PB15` |
| Transparent UART | **none**: X/Y/Z/Z1 boards are on host RS485 | **yes**: `STM32_TRANSPARENT_USART3_PB11_PB10` @ 230400 (ST USART3 = GD USART2), for the extruder board |
| Image | `fw/build/mainline_main.bin`, 41,704 bytes, sha256 `86f6f40e…2b60a` | `fw/build/mainline_nozzle.bin`, 42,388 bytes, sha256 `eebc1fb7…c38d` |
| Status | built; see "Tested here" | built only, **not flashed** |

- Nozzle patch: `mcu/stm32_usart_transparent.c` is a port of Creality's `usart_transparent.c` to mainline `src/stm32` with the same three messages (`config_transparent oid=%c release=%c`, `transparent_send oid=%c write=%*s timeout_ms=%u`, `transparent_response oid=%c read=%*s`). It is polled from a timer like the original and has not run on hardware.
- GD32 notes for the STM32F103 build:
  - "Disable SWD at startup" (`STM32F103GD_DISABLE_SWD`) is **off**, so SWD stays usable. Mainline still disables JTAG, which frees PA15/PB3/PB4 as GPIO.
  - Mainline hides flash and RAM size for the F103 and assumes 64 KiB / 20 KiB. That only limits the image (both fit) and the move queue (500 moves on the main MCU); the real parts have 512K/64K and 128K/32K.
  - Flash latency is fixed at 2 wait states for 72 MHz. Whether the GD32 needs anything different there was not established; the on-hardware test is the check.
  - `temperature_mcu` uses STM32F103 calibration constants, which are wrong for the GD32. `config/test_main_only.cfg` sets two points by hand from GD32F30x datasheet typical values (V25 = 1.45 V, -4.1 mV/°C); it read 37 °C at idle where stock read about 35.5 °C. Approximate.
- Nozzle board crystal: 8 MHz, per the stock firmware (Creality builds both boards from the same `gd32f30x.c` clock code, HXTAL/2 × 30 = 120 MHz). On the mainboard this was also measured: mainline reports 71,999,438 Hz against 72 MHz nominal.
- Flash over SWD only, and only after a verified backup: `openocd -f interface/stlink.cfg -c "set CPUTAPID 0" -f target/stm32f1x.cfg -c "init; reset halt" -c "program fw/build/mainline_main.bin 0x08000000 verify reset exit"`.
- **Restoring stock: do NOT program the full 512 KB backup.** OpenOCD's stm32f1x driver timed out erasing the upper pages of this GD32 (`timed out waiting for flash`, `failed erasing sectors 0 to 255`) and left the chip blank. The stock image only uses 0x0000-0xA8E3, so program the first 0xB000 bytes of `backups/mcu0_stock_full.bin` instead (the rest is 0xFF), then dump all 512 KB and compare the sha256 with the backup. That worked.
- With no Creality bootloader, the stock OS's `mcu_update` handshake fails at boot and it leaves the MCU alone; stock klippy then cannot talk to the MCU until the stock image is flashed back.
- SWD header (populated 5-pad: VCC / SIO / CLK / GND / NRST, next to the 100 µF cap). Do NOT power the board from the probe's VCC pin. The `reset_config srst_only ... connect_assert_srst` variant times out on this board; plain `init; reset halt` works.
- Board rev on this unit: silkscreen `CR4FN200338C16`; it runs the HW 140 stock image (`mcu0_140_G32-mcu0_022_000`).

**Obsolete for the mainline path:** `mcu/F008_mcu0_140_G32_defconfig`, `mcu/F008_noz0_130_G30_defconfig` and `mcu/usart_transparent.c` target Creality's `src/gd32` tree with its bootloader, CRC and naming step (pellcorp base). They are kept for reference only. The Kconfig/Makefile snippet that used to be here belongs to that path too.

Tested here:
- Mainline klippy (29d4ec2) loads `config/test_main_only.cfg` with `k2_motor.py` in batch mode against `fw/build/mainline_main.dict` (Python 3.9, same as the printer).
- Earlier finding still holds: mainline klippy rejects Creality-base MCU firmware (`query_lis2dw` format mismatch), which is why the MCU firmware is built from mainline `src/`.
- **On the printer, 2026-11-11 16:43-16:55** (main MCU on `mainline_main.bin`, mainline klippy on the stock OS, logs in `backups/mainline_test/`):
  - MCU identifies as `stm32f103xe`, 143 commands, 1024 moves; clock 71,999,438 Hz; 0 invalid bytes on the link.
  - Bed 22.9 °C and chamber 23.9 °C, the same as stock read; no errors in the log.
  - `k2_motor`: no RS485 echo detected; discovery found 0x81-0x84 on the first round (warm boards); all 12 parameters per board read back equal to the config, so nothing was written; `06 03` answered `01`; stall mode 2 set on 0x83/0x84. `set_digital_out` on the stepper-owned dir/step pins works on the real MCU.
  - `STEPPER_BUZZ` on stepper_x/y/z/z1 ran twice without errors (motion not watched). `FORCE_MOVE` 20 mm at 100 mm/s on the X and Y motors ran without errors (motion not confirmed by eye).
  - **Z: positive distance moves the bed DOWN.** A 2 mm single-motor `FORCE_MOVE` on stepper_z, then stepper_z1, drove the bed into the bottom stop; the Z1 board latched a fault (reply STATUS byte 0x02, first status byte 0x01). The stock clear frame (`0C 05`) cleared it. Both Z motors together (`SET_KINEMATIC_POSITION` + `G1 Z-10`, then `Z-20`) then raised the bed 30 mm, level. Do not move one Z motor alone, and do not move Z blind when the bed may be near an end.
  - Not exercised on hardware: parameter writes (boards were warm), a cold-boot discovery with retries, homing, the nozzle MCU.
- Afterwards the stock firmware was flashed back (read-back sha256 equals the backup) and stock klippy reports ready with "All motors are normal".

Interim test host (mainline klippy on the stock OS, stock klipper untouched):
- `fw/build/klipper-mainline.tar.gz` unpacks to `/mnt/UDISK/klipper-mainline`: mainline `klippy/`, `k2_motor.py`, a prebuilt `chelper/c_helper.so` (cross-compiled for ARMv7 hard-float, needs glibc ≤ 2.28; the printer has 2.29 and no gcc), `config/test_main_only.cfg`.
- `stock/run_mainline.sh` stops stock klipper and runs mainline klippy (`bg` = background plus a status report); `stock/restore_stock.sh` reverses it; `stock/kctl.py` sends G-code and queries over klippy's API socket; `stock/selfcheck.sh` checks the install.

### 3. Host
1. Clone mainline Klipper to `/mnt/UDISK/klipper`, drop `klippy/extras/k2_motor.py` in.
2. venv from `scripts/klippy-requirements.txt` (or use system python3 if recon shows the modules are there).
3. Point `/etc/init.d/klipper` at the new klippy + `config/printer.cfg`. Keep the original script as `klipper.stock`.
4. Moonraker + Mainsail from the helper script (stock Moonraker is read-only under `/usr/share`).

### 4. Bring-up order
1. `QUERY_ENDSTOPS` with the gantry and bed moved by hand, fix polarity on PA15/PA8.
2. `STEPPER_BUZZ` each axis.
3. `MOTOR_STALL_MODE DATA=1` then `G28 X` alone with a hand on power.
4. Z: home up, paper-test nozzle at Z0, set `position_endstop`.
5. PID, `SHAPER_CALIBRATE`, pressure advance.

### 5. Load cell probe
Write `src/sensor_cs1237.c` + `klippy/extras/cs1237.py` using mainline's HX71x bulk sensor as the template (same 2-wire bit-bang, CS1237 just adds a config write after the 24 data clocks). Then enable `[load_cell_probe]`, `z_tilt`, `bed_mesh`.

### 6. Camera
Creality's camera service isn't part of klippy, so it survives the swap. Run go2rtc with `webrtc:http://127.0.0.1:8000/call/webrtc_local#format=creality` (go2rtc ≥ 1.9.14) and add it as a WebRTC (go2rtc) webcam in Mainsail. If recon shows a UVC `/dev/video*`, skip that and run crowsnest/ustreamer directly.

### 7. Screen
KlipperScreen is GTK3 and needs X or Wayland, which Tina/OpenWrt doesn't ship. Options:
- HelixScreen: framebuffer, already packaged for K2 by the helper script. Fastest path.
- KlipperScreen: needs a Debian chroot with X on the framebuffer. Doable, heavier.

### 8. AMS
Once on mainline: Happy Hare or AFC-Klipper-Add-On, whichever unit you pick.

## Hardware notes (from photos)
- PSU: Creality CHP-350-24, 24 V / 14.6 A (350 W). Bed is AC, so the 24 V rail only carries motors, hotend, fans: plenty of headroom for an AMS.
- Bed (and second channel, likely chamber PTC) switched by "D3 pro AC heat V2.1": opto-triac board driven from the mainboard 4-pin BED cable. Mains voltage is set by which 110X/220X terminals are wired, not by firmware. Mainline `heater_bed` on PC8 drives it the same way stock does.
- Motors: step-servo motors with a separate driver/encoder board next to each (X/Y at the top corners). Mainboard ICs silkscreened X / Y / Z1 / Z2 next to the ribbon headers are the line drivers for those runs, not stepper drivers.

## Open questions (resolved on hardware)
- ~~Do the stall-mode frames address boards over one shared line, or does the blob juggle DIR pins?~~ Shared RS485 line with addresses 0x81..0x84; dir/step pins are only held at fixed levels during address discovery at start.
- ~~How the stock OS flashes MCUs~~ `/etc/init.d/mcu_update` + `mcu_util` at every boot, version compared with the one `.bin` per HW in `/usr/share/klipper/fw/F008/` (recon2.txt).
- ~~PB13/PB14 roles for CS1237, PA15/PA8 polarity~~ CS1237 SCLK PB13 / DOUT PB14 on the nozzle MCU; PA15/PA8 read low when the bed is at the bottom (`^!`). Still open: PC9 function, whether PB1 is a second hotend fan.
- Whether stall mode persists in the boards across power cycles. (Parameter writes do not: stock re-checks and rewrites them at every start.)

## Printer-side changes outside `config/` and `klippy/extras/k2_motor.py` (2026-11-11)

Copies live in `printer_patches/`; on the printer they are under `/mnt/UDISK/klipper-mainline/` unless noted. Base: Klipper `29d4ec2d`.

| File | Change, one line |
|---|---|
| `klippy/mcu.py` | `TRSYNC_TIMEOUT` 0.025 -> 0.150 s (the T113 host cannot service two MCUs within 25 ms while probing: "Communication timeout during homing"); plus one `K2DBG` log line with the trsync stop reasons. |
| `klippy/extras/trigger_analog.py` | Four pre-generated Butterworth designs added to `GeneratedSOS` (100 Hz low-pass and 1 Hz high-pass, for 1280 and 640 samples/s) because the printer has no SciPy. |
| `klippy/extras/load_cell_probe.py` | A failed probing move now stops its sample collector (memory leak, see `backups/upstream_bug_load_cell_leak.md`). |
| `/etc/init.d/klipper_mainline` | klippy runs `nice -n -15` on both cores instead of `taskset 0x2` (old script: `printer_patches/init.d/klipper_mainline.before`). |
| `lcmeas.py` (tool) | Records load cell samples through klippy's API socket and prints noise, drift and worst deviation after a tare. |
| `klippy/extras/k2_zhome.py` | Removed. The hop-based coarse Z home is superseded by the opto home in `printer.cfg` (kept as `k2_zhome.py.superseded` for reference). |
| `klippy/extras/garbage_collection.py` | Unchanged again (a temporary patch that disabled full collections was reverted once the leak was found). |

Z home since 2026-11-11: bed down to the two optical switches (per-stepper endstops PA15/PA8, 30 mm/s), fast rise to 10 mm below the nozzle, one load-cell tap for Z0 (`homing_override`, `_APPLY_TAP_ZERO`). Measured cold: switch height 349.68 mm above Z0, repeat 0.016 mm over five homes, re-probe after zeroing within 0.004 mm, full `G28` 48 s, Z only 25-33 s.

PC-side scripts (phone link, watchdog, print guard, Obico scoring) are in `C:\Users\<user>\.k2` and are not part of this folder (they hold the ntfy topics).
