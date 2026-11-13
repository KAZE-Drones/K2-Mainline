# K2 Plus host recovery (written 2026-11-11, before the first slot A flash)

What was changed on the eMMC tonight, and how to undo each part. Nothing in sections 3 to 5 has
been tested on this printer; they are written from the stock images and from how Allwinner BSP
boards normally behave.

## 0. What the flash changes

| Partition | Change |
|---|---|
| `bootA` (mmcblk0p4) | mainline kernel boot image (`backups/os_build/bootA_mainline.img`, sha256 `b7d55009...`) instead of stock 1.1.6.4 |
| `rootfsA` (mmcblk0p6) | Debian rootfs, customised copy with SSH key, Wi-Fi and the first-boot self-check (sha256 `24c0ed75...`; it holds the Wi-Fi password, so the file is kept outside the project, in WSL `~/k2os/custom/`) instead of stock 1.1.6.4 |
| `env` / `env-redund` (p2/p3) | U-Boot variables `boot_partition=bootA`, `root_partition=rootfsA` (were `bootB` / `rootfsB`). `bootcmd` is unchanged |
| everything else | untouched: `bootB`, `rootfsB` (the stock 1.1.7.0 system), `private`, `rootfs_data`, `UDISK`, boot0/U-Boot |

Copies of the old contents: `backups/parts/bootA.img`, `backups/parts/rootfsA.img`, `backups/parts/env.img`,
`backups/parts/env-redund.img`, and the whole flash up to UDISK in `backups/emmc_system_no_udisk.img`
(sha256 `c569984e955aa32fe6c8fc02e22673952a724f9f7bed867b66cb366851f57383`, re-verified 2026-11-11).

There is **no automatic fallback** in U-Boot: with `boot_partition=bootA` every power-on boots slot A.

## 1. If the mainline system is up (SSH with the project key, or the serial console)

```
fw_printenv boot_partition root_partition      # must print bootA / rootfsA; if not, do not use fw_setenv
fw_setenv boot_partition bootB
fw_setenv root_partition rootfsB
reboot
```
The image also does this by itself once: if Wi-Fi has no address 8 minutes after boot, and the
environment reads back as `bootA`, it sets the slot back to B and reboots. What it saw is in
`/mnt/UDISK/klipper-mainline/logs/debian_boot.log` (readable from the stock system). `fw_setenv` from
Debian had not been tested when this was written.

## 2. From the stock system (slot B), once it runs again

Try slot A again:
```
fw_setenv boot_partition bootA
fw_setenv root_partition rootfsA
reboot
```
Put the stock 1.1.6.4 firmware back into slot A (copy the two files from `backups/parts/` to `/mnt/UDISK` first):
```
dd if=/mnt/UDISK/bootA.img   of=/dev/by-name/bootA   bs=1M conv=fsync
dd if=/mnt/UDISK/rootfsA.img of=/dev/by-name/rootfsA bs=1M conv=fsync
sync
```

## 3. Serial console and U-Boot (if the stock system does not come back by itself)

- Console: **uart0**, SoC pins **PB0 (TX) / PB1 (RX)**, **115200 8N1, 3.3 V** (`console=ttyS0,115200` in the
  env, uart0 at 0x02500000 in the vendor device tree). **The physical header or pads on the host
  board have not been located.** Look for an unpopulated 3- or 4-pin header or test pads labelled
  TX/RX/GND near the T113 module; do not connect the adapter's VCC pin.
- `bootdelay=0`, so the normal "Hit any key" window is closed. Not tested whether holding a key
  in the terminal while switching on still stops it. If a prompt (`=>`) can be reached:
```
setenv boot_partition bootB
setenv root_partition rootfsB
saveenv
reset
```
- Boot the stock slot once without saving anything:
```
setenv boot_partition bootB
run setargs_nand boot_normal
```
- To make the prompt reachable in future (from the stock system): `fw_setenv bootdelay 3`.
  Not done tonight: if the console RX line picks up noise with nothing attached, a non-zero
  delay can stop the boot at the prompt.

## 4. FEL (USB recovery mode of the SoC)

- The T113 enters FEL from its boot ROM when it finds no valid boot0, or when a FEL/BOOT key is
  held at power-on. **Whether this board has such a key or pads is not known.** On Allwinner BSP
  bootloaders, holding the `2` key in the serial terminal while powering on usually makes boot0
  jump to FEL ("efex"); the stock U-Boot contains the `efex` code path, but this was not tried.
- USB: the device then appears as `1f3a:efe8` on the board's USB device (OTG) port.
  Check with `sunxi-fel version` (sunxi-tools) or in Creality's tool.
- The route Creality supports is their firmware recovery tool with an official image:
  https://wiki.creality.com/en/k2-flagship-series/k2-plus/firmware-flashing
  It rewrites the whole firmware (both slots). Expect printer settings to be reset; UDISK content
  may or may not survive, so treat it as lost.
- `sunxi-fel` itself cannot write the eMMC. Restoring the raw backup that way needs a U-Boot
  started over FEL that exposes the eMMC as a USB disk (`ums 0 mmc 2`) and then, on the PC:
```
dd if=backups/emmc_system_no_udisk.img of=/dev/sdX bs=1M conv=fsync status=progress
```
  (`/dev/sdX` = the eMMC as seen by the PC; the image covers byte 0 up to the start of UDISK and
  leaves UDISK alone.) No FEL-bootable U-Boot for this board has been built or tested.

## 5. Whole-flash restore from a running stock system

Not possible for the partitions the running system uses (`bootB`, `rootfsB`, `rootfs_data`). Slot A and
the two environment variables can be restored from stock with the commands in section 2.

## 6. MCU firmware (not touched by the OS flash)

Both MCUs keep the mainline Klipper firmware behind Creality's bootloader. Going back to the stock
MCU firmware is described in `backups/BOOTLOADER.md` and `/mnt/UDISK/klipper-mainline/restore_stock.sh`.

## 7. State as left on 2026-11-11 23:05

- 22:28-22:37 slot A written and read back: `bootA` sha256 `b7d55009...`, `rootfsA` sha256 `24c0ed75...`. Slot B not written.
- 22:39 `fw_setenv boot_partition bootA`, `fw_setenv root_partition rootfsA` (read back OK from stock). `bootcmd` unchanged.
- 22:40:38 `reboot` from the stock system. The printer left the network about 10 s later.
- Until 23:05: no SSH server from the printer anywhere on the LAN, no ARP entry for a new device, nothing at the old address. The stock system did not return, so the image's self-revert (after 8 minutes without Wi-Fi) either never ran or did not take effect.
- Not known: whether the kernel started at all. Nothing was observed on the screen or the serial console (nobody was at the printer).
- Heaters were off and the bed was at 49 C before the reboot. Both MCUs still carry the mainline Klipper firmware; with no host talking to them the heaters stay off.

First things to look at in the morning:
1. Is the sys LED (PG6) blinking in a heartbeat pattern? Then the mainline kernel is running and only the network is missing.
2. Power cycle once and wait 10 minutes: the self-revert gets another chance. If the stock system comes back, read `/mnt/UDISK/klipper-mainline/logs/debian_boot.log`.
3. Otherwise section 3 (serial console) or section 4 (FEL).

## 8. Official recovery found (Creality wiki, read 2026-11-11 23:25)

https://wiki.creality.com/en/k2-flagship-series/k2-plus/firmware-flashing answers section 4:

- The host board has a **FEL button and an RST button**, and a **Micro USB** port. The board cover
  must come off (power off first); the wiki suggests unscrewing the board to reach the port, and
  warns to realign the FPC cable when putting it back.
- Programming mode: hold FEL, press RST for 1 s, release FEL. Windows Device Manager then shows
  `USB Device(VID_1f3a_PID_efe8)`.
- Tool: PhoenixSuit (Allwinner) with Creality's USB driver. Files (sizes from the server):
  - `PhoenixSuit_EN.msi`, 15,291,392 bytes
  - `usbdriver_v1.0.0.3.zip`, 199,977 bytes
  - `t113_i_linux_cr0cn240110c10_uart0_v1.1.2.6.img`, 279,796,736 bytes (board id matches this printer)
  all under `https://wiki.creality.com/products/fully-enclosed/k2plus/k2plus%E7%BA%BF%E5%88%B7/`.
- PhoenixSuit asks whether to erase user data: **YES** wipes it, **NO** keeps it. Choose NO to keep
  UDISK (mainline Klipper install, logs, `debian_boot.log`). Not verified what exactly NO keeps.
- It rewrites the firmware as 1.1.2.6 (older than the 1.1.7.0 that ran here); update by OTA afterwards.
- Expect the stock `mcu_update` to be active again after this: at its first boot the stock system
  will reflash both MCUs with Creality's firmware through Creality's bootloader (normal stock behaviour).

## 9. FEL tools built on 2026-11-12 (no Creality driver needed)

Creality's PhoenixSuit driver does not load on this PC (Memory Integrity). Instead the FEL device is passed to WSL
with usbipd (`usbipd bind --busid 2-7 --force` once, as admin; `usbipd attach --wsl --busid 2-7 --auto-attach`),
and the open-source `sunxi-fel` talks to it. The board answers as `soc=00001859(R528)`.

- Mainline U-Boot SPL with Creality's DRAM values (`~/k2rescue/u-boot` in WSL, config `~/k2rescue/k2spl.config`)
  initialises the 512 MB DDR3 and returns to FEL. It must stay at 24 KB (a 32 KB SPL hangs before it runs) and
  is built at 408 MHz.
- `k2spl_full_w0.bin` (dry run) / `k2spl_full_w1.bin` (write): restore both U-Boot environment copies from
  `parts/env.img` (env-redund gets the same data with its flag byte 38), only after checking the GPT entries
  by name and LBA; status in SRAM at 0x27f00, read with `/root/k2st.py`.
- `C:\Users\<user>\.k2\k2auto.py`: waits for FEL, runs dry run -> write -> verify -> watchdog reset
  (`sunxi-fel writel 0x020500b4 0x16aa0001; sunxi-fel writel 0x020500b8 0x16aa0001`) and reports by ntfy.
