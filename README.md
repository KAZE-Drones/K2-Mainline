# K2 Plus on Klipper and Debian

Replace the software on a Creality **K2 Plus** with standard **Klipper, Moonraker, Mainsail and
KlipperScreen** on Debian. Creality's system stays on the printer in a second slot, so you can go back.

You run **four commands** on your PC. The whole thing takes about 2 hours, mostly waiting.

## Read this first

- **The port runs on one printer so far.** The install scripts repeat what was done on that K2 Plus. They were
  tested on a PC against a simulated printer, but **have not been run on a real one yet**. You would be the
  first, at your own risk. Creality's system stays on the printer as the way back.
- **The CFS (multi-color box) does not work.** Print from a spool on the side holder.
- **Creality Cloud and the Creality app stop working.** You use the web page and the printer's screen instead.
- **K2 Plus only.** Step 1 checks your printer and stops, without changing anything, if it doesn't match.

## What you need

- A K2 Plus on Creality's firmware, idle, with **root access turned on**. Turn it on in the printer's
  settings (Root account). The screen shows a password; you will type it once.
- The printer's IP address, from its network settings.
- A PC on the same network, running **Linux** or **Windows with WSL**, with about 25 GB free.

## Install

### Set up your PC (once)

**On Windows,** open PowerShell as administrator, run this, then restart and open the **Ubuntu** app.
Do everything after this inside Ubuntu.

```powershell
wsl --install -d Ubuntu
```

**In Ubuntu or Linux:**

```bash
sudo apt update && sudo apt install -y git python3 docker.io
```

```bash
sudo usermod -aG docker $USER
```

Close the terminal and open it again, then get this project:

```bash
git clone https://github.com/KAZE-Drones/K2-Klipper-and-Debian.git
```

```bash
cd K2-Klipper-and-Debian
```

```bash
cp install/config.example install/config
```

```bash
nano install/config
```

Fill in `PRINTER_IP` and your Wi-Fi name and password. Leave the Wi-Fi name empty if the printer is on
Ethernet. Save with **Ctrl+O, Enter, Ctrl+X**.

### Step 1: Check the printer and back it up (20 minutes)

```bash
bash install/1_backup.sh
```

It asks for the root password once. If any line says `FAIL`, stop there: nothing has been changed.
Your backup is saved in `my-printer/`. **Keep it.**

### Step 2: Build everything (about 1 hour)

```bash
bash install/2_build.sh
```

This runs only on your PC.

### Step 3: Install it on the printer (10 minutes)

```bash
bash install/3_flash.sh
```

Type `FLASH` when it asks. **Do not turn the printer off** during this step. The printer reboots at the end,
and the screen may stay on the logo for a while.

### Step 4: Finish the setup (30 minutes)

```bash
bash install/4_setup.sh
```

At the end it prints the **web address** and a one-time **FTP password**. Write the password down.

Nothing heats or moves during these four steps.

## Before your first print

Stay next to the printer for these, with your hand near the power switch.

1. **Check the nozzle size.** The config is set for a **0.6 mm** nozzle. If yours is different, open the web
   page, go to **Machine**, open `printer.cfg`, change `nozzle_diameter`, and click **Save & Restart**.
2. **Home it.** On the printer screen: **Move → Home → Home All**. X and Y move gently to their corners, the bed
   goes down to its switches, then rises until the nozzle taps it. If anything sounds or looks wrong, turn the
   printer off.
3. **Tune for your printer's vibration.** The saved values came from another machine. With the bed clear, type
   these in the web page's **Console**. The printer shakes loudly for a few minutes; that is normal.

   ```text
   G28
   SHAPER_CALIBRATE
   SAVE_CONFIG
   ```

4. **Set up your slicer.** In **OrcaSlicer**, pick the **Creality K2 Plus** printer with your nozzle size. Under
   **Printer settings → Machine G-code**, replace these boxes:

   **Machine start G-code**

   ```text
   SET_PRINT_STATS_INFO TOTAL_LAYER=[total_layer_count]
   START_PRINT EXTRUDER_TEMP=[nozzle_temperature_initial_layer] BED_TEMP=[bed_temperature_initial_layer_single] CHAMBER_TEMP=[overall_chamber_temperature]
   M83
   G92 E0
   G1 Z3 F600
   G1 X5 Y20 F9000
   G1 Z0.3 F600
   G1 X5 Y170 E18 F1500
   G1 X5.8 Y170 F3000
   G1 X5.8 Y20 E18 F1500
   G92 E0
   G1 Z1 F600
   ```

   **Machine end G-code**

   ```text
   END_PRINT
   ```

   **Layer change G-code**

   ```text
   SET_PRINT_STATS_INFO CURRENT_LAYER={layer_num + 1}
   TIMELAPSE_TAKE_FRAME
   ```

   **Pause G-code**

   ```text
   PAUSE
   ```

5. **Print something small** and watch the first layer. The bed is measured before every print, so there is no
   Z offset to set. If the first layer is too high or too low, adjust it on the screen under **More → Fine Tuning**.

For ASA and ABS, keep the back panel on. From cold, the chamber takes more than 20 minutes to get near 50 °C.

## Using the printer

| What | Where |
|---|---|
| Web interface | `http://PRINTER_IP` |
| Light on/off | **Light** on the printer's main screen |
| Live camera | **Camera** on the printer's main screen (tap the picture to close) |
| Move the bed | **Move** on the screen: the top Z button raises the bed, the bottom one lowers it |
| Get finished prints, timelapses and logs | FTP to `PRINTER_IP`, user `k2`, read-only |
| Log in | `ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP` |

New FTP password:

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo python3 /mnt/UDISK/k2ftp/k2ftp.py --set-password && sudo chown k2: /mnt/UDISK/k2ftp/k2ftp.json"
```

## Updating a printer that is already converted

Run these from the project folder while the printer is **idle**. Get the latest files first:

```bash
git pull
```

Update everything (nothing heats or moves; Klipper restarts once):

```bash
bash updates/2026-11-16/push.sh PRINTER_IP
```

If you changed `printer.cfg` yourself, it stops and shows the differences instead of overwriting them. To
update **only the printer screen** (Move buttons, Light, Camera) and leave your config alone:

```bash
bash updates/2026-11-16/push.sh PRINTER_IP --screen-only
```

Undo an update:

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo bash /mnt/UDISK/k2-updates/k2-update-2026-11-16/rollback.sh"
```

## If something goes wrong

| Problem | What to do |
|---|---|
| Step 1 shows `FAIL` | Read the line. Nothing was changed. If it says the printer runs from the wrong slot, it also shows the command to fix that. |
| Step 3 stops | The printer still boots Creality's system. Turn it off and on; it restores its own firmware. |
| Step 4 can't find the printer | Its address may have changed. Find `k2-mainline` on your router, update `PRINTER_IP` in `install/config`, and run step 4 again. |
| The printer went back to Creality's screen after step 3 | It found no network for 8 minutes and returned to stock by itself. Fix the Wi-Fi in `install/config` or plug in Ethernet, then run steps 2 and 3 again. |
| Step 4 stops part way | Run it again. It picks up safely. |
| Screen is green | Switch the printer off, wait 10 seconds, switch it on. |
| Klipper shows an error | Open the web page; the log is at `/mnt/UDISK/klipper-mainline/logs/klippy.log`. |

### Go back to Creality's firmware

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo fw_setenv boot_partition bootB && sudo fw_setenv root_partition rootfsB && sudo reboot"
```

Creality's system starts and puts its own firmware back on the boards by itself. This command has not been
tested from Debian yet. If it doesn't work, or the printer won't start at all, use
[Creality's firmware recovery](https://wiki.creality.com/en/k2-flagship-series/k2-plus/firmware-flashing). It
needs the Micro USB port inside the printer.

## Safety rules for anyone changing this project

- Never erase or overwrite the MCU bootloaders, and no mass erase or option-byte writes.
- Motor boards only get commands seen from the stock firmware. Never send encoder or electrical-offset
  calibration or address changes.
- Don't commit your `install/config`, `my-printer/` or `dist/` folders. They hold your Wi-Fi details and your
  printer's data, and are ignored by git.

## More detail

- [How it works](docs/HOW_IT_WORKS.md): hardware, what's in each folder, what is left out
- [Status and history](STATUS.md)
- [Recovery notes](backups/RECOVERY.md)

## License

GPL-3.0 (see `LICENSE`), the same as Klipper, which most of this builds on.
