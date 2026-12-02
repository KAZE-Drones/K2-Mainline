# How the K2 Plus port works

The install guide is in the [README](../README.md). This page is the technical overview.

A Creality **K2 Plus** running **mainline Klipper** on a **mainline Debian** host OS. Creality's OS
and Klipper fork are replaced. The stock bootloaders stay (host boot0/U-Boot, MCU bootloaders), and
so does the stock OS in slot B as a fallback.

| Part | Hardware | What runs now |
|---|---|---|
| Host | Allwinner T113-i (2× Cortex-A7, 480 MB) | Debian 13 + Linux 6.12 (own DTS, two kernel patches), slot A of the eMMC, boot image v9 |
| Network | Wi-Fi (BCM4345) + Ethernet RJ45 (RTL8201F, RMII) | systemd-networkd + wpa_supplicant; Wi-Fi stays the main route, wired DHCP has a lower priority |
| Main MCU | GD32F303RE on `/dev/ttyS2` | Upstream Klipper + Creality bootloader header at 0x08003000, flashed through Creality's bootloader |
| Toolhead MCU | GD32F303 on `/dev/ttyS3` | Same, plus a transparent UART to the extruder motor board |
| Motor boards (X, Y, Z, Z1 on RS485; extruder behind the toolhead MCU) | closed-loop drivers | Stock firmware. `klippy/extras/k2_motor.py` speaks their protocol, using only frames seen in the stock capture |
| Belt tensioners (X, Y) | RS485 boards 0x21 / 0x22 | Stock firmware. `klippy/extras/k2_belt.py` |
| Probe | load cell (CS1237) | upstream `load_cell_probe` with K2 patches |
| Accelerometer | LIS2DW on the toolhead | upstream `lis2dw` and input shaper |
| Cameras | nozzle cam + chamber cam (USB) | `ustreamer` → nginx `/webcam/` and `/webcam2/`; timelapse (moonraker-timelapse, one frame per layer from the chamber cam) |
| Chamber | PTC heater + exhaust fan + light | `M141`/`M191` (stock logic: heat above 40 °C, exhaust keeps it cool below), light on/off by print state |
| Purge / wipe | chute + silicone comb at the back | `PURGE`, `WIPE` (stock positions), run by `START_PRINT`; `LOAD_FILAMENT`, `UNLOAD_FILAMENT`, `M600` (also on runout) |
| Screen | 480×800 RGB panel (GC9503CV) | KlipperScreen (X11); its Wi-Fi tab runs on a wpa_supplicant back end (`klipperscreen/wpa_nm.py`) |

Where it stands, and what's next: **[STATUS.md](../STATUS.md)**. The printer prints; boot image v9 (Ethernet, chamber
cam fix) is in slot A. Open: kernel updates by kexec, A/B OS updates, Moonraker's update manager.

## Layout

| Path | What |
|---|---|
| `install/` | The four install steps from the README, and the two scripts they run on the printer |
| `updates/` | Updates for a printer that is already converted (`push.sh`, `install.sh`, `rollback.sh`) |
| `k2ftp/` | Read-only FTP server for finished prints, timelapses and logs |
| `config/printer.cfg` | The printer config: motors, homing, probe, heaters, fans, chamber, belts, input shaper, START/END/PAUSE/RESUME, PURGE/WIPE, M141/M191, LOAD/UNLOAD/M600, light macros |
| `klippy/extras/` | K2-only Klipper modules: `k2_motor.py` (RS485 motor boards), `k2_belt.py` (belt tensioners). `klippy/test_k2_motor.py` is their offline test |
| `printer_patches/` | Patched upstream klippy files (`mcu.py`, `load_cell_probe.py`, `trigger_analog.py`), small add-ons (MCU auto-restart, bootloader wait), the init script |
| `fw/klipper-29d4ec2-k2.patch` | The MCU firmware changes, as one patch on upstream Klipper `29d4ec2`: Creality bootloader header, 0x3000 start address, transparent UART |
| `mcu/` | MCU build configs (main, main behind the bootloader, toolhead) and the transparent-UART sources |
| `k2fw/` | `k2-fw`: update the main MCU, toolhead MCU and RS485 boards from the printer itself through Creality's bootloaders (no ST-Link, no cables). Creality's `mcu_util*` tools are not included; copy them from your printer's stock firmware |
| `k2ai/` | On-printer print-failure watcher: `k2ai-detect` (ncnn YOLOv5n, cross-built), `k2ai_guard.py` (pause and phone alert), service unit, config template. **Optional and not installed by the four install steps**: build it with `build_ncnn.sh` and `build_detect.sh` (the commands are in their headers) and copy it to `/mnt/UDISK/k2ai` by hand. The models are not included (Creality's); copy them from the stock OS `/usr/lib/yolov5` |
| `backups/os_build/` | Host OS build: kernel config and patch, device tree, Debian rootfs build, rootfs overlay, KlipperScreen chroot, bring-up scripts (Moonraker, Mainsail, cameras), FEL tools. Start at `OS_BUILD.md` |
| `backups/*.md` | Reverse-engineering notes: motor board protocol, belt tensioner, MCU bootloader, OS extract, recovery |
| `stock/` | Scripts used against the stock OS: recon, bus sniffer, firmware packer, bootloader flash helpers, restore |
| `slicer/` | Flattened slicer profiles for the mainline macros (START_PRINT with chamber temperature, a timelapse frame per layer) |
| `klipperscreen/` | KlipperScreen extras: Wi-Fi tab back end for wpa_supplicant and its installer, ffmpeg in the KlipperScreen chroot, moonraker-timelapse installer |
| `backups/bootlogo/` | Boot logo: `make_bootlogo.py` turns a PDF/PNG into the 480×800 BMP the bootloader shows. `bootlogo_k2mainline.bmp` is the project logo in that format. `install_bootlogo.sh` puts a logo on the printer (see the README). The install itself leaves Creality's boot logo in place |
| `PORT_NOTES.md`, `HOST_PORT.md` | The port plan and hardware notes |
| `tools/export_from_workdir.sh` | How this repo is filled from the working folder: an allowlist, plus a secret scan |

The `backups/` name comes from the working folder (the docs refer to these paths). Only notes and
build sources are here, none of the dumps.

## Not in this repo, on purpose
- eMMC and partition dumps, the stock MCU flash dump, the stock config extract: they are one printer's data.
- Creality's binaries: MCU and motor-board firmware, `mcu_util`, `mcu_util_485`, `libCrLog`, the AI models, the recovery images.
- Built images (`bootA_mainline.img`, `zImage-dtb-fel`, `.dtb`, `rootfsA_mainline.ext4`): rebuild them with `backups/os_build/build.sh`.
- klippy logs, bus captures, recon output, photos.
- Secrets. The rootfs overlay ships **placeholders** for `/root/.ssh/authorized_keys` and the Wi-Fi config.
  `install/2_build.sh` adds your own key and Wi-Fi from `install/config`.
  The phone (ntfy) topics only live in `/mnt/UDISK/k2ai/k2ai.json` on the printer; `k2ai/k2ai.example.json` is the template.

## Rules that stay
- Never erase or overwrite the MCU bootloaders (the toolhead MCU bootloader at 0x0000-0x3000 most of all), and no mass erase or option-byte writes.
- Motor boards only get frames seen in the stock capture. Never send encoder or electrical-offset calibration, address changes, or writes to parameters that stock never wrote.
- No boot slot change until the new image passes the FEL test.
