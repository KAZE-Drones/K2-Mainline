# Status

The port runs on one Creality K2 Plus (host board `CR0CN240110C10`, hardware 140). It prints. The install
scripts in `install/` repeat what was done on that printer, but they have **not yet been run on a second,
stock printer**.

## What works

| Area | State |
|---|---|
| MCU firmware (main board + toolhead) | Upstream Klipper `29d4ec2` with the K2 patch, flashed through Creality's bootloaders. The bootloaders are untouched. |
| Motor boards (`k2_motor.py`) | RS485 bus and the toolhead's transparent bus: discovery, read-compare-write of parameters, stall modes, protection poll. 5 of 5 boards answer. |
| Homing | X/Y stall homing at 25 mm/s. Z goes down to the optical switches (this squares the bed), then a load-cell tap. |
| Probe (CS1237 + `load_cell_probe`) | Works hot, 0.003 mm standard deviation. Each point is the median of 3 taps. |
| Input shaper | Measured with the toolhead's LIS2DW. The values in `printer.cfg` are from the original printer: run `SHAPER_CALIBRATE` on yours. |
| Belt tensioners (`k2_belt.py`) | `BELT_CHECK` reads both belts, `BELT_TENSION` tensions them the way stock does. |
| Heat and extrusion | Nozzle 260 °C and bed 100 °C held through ASA prints. Bed and chamber PID checked with `k2_heatcheck.py`. |
| Chamber | `M141` / `M191`: heater above 40 °C, exhaust fan as a thermostat below. From cold it needs more than 20 minutes to get near 50 °C, with the back panel on. |
| Filament | `LOAD_FILAMENT`, `UNLOAD_FILAMENT`, `M600`, runout during a print. Purge and nozzle wipe at the back in `START_PRINT`. |
| Host OS | Debian 13 with Linux 6.12 in slot A. Creality's system stays in slot B. |
| Network | Wi-Fi and the RJ45 Ethernet port. |
| Screen | KlipperScreen, with Light and Camera buttons and a Wi-Fi tab. |
| Cameras | Nozzle and chamber cameras in Mainsail. Timelapse with one frame per layer. |
| Files | Read-only FTP for finished prints, timelapses and logs. |
| Board firmware updates | `k2-fw` updates the main board and toolhead MCUs from the printer, with no cables. |

## Known limits

- **The CFS (multi-color box) does not work.**
- Creality Cloud and the Creality app do not work.
- **The chamber camera only works while nothing is plugged into the Micro USB port** inside the printer. The two
  share one USB port.
- If the screen turns green, switch the printer off for 10 seconds. The panel only recovers after a real
  power-off.
- Mainsail's **Save & Restart** after the extruder has moved can leave the extruder board silent. Klipper then
  restarts the firmware by itself. This path has not fired on hardware yet.
- `k2-fw rs485` (firmware for the motor and belt boards) is installed but has never been run.
- The print-failure watcher in `k2ai/` is optional, is not installed by the install steps, and has not been
  validated on a real failed print.

## Not tested

- The four install steps on a real stock printer. They were tested against a simulated printer, and the setup
  step in a Debian 13 armhf container.
- Going back to Creality's system with `fw_setenv` from Debian. Creality's firmware recovery over Micro USB is
  the fallback.

## Open work

- Kernel and device-tree updates by kexec. The handover works; the new kernel does not come up yet.
- A/B updates of the whole OS with automatic fallback.
- Klipper, Moonraker and Mainsail through Moonraker's update manager.
- Report the `load_cell_probe` leak upstream (`backups/upstream_bug_load_cell_leak.md`).

## Rules that stay

- Never erase or overwrite the MCU bootloaders.
- Motor boards only get commands seen from the stock firmware.
- No boot slot change until the new image has booted in a FEL test.

The notes in `backups/` are the working notes from the port, kept as they were written. Dates and times in
them refer to the original printer.
