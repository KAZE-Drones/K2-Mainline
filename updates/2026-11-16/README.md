# K2 Plus update 2026-11-16

## What changes
| Area | Change | Why |
|---|---|---|
| Chamber heater | `control: pid` (Kp 35, Ki 0.06, Kd 300, smooth_time 2) instead of stock's `watermark` | Watermark switches the PTC full on / full off around ±2 C: the chamber air swings 6-9 C every few minutes (simulated). That shows as Z banding on tall prints and makes ASA warp. PID holds a steady partial power. |
| Chamber exhaust (M141 S1..40) | proportional 20-100 % instead of on/off | Same reason, for PLA/PETG. |
| PAUSE / RESUME | PAUSE keeps nozzle, bed, chamber temperatures and the spot; RESUME heats back up (nozzle over the chute), wipes, returns, continues | Before, RESUME continued with cold heaters and klippy stopped the print. Dashboards resume through this. |
| Light | stays on (camera needs it); `_LIGHT_VARS auto_off_min` > 0 brings back the auto-off | The chamber camera was black after the 10-minute auto-off. |
| FTP | read-only FTP on port 21: `/gcodes`, `/timelapse`, `/logs`; user `k2`, password printed once at install | Pull finished files and logs like on stock. Passive ports 60000-60031. |
| Screen | `--panel-now` re-sends the panel init once; `--panel-boot` does it at every boot | Green screen after warm reboots / FEL. |
| Heat check | `k2_heatcheck.py`: bed 100 + chamber 50 for 20 min, logs power and temperature, prints how steady | Confirms the chamber PID on the real printer. Heats: only with GO. |
| Slicer (PC side) | `SET_PRINT_STATS_INFO` total and current layer | Layer count in Mainsail and dashboards. Re-slice to get it. |
| Printer screen | KlipperScreen main menu gets **Light** (`LIGHT_TOGGLE`) and **Camera** (live view, tap to close); `use_dpms: False`; `invert_z: True` (top Z button on the Move screen raises the bed) | Light and camera from the printer itself. DPMS stops the panel's pixel clock, and the screen was found green after idle nights (a power-off with the switch clears it). The screen still blanks after an hour, with a black screensaver. |

Bed PID is unchanged (stock values); the heat check shows whether it needs `PID_CALIBRATE HEATER=heater_bed TARGET=100`.

## Morning, from the PC
1. `bash updates/2026-11-16/push.sh <printer address> --panel-now` (printer idle; nothing heats or moves).
   It stops with a diff if printer.cfg was changed on the printer since 2026-11-13 (or since this update's
   first release, `printer.cfg.base-a`; rerunning over that one adds the newer parts).
   The FTP password is printed once at the end.
2. Screen: if it was green and is normal now, run again with `--panel-boot` to make that permanent.
3. Heat check (GO needed): `ssh k2@<printer> python3 /mnt/UDISK/k2-updates/k2_heatcheck.py`.
   Pass: chamber within about ±0.5 C after it settles, no power 0/1 flips, bed within ±0.3 C.
4. Undo: `ssh k2@<printer> sudo bash /mnt/UDISK/k2-updates/k2-update-2026-11-16/rollback.sh`.
