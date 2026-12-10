<p align="center"><img src="docs/img/k2-mainline.png" alt="K2 Mainline by KAZE Drones" width="560"></p>

<h1 align="center">K2 Mainline</h1>

<p align="center">
  <b>Standard Klipper, Moonraker, Mainsail and KlipperScreen on Debian for the Creality K2 Plus.</b><br>
  Creality's system stays on the printer in a second slot, so you can go back.
</p>

<p align="center">
  <a href="#connect-your-pc-and-the-printer">Connect</a> ·
  <a href="#install">Install</a> ·
  <a href="#before-your-first-print">First print</a> ·
  <a href="#using-the-printer">Daily use</a> ·
  <a href="#custom-boot-logo">Boot logo</a> ·
  <a href="#troubleshooting">Troubleshooting</a> ·
  <a href="#go-back-to-crealitys-firmware">Go back</a> ·
  <a href="docs/HOW_IT_WORKS.md">How it works</a>
</p>

---

> [!WARNING]
> **This has run on one printer so far.** The install scripts repeat what was done on that K2 Plus. They were
> tested against a simulated printer, but **nobody has run them on a second real printer yet**. You would be
> the first, at your own risk. Read [What can go wrong](#what-can-go-wrong) before you start.

## Is this for you?

| | |
|---|---|
| **Printer** | Creality **K2 Plus** only. Not the K2, K2 Pro, K1 or any other model. Step 1 checks your printer and stops, without changing anything, if it doesn't match. |
| **You get** | Upstream Klipper you can read and change, Mainsail in the browser, KlipperScreen on the printer's own screen, both cameras, timelapse, read-only FTP, SSH. |
| **You lose** | The **CFS** (multi-color box), **Creality Cloud** and the **Creality app**. You print from a spool on the side holder. |
| **Skill needed** | You can copy commands into a terminal and edit one text file. No soldering, no cables, no opening the printer. |
| **Time** | About 2 hours, mostly waiting. You need to be present for about 15 minutes of it. |

### What you get, compared with stock

| Feature | Creality firmware | K2 Mainline |
|---|---|---|
| Klipper | Creality's fork, parts closed | Upstream Klipper plus a small open patch |
| Operating system | Creality's (OpenWrt based) | Debian 13, Linux 6.12 |
| Web interface | Fluidd | Mainsail |
| Printer screen | Creality's | KlipperScreen |
| Closed-loop motors, stall homing | Yes | Yes |
| Load-cell probing, bed tilt, bed mesh | Yes | Yes |
| Input shaper | Yes | Yes |
| Automatic belt tensioning | Yes | Yes (`BELT_CHECK`, `BELT_TENSION`) |
| Heated chamber | Yes | Yes (`M141`, `M191`) |
| Nozzle and chamber cameras | Yes | Yes, plus timelapse |
| Filament runout, load, unload, `M600` | Yes | Yes |
| Wi-Fi and Ethernet | Yes | Yes |
| CFS multi-color | Yes | **No** |
| Creality Cloud and app | Yes | **No** |
| AI failure detection | Yes | Optional, manual setup, not validated (`k2ai/`) |

The full list, with known limits, is in [STATUS.md](STATUS.md).

## How the install works

Your PC does the work. It talks to the printer over your home network. No cable goes between them.

```mermaid
flowchart LR
    A["<b>1. Backup</b><br>20 min<br>checks the printer,<br>saves a full copy"] --> B["<b>2. Build</b><br>about 1 hour<br>PC only"]
    B --> C["<b>3. Flash</b><br>10 min<br>writes slot A,<br>flashes 2 boards"]
    C --> D["<b>4. Setup</b><br>30 min<br>installs Klipper<br>and the rest"]
    D --> E["First-print<br>checks"]
```

The printer's storage has two system slots, A and B. Creality's system runs from **slot B** and is left alone.
Debian goes into **slot A**. Going back is a matter of telling the printer to boot slot B again.

| Part of the printer | What the install does to it |
|---|---|
| Slot B (Creality's system) | Nothing. It stays as your way back. |
| Slot A | Overwritten with Debian. |
| Main board and toolhead controllers | Flashed with Klipper firmware through Creality's own bootloader. The bootloaders are not touched. Creality's system puts its own firmware back if you return to it. |
| Motor driver boards, belt tensioner boards | Nothing. They keep Creality's firmware. |
| Your files on the printer (`/mnt/UDISK`) | Kept. New folders are added next to them. |

Nothing heats or moves during the four steps.

## What you need

- [ ] A **K2 Plus** on Creality's firmware, switched on and idle. The original printer was on firmware 1.1.7.0.
- [ ] **Root access turned on** and the printer's **IP address**. Both come from the printer screen; the next
      section shows where.
- [ ] A PC on the **same network**, running **Linux** or **Windows with WSL**, with about **25 GB free**.
- [ ] Your **Wi-Fi name and password**, unless the printer is on Ethernet. The installer handles a normal
      home network with a password of 8 to 63 characters. Enterprise (username and password) Wi-Fi is not
      supported by the installer.
- [ ] **2 GB free on the printer.** Delete old prints and timelapses if it is full.
- [ ] A spool on the **side holder**, not in the CFS, for the first print.

## Connect your PC and the printer

**There is no cable between the PC and the printer.** Both only need to be on the same home network, which
means connected to the same router. Everything in this guide travels over that network.

```mermaid
flowchart LR
    PC["Your PC<br>Wi-Fi or network cable"] --- R(("Your router"))
    R --- P["K2 Plus<br>Wi-Fi, or a network cable<br>in the port on the back"]
```

1. **Put the printer on your network.** If you set it up with Creality's app or screen, it is already on your
   Wi-Fi. For a wired connection, run a network cable from the RJ45 port on the back of the printer to your
   router.
2. **Put the PC on the same network.** Use your normal Wi-Fi or a cable to the same router. A guest Wi-Fi
   network will not work, because guest networks keep devices apart.
3. **Find the printer's IP address.** On the printer screen tap the gear icon (**Settings**), then
   **Network**. The address is shown under your network's name. It looks like `192.168.1.50`. Write it down.
4. **Turn on root access.** On the printer screen go to **Settings**, scroll down and tap
   **Root account information**. Read the notice, tick the box, wait 30 seconds and confirm. The screen then
   shows the user name `root` and a **password**. Write the password down. You type it once, in step 1.
5. **Check that the PC can reach the printer.** Open this address in a browser on the PC, with your printer's
   numbers in place of `PRINTER_IP`:

   ```text
   http://PRINTER_IP:4408
   ```

   Creality's web page (Fluidd) should appear. If it does, the connection works. If it does not, the PC and
   the printer are not on the same network, or the address is wrong.

> [!TIP]
> In your router's settings, reserve the printer's address (often called "DHCP reservation" or "static
> lease") so it stays the same. The install scripts and your slicer both use this address.

### How to run the commands in this guide

- **Where:** in a terminal on the PC. On Windows that is the **Ubuntu** app from the Start menu, after the
  setup below. On Linux it is your normal terminal. Nothing is typed on the printer.
- **How:** copy one grey box at a time, paste it into the terminal and press **Enter**. In the Ubuntu window
  on Windows, right-click pastes.
- **`PRINTER_IP`:** wherever a command shows `PRINTER_IP`, type your printer's address instead, for example
  `192.168.1.50`.
- **Passwords:** nothing appears on screen while you type a password. That is normal. Type it and press
  Enter.

## Install

### Set up your PC (once)

**On Windows,** open PowerShell as administrator and run this. Then restart the PC and open the **Ubuntu**
app. Do everything after this inside Ubuntu.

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

Close the terminal and open it again. Then get this project:

```bash
git clone https://github.com/KAZE-Drones/K2-Mainline.git
```

```bash
cd K2-Mainline
```

> [!IMPORTANT]
> On Windows, keep the project inside Ubuntu's own home folder (the folder the terminal opens in). The build
> stops if the project is on a Windows drive such as `/mnt/c/`.

Make your settings file:

```bash
cp install/config.example install/config
```

```bash
nano install/config
```

| Setting | What to put |
|---|---|
| `PRINTER_IP` | The printer's IP address |
| `WIFI_NAME` | Your Wi-Fi name. Leave it empty (`""`) if the printer is on Ethernet |
| `WIFI_PASSWORD` | Your Wi-Fi password |
| `WIFI_COUNTRY` | Your two-letter country code, for example `US` or `DE` |

Save with **Ctrl+O, Enter, Ctrl+X**. This file stays on your PC and is never uploaded.

### Step 1: Check the printer and back it up

**20 minutes. Changes nothing on the printer's system.**

```bash
bash install/1_backup.sh
```

It asks for the root password from the printer screen, once. Then it checks the printer and prints one line
per check:

```text
  ok    K2 Plus (model F008)
  ok    host board CR0CN240110C10
  ok    screen gc9503cv_ue_480_800
  ...
  All checks passed.
```

If any line says `FAIL`, stop. The line says what is wrong, and nothing was changed.

It then saves a full copy of the printer's system, about 1.1 GB, to `my-printer/emmc_backup.img.gz`.

> [!IMPORTANT]
> **Copy the `my-printer` folder somewhere safe.** It is your complete way back if everything else fails.

### Step 2: Build everything

**About 1 hour. Runs only on your PC.** You can leave it.

```bash
bash install/2_build.sh
```

It downloads and builds the Linux kernel, the Debian system, the screen software, the firmware for the two
controller boards, and Klipper. It also creates an SSH key for the printer at `~/.ssh/k2_printer_ed25519` and
puts your Wi-Fi settings into the system image. The result is in `dist/`.

It ends with `Step 2 done` and a list of the files.

### Step 3: Install it on the printer

**10 minutes. This is the step that changes the printer.**

```bash
bash install/3_flash.sh
```

It checks the printer again, tells you what it will do, and waits. Type `FLASH` to continue.

> [!CAUTION]
> **Do not switch the printer off during this step**, and keep it on until step 4 has finished.

The printer reboots at the end. The screen may stay on the logo for a while. That is normal.

### Step 4: Finish the setup

**30 minutes. The printer downloads packages, so it needs internet access.**

```bash
bash install/4_setup.sh
```

It waits for the printer to come back, then installs Klipper, Moonraker, Mainsail, KlipperScreen, the cameras,
timelapse and FTP. At the end it prints:

```text
  Web interface:  http://PRINTER_IP
  SSH:            ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP
  FTP (read-only): user k2, the password printed above. It is only shown once.
```

**Write the FTP password down.** If this step stops part way, run it again. It picks up safely.

## Before your first print

Stay next to the printer for these, with your hand near the power switch.

1. **Check the nozzle size.** The config is set for a **0.6 mm** nozzle. If yours is different, open the web
   page, go to **Machine**, open `printer.cfg`, change `nozzle_diameter`, and click **Save & Restart**.

2. **Home it.** On the printer screen: **Move → Home → Home All**. X and Y move gently to their corners, the
   bed goes down to its switches, then rises until the nozzle taps it. If anything sounds or looks wrong, turn
   the printer off.

3. **Tune for your printer's vibration.** The saved values came from another machine. With the bed clear, type
   these in the web page's **Console**. The printer shakes loudly for a few minutes. That is normal.

   ```text
   G28
   SHAPER_CALIBRATE
   SAVE_CONFIG
   ```

4. **Set up your slicer.** In **OrcaSlicer**, pick the **Creality K2 Plus** printer with your nozzle size.
   Under **Printer settings → Machine G-code**, replace these four boxes.

   <details>
   <summary><b>Machine start G-code</b></summary>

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

   </details>

   <details>
   <summary><b>Machine end G-code</b></summary>

   ```text
   END_PRINT
   ```

   </details>

   <details>
   <summary><b>Layer change G-code</b></summary>

   ```text
   SET_PRINT_STATS_INFO CURRENT_LAYER={layer_num + 1}
   TIMELAPSE_TAKE_FRAME
   ```

   </details>

   <details>
   <summary><b>Pause G-code</b></summary>

   ```text
   PAUSE
   ```

   </details>

   Ready-made profiles for a 0.6 mm nozzle and ASA are in `slicer/flat/`.

5. **Print something small** and watch the first layer. The bed is measured before every print, so there is no
   Z offset to set. If the first layer is too high or too low, adjust it on the screen under
   **More → Fine Tuning**.

> [!TIP]
> For ASA and ABS, keep the back panel on. From cold, the chamber takes more than 20 minutes to get near 50 °C.

## Using the printer

### Ways to connect after the install

| You want to | Use | How |
|---|---|---|
| Watch and control the printer | A web browser on any PC or phone on your network | Open `http://PRINTER_IP`. This is Mainsail: temperatures, cameras, start and stop prints. |
| Start a print by hand | Mainsail | Slice in OrcaSlicer, export the G-code file, drag it onto the Mainsail page, then click the file and choose **Print**. |
| Send prints straight from the slicer | OrcaSlicer | Click the Wi-Fi icon next to the printer's name. Host type **Octo/Klipper**, hostname `PRINTER_IP`, API key empty. Click **Test**, then use **Print** after slicing. |
| Type commands | Mainsail's **Console** page | Type a command such as `G28` or `BELT_CHECK` and press Enter. |
| Change the configuration | Mainsail's **Machine** page | Click `printer.cfg`, edit, then **Save & Restart**. |
| Download prints, timelapses and logs | An FTP program such as FileZilla, or `ftp://PRINTER_IP` in Windows Explorer's address bar | Host `PRINTER_IP`, port 21, user `k2`, the FTP password from step 4. You can download, not upload. |
| Log in to the printer's Linux system | The same terminal you installed from | `ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP`. There is no password: the key file on your PC is the login. Keep a copy of it. |
| Use the printer without a PC | The printer's own touchscreen | Home, move, heat, load filament and start files that are already on the printer. |

The printer never needs a USB cable to a PC. The Micro USB port inside is only for Creality's recovery tool.

### On the printer's screen and in the browser

| What | Where |
|---|---|
| Web interface | `http://PRINTER_IP` |
| Light on/off | **Light** on the printer's main screen |
| Live camera | **Camera** on the printer's main screen (tap the picture to close) |
| Move the bed | **Move** on the screen: the top Z button raises the bed, the bottom one lowers it |
| Change Wi-Fi | The network tab on the printer screen |
| Get finished prints, timelapses and logs | FTP to `PRINTER_IP`, user `k2`, read-only |
| Log in | `ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP` |

### Commands for the Console

| Command | What it does |
|---|---|
| `LOAD_FILAMENT` / `UNLOAD_FILAMENT` | Heats, then loads or unloads at the purge chute. Optional `TEMP=` |
| `M600` | Filament change during a print. Also runs by itself when the filament runs out |
| `KEEPOUT` | Lists the keep-out zones the head may not enter. `KEEPOUT ENABLE=0` turns them off until the next restart |
| `M141 S50` | Chamber target. Above 40 it heats, 1 to 40 runs the exhaust fan as a thermostat, 0 is off |
| `BELT_CHECK` | Reads the tension of both belts |
| `BELT_TENSION` | Tensions the belts the way Creality's firmware does |
| `LIGHT_ON` / `LIGHT_OFF` | Chamber light |
| `PURGE` / `WIPE` | Purge into the chute, wipe the nozzle on the comb |

### New FTP password

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo python3 /mnt/UDISK/k2ftp/k2ftp.py --set-password && sudo chown k2: /mnt/UDISK/k2ftp/k2ftp.json"
```

## Updating a printer that is already converted

Run these from the project folder while the printer is **idle**. Get the latest files first:

```bash
git pull
```

Update everything. Nothing heats or moves, and Klipper restarts once:

```bash
bash updates/2026-11-16/push.sh PRINTER_IP
```

If you changed `printer.cfg` yourself, it stops and shows the differences instead of overwriting them. To
update **only the printer screen** and leave your config alone:

```bash
bash updates/2026-11-16/push.sh PRINTER_IP --screen-only
```

Undo an update:

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo bash /mnt/UDISK/k2-updates/k2-update-2026-11-16/rollback.sh"
```

### Update to the latest version of this repo

`install/printer/update_printer.sh` brings an installed printer up to the files in your checkout: the K2
Klipper add-ons, the screen fix, `printer.cfg` (your SAVE_CONFIG calibration is kept) and, if you give one,
the time zone. Nothing heats or moves. From the project folder, with the printer idle:

```bash
git pull
```

```bash
git archive HEAD | ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo rm -rf /mnt/UDISK/k2install/repo && sudo mkdir -p /mnt/UDISK/k2install/repo && sudo tar xf - -C /mnt/UDISK/k2install/repo"
```

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo bash /mnt/UDISK/k2install/repo/install/printer/update_printer.sh --tz America/Chicago"
```

`printer.cfg` is replaced whole. Anything that only your printer has (an add-on macro pack, your own
macros or overrides) goes in `config/local/*.cfg` next to it: that folder is read last and is never
touched by an update. If your `printer.cfg` has sections or includes the repo's does not, the script
lists them and changes nothing. Move them into `config/local/`, or add `--force` to drop them.
To run your own G-code after a filament load or unload, define `[gcode_macro _AFTER_LOAD]` or
`[gcode_macro _AFTER_UNLOAD]` in `config/local/` instead of copying the repo's load/unload macros: a copied
macro hides every later repo change to it. Every replaced file is backed up in
`/mnt/UDISK/k2-updates/backup-<date>/`.

## Custom boot logo

The boot logo is the picture the printer shows for the first seconds after power-on. The install leaves
Creality's logo in place. You can replace it with the K2 Mainline logo or with your own picture.

<p align="center"><img src="docs/img/k2-mainline.png" alt="The K2 Mainline boot logo" width="400"></p>

> [!WARNING]
> `install_bootlogo.sh` has not been run on a printer yet. On the original printer the logo was replaced by
> hand. The script checks the partition and both files before it writes anything, keeps the old logo, and
> only replaces that one file. The logo belongs to the bootloader, so it also shows if you go back to
> Creality's system.

### 1. Draw your picture

- Make a **PNG, 800 pixels wide and 480 pixels high**, the way you see the screen (landscape).
- Any drawing program works. Keep text and logos about 20 pixels away from the edges.
- Use only artwork you are allowed to use.

To use the K2 Mainline logo instead, skip to step 3 and use `backups/bootlogo/bootlogo_k2mainline.bmp`.

### 2. Convert it

On the PC, in the project folder:

```bash
sudo apt install -y python3-pil
```

```bash
python3 backups/bootlogo/make_bootlogo.py mylogo.png bootlogo.bmp --full
```

This writes two files:

| File | What it is |
|---|---|
| `bootlogo.bmp` | The logo in the bootloader's format. It looks turned on its side when you open it. That is correct: the screen is mounted sideways. |
| `bootlogo_upright.png` | A preview of how it will look on the printer. Check this one. |

If your picture is not 800 x 480, it is scaled to fit and the rest is filled with a background colour. Choose
the colour with `--bg`, for example `--bg ffffff` for white. Without `--full`, the script treats the picture
as a logo: it crops it, scales it and centres it on a black screen.

### 3. Put it on the printer

Copy the logo and the installer to the printer:

```bash
scp -i ~/.ssh/k2_printer_ed25519 bootlogo.bmp backups/bootlogo/install_bootlogo.sh k2@PRINTER_IP:/tmp/
```

Install it:

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo sh /tmp/install_bootlogo.sh /tmp/bootlogo.bmp"
```

It ends with `Boot logo installed`. Switch the printer off and on to see it. If it says `STOPPED`, nothing
was changed, and the line says why.

### Put the old logo back

The first install keeps the old logo on the printer. To restore it:

```bash
scp -i ~/.ssh/k2_printer_ed25519 backups/bootlogo/install_bootlogo.sh k2@PRINTER_IP:/tmp/
```

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo sh /tmp/install_bootlogo.sh --restore"
```

## Troubleshooting

| Problem | What to do |
|---|---|
| Step 1 shows `FAIL` | Read the line. Nothing was changed. If it says the printer runs from the wrong slot, it also shows the command to fix that. |
| Step 1 can't connect | Check `PRINTER_IP` in `install/config`, that the PC and printer are on the same network, and that Root account is on. |
| Step 2 says Docker is not running | Run `sudo service docker start`, then run step 2 again. |
| Step 2 says to clone inside Linux | The project is on a Windows drive. Clone it again in Ubuntu's home folder (`cd ~`). |
| Step 2 stops for another reason | Run it again. Finished parts are kept. |
| Step 3 stops | The printer still boots Creality's system. Turn it off and on. It restores its own firmware. |
| Step 4 can't find the printer | Its address may have changed. Find `k2-mainline` on your router, update `PRINTER_IP` in `install/config`, and run step 4 again. |
| The printer went back to Creality's screen after step 3 | It found no network for 8 minutes and returned to stock by itself. Fix the Wi-Fi in `install/config` or plug in Ethernet, then run steps 2 and 3 again. |
| Step 4 stops part way | Run it again. It picks up safely. |
| Screen is green | Switch the printer off, wait 10 seconds, switch it on. |
| After **Firmware Restart** the screen shows an error or a Restart button for about 20 seconds | Wait. The boards need about 16 seconds to start after a reset. Pressing Restart again in that time does nothing (the log says the MCU "is still starting"). |
| Klipper shows an error | Open the web page. The log is at `/mnt/UDISK/klipper-mainline/logs/klippy.log`, also over FTP under `/logs`. |
| No chamber camera | Unplug anything from the Micro USB port inside the printer. The camera shares that port. |
| Times on the printer are hours off | The printer runs on UTC. Set your zone: `ssh k2@<printer> sudo timedatectl set-timezone America/Chicago` (your zone's name), then restart Klipper. New installs use `TIMEZONE` in `install/config`. |
| A move is refused with "keep-out zone" | The head would have driven into the area behind the back-left of the bed, where it hit something on 2026-12-10. Move it another way. `KEEPOUT` lists the zones (`[k2_keepout]` in `printer.cfg`). |

If you are stuck, open an issue on GitHub and include the last 30 lines the failing step printed, and
`klippy.log` if Klipper started.

### What can go wrong

- **Before you type `FLASH` in step 3,** nothing on the printer's system has changed. You can stop at any
  time.
- **If step 3 fails,** the printer is still set to boot Creality's system. A power cycle brings it back.
- **If Debian starts but finds no network,** it switches back to Creality's system by itself after 8 minutes.
- **If the printer does not start at all,** use
  [Creality's firmware recovery](https://wiki.creality.com/en/k2-flagship-series/k2-plus/firmware-flashing).
  It needs a PC and the Micro USB port inside the printer. This is the last resort, and it is why step 1
  makes a backup.

## Go back to Creality's firmware

```bash
ssh -i ~/.ssh/k2_printer_ed25519 k2@PRINTER_IP "sudo fw_setenv boot_partition bootB && sudo fw_setenv root_partition rootfsB && sudo reboot"
```

Creality's system starts and puts its own firmware back on the boards by itself.

> [!NOTE]
> This command has not been tested from Debian yet. If it doesn't work, use Creality's firmware recovery
> linked above. More detail is in [the recovery notes](backups/RECOVERY.md).

## Network security

The web interface has **no login**. Any device on the same network as the printer can control it, including
heating and moving. Klipper and Moonraker run as root. Keep the printer on a network you trust and do not
expose it to the internet.

## Questions

<details>
<summary><b>Will the CFS work later?</b></summary>

Not planned yet. Its protocol would have to be ported the same way the motor boards were.
</details>

<details>
<summary><b>Does it work on the K2, K2 Pro or K2 Plus Combo?</b></summary>

Only the K2 Plus printer itself is supported. A K2 Plus Combo is a K2 Plus with a CFS: the printer works, the
CFS does not. Other models have different boards, and step 1 refuses them.
</details>

<details>
<summary><b>Do I need to open the printer or connect a cable?</b></summary>

No. Everything goes over the network. Only Creality's recovery tool, the last resort, needs the Micro USB
port inside.
</details>

<details>
<summary><b>Can I keep my own printer.cfg changes?</b></summary>

Yes. Updates compare your file with the one they expect and stop, showing the differences, instead of
overwriting your changes. Calibration saved with `SAVE_CONFIG` is always kept.
</details>

<details>
<summary><b>Which versions does it install?</b></summary>

Klipper, KlipperScreen, Moonraker, Mainsail, moonraker-timelapse and the Linux kernel are fixed to the
versions the port was made with, so the install does the same thing every time. Debian packages come from
Debian 13 at install time.
</details>

<details>
<summary><b>Where do the Creality files come from?</b></summary>

From your own printer. Step 1 copies the Wi-Fi firmware and the device tree from it, and step 3 keeps
Creality's board update tools on the printer. No Creality binaries are in this repository.
</details>

## For people changing this project

**Safety rules:**

- Never erase or overwrite the MCU bootloaders, and no mass erase or option-byte writes.
- Motor boards only get commands seen from the stock firmware. Never send encoder or electrical-offset
  calibration or address changes.
- Don't commit your `install/config`, `my-printer/` or `dist/` folders. They hold your Wi-Fi details and your
  printer's data, and are ignored by git.

**Where things are:**

| Path | What |
|---|---|
| `install/` | The four install steps and the scripts they run on the printer |
| `config/printer.cfg` | The printer config and all macros |
| `klippy/extras/` | K2-only Klipper modules: motor boards, belt tensioners |
| `fw/`, `mcu/` | The firmware patch on upstream Klipper and the board build configs |
| `backups/os_build/` | Kernel config, device tree, Debian build |
| `updates/` | Updates for a converted printer |
| `backups/*.md` | Reverse-engineering notes: motor protocol, bootloader, recovery |

More: [How it works](docs/HOW_IT_WORKS.md) · [Status](STATUS.md) · [Recovery notes](backups/RECOVERY.md) ·
[OS build](backups/os_build/OS_BUILD.md)

## License and credits

GPL-3.0 (see `LICENSE`), the same as Klipper, which most of this builds on. Two exceptions: the Linux kernel
patches in `backups/os_build/kernel-patches/` are GPL-2.0 like the kernel, and the device tree files carry
their own licence line. The libraries in `k2ftp/lib/` keep their own licences, included next to them.

Built on [Klipper](https://github.com/Klipper3d/klipper), [Moonraker](https://github.com/Arksine/moonraker),
[Mainsail](https://github.com/mainsail-crew/mainsail),
[KlipperScreen](https://github.com/KlipperScreen/KlipperScreen),
[moonraker-timelapse](https://github.com/mainsail-crew/moonraker-timelapse) and Creality's published
[K2 Series Klipper source](https://github.com/CrealityOfficial/K2_Series_Klipper).

This project is not affiliated with or endorsed by Creality or the Klipper project. Made by KAZE Drones Inc. The KAZE Drones name and
logo are trademarks of KAZE Drones Inc. and are not covered by these licences.
