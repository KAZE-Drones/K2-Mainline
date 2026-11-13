# K2 Plus mainline host image: what was built (2026-11-11)

Built on the PC only. **Nothing was flashed and the printer was not contacted.**
Everything here is untested on the real board; section 4 says exactly what was and was not checked.

## 1. Files

| File | What | sha256 |
|---|---|---|
| `bootA_mainline.img` | Android boot image for `bootA` (mmcblk0p4), 16,777,216 bytes (zero padded to the partition size) | `b7d55009cc1b516429e7bd1296e27fc514dbd0614851068139ade63eee05a152` |
| `rootfsA_mainline.ext4` | ext4 for `rootfsA` (mmcblk0p6), 314,572,800 bytes = exactly 300 MiB, 205 MiB used | `5f6d4e7ea03939ff36c0bcf139f4ae47b6f94d0a042cc12363972e8b5a227f19` |
| `sun8i-t113i-creality-k2.dts` / `.dtb` | mainline device tree (source / as built, 19,802 bytes) | dtb `54a00f107028745a2b516fea02b1b00aa58061d013acc3bd8f924660a7d8091f` |
| `kernel.config`, `kernel.config.fragment` | full config as built / what was added to `sunxi_defconfig` | |
| `rootfs_packages.txt` | the 174 Debian packages in the rootfs with versions | |
| `qemu_boot.log` | console log of the QEMU smoke test | |
| `build.sh`, `build_kernel.sh`, `build_rootfs.sh`, `qemu_test.sh`, `qemu_selftest.sh`, `Dockerfile.builder`, `rootfs_overlay/` | rebuild scripts and the files laid over Debian | |
| `parse_bootimg.py` | Android boot header parser / comparer | |
| `customize_image.sh` | puts your SSH key / Wi-Fi config into a copy of the rootfs image | |

Partition numbers were re-read from the GPT in `emmc_system_no_udisk.img`: bootA = p4, bootB = p5, rootfsA = p6, rootfsB = p7, env = p2, env-redund = p3, UDISK = p14.

### Kernel
- Linux **6.12.117** from kernel.org (tarball sha256 `74e99aa5…456613`, matches kernel.org `sha256sums.asc`), `sunxi_defconfig` + `kernel.config.fragment`, release string `6.12.117-k2`, gcc 14.2.0 (Debian cross), zImage 6,334,032 bytes, decompressed 15,655,152 bytes.
- `CONFIG_ARM_APPENDED_DTB=y`; the K2 DTB is appended to the zImage. The kernel therefore ignores whatever tree and bootargs the vendor U-Boot passes. The command line is in the DTS (`/chosen/bootargs`):
  `console=ttyS0,115200 earlycon=uart8250,mmio32,0x02500000 root=PARTLABEL=rootfsA rootfstype=ext4 rootwait rw clk_ignore_unused`
  Root is found by GPT name, so nothing depends on mmcblk numbering or on the U-Boot `root_partition` variable.
- Built in: sunxi MMC, ext4, 8250/DW UART, D1/T113 clocks + pinctrl, USB EHCI/OHCI/MUSB, watchdog, cgroups and the rest systemd needs. Modules (55): brcmfmac, cfg80211, uvcvideo, goodix_ts, USB serial/ACM, USB Ethernet (asix, r8152, cdc), vfat/exfat, zram.
- Also enabled, only so the same binary boots in QEMU: `ARCH_VIRT`, PL011, virtio-mmio/blk/net.

### Boot image
Header copied from stock `bootA` (compared with `parse_bootimg.py`): v2, page 2048, name `sun8i_arm`, kernel 0x40008000, ramdisk 0x41000000, second 0x40f00000, tags 0x40000100, dtb 0x41187a00, empty cmdline. Only kernel size, kernel hash and the `id` field differ.

**Correction to OS_EXTRACT.md section 4:** the stock boot images *do* contain a DTB section (59,915 bytes), byte-identical to `os_extract/vendor_d2a000.dtb`. The new image carries that same vendor DTB in its DTB section, so the vendor U-Boot is handed exactly what it gets from stock; the mainline kernel does not use it.

### Device tree
`sun8i-t113i-creality-k2.dts`, on mainline `sun8i-t113s.dtsi`. Every entry is marked `[V]` (read from the vendor DT or the bootloader blobs) or `[G]` (guess).
- Verified pins: uart0 PB0/PB1 (console), uart2 PC0/PC1, uart3 PB6/PB7, uart4 PB2/PB3, **uart5 PB4/PB5 (RS485 motor bus, `/dev/ttyS5`)**, eMMC PC2..PC7, SDIO PG0..PG5, Wi-Fi REG_ON PG15 / power PG16 / 32 kHz on PG11, touch on i2c3 PE16/PE17 with INT PE15 and reset PE14, USB0 VBUS PF3 (active low), LED PG6, bank G at 1.8 V, 512 MiB at 0x40000000.
- Verified from the bootloader: OP-TEE sits at 0x41900000..0x42000000; that range is reserved (the vendor U-Boot does this at run time in the vendor tree, which is discarded here).
- Mirrored from the vendor tree: `psci` (smc), arch timer `clock-frequency = 24 MHz` + `arm,cpu-registers-not-fw-configured`.
- Guessed: polarity of PG15/PG16, Goodix part (`goodix,gt911`), eMMC and SDIO limited to plain high speed (stock runs HS200 / SDR104), USB port 0 forced to host, DSP memory kept reserved.
- Display is **not** enabled. The TODO block in the DTS lists what it needs (ST7701 over bit-banged SPI with the sequence in `os_extract/st7701_init.txt`, TCON RGB666 on PD0..PD21, backlight PWM5/PF6 + PF0; 6.12 has no T113 PWM driver).

### Root filesystem
Debian **13.7 (trixie) armhf**, mmdebstrap `minbase`, systemd 257, Python 3.13.5.
- Login: root password is **locked**; `openssh-server` with keys only (`/etc/ssh/sshd_config.d/10-k2-keyonly.conf`); `/root/.ssh/authorized_keys` is a **placeholder with no key**. SSH host keys are not in the image; they are generated on first boot.
  **As shipped there is no way to log in, neither over SSH nor on the serial console.** Add your key first (section 3).
- Serial getty on ttyS0 (115200).
- Wi-Fi: `wpa_supplicant@wlan0` + systemd-networkd DHCP; `/etc/wpa_supplicant/wpa_supplicant-wlan0.conf` is a **placeholder without credentials**. Firmware in `/lib/firmware/brcm/`: `brcmfmac43456-sdio.bin` is the vendor `fw_bcm43456c5_ag.bin` (Debian ships no 43456 blob), NVRAM is this board's `nvram_ap6256.txt` as `brcmfmac43456-sdio.txt` and `.creality,k2-plus.txt`; Debian's 43455 firmware is also present.
- Any USB Ethernet adapter gets DHCP (bring-up path that does not need Wi-Fi).
- `/etc/fstab`: root by `PARTLABEL=rootfsA`, `PARTLABEL=UDISK` on `/mnt/UDISK` (`nofail`, not fsck'ed), tmpfs `/tmp`. Journal is kept in RAM.
- Klipper: python3-cffi, greenlet, jinja2, serial, markupsafe, numpy. `klipper-k2.service` (**disabled**) runs `/mnt/UDISK/klipper-mainline/klippy-glibc/klippy.py` with `/mnt/UDISK/debian/printer_data/config/printer.cfg` (since 2026-11-13; `/mnt/UDISK/klipper-mainline/config` is a link to it); change the config in `/etc/default/klipper-k2`. No gcc in the image: klippy relies on the prebuilt `chelper/c_helper.so` already on UDISK.
- `fw_printenv` / `fw_setenv` (libubootenv) with `/etc/fw_env.config` pointing at `env` / `env-redund`, for switching back to slot B.
- Kernel modules for 6.12.117-k2 in `/lib/modules`.

## 2. Rebuild

In WSL Ubuntu, with Docker:

```
bash backups/os_build/build.sh all      # or: kernel | rootfs | qemu
```

Work happens in `~/k2os`; results are copied back here and `SHA256SUMS` is rewritten. The container sees only `os_build/` and `os_extract/`. The `rootfs` step runs a privileged container and registers `qemu-arm` in binfmt_misc for the WSL VM (gone after `wsl --shutdown`). The Debian base is cached in `~/k2os/cache`; `REFRESH=1` re-downloads it. The kernel is built with a fixed timestamp; the ext4 image is not bit-for-bit reproducible (file times, Debian updates), so a rebuild gives a different rootfs hash.

## 3. Before flashing: add your key and Wi-Fi

```
bash customize_image.sh rootfsA_mainline.ext4 --key ~/.ssh/id_ed25519.pub --wpa my-wpa_supplicant-wlan0.conf
```

Writes `rootfsA_mainline.ext4.custom` (original untouched, new sha256 printed). Tested on a scratch copy with a throwaway key. Flash the `.custom` file in place of the original and use its hash below.

## 4. Verified / not verified

Checked on the PC:
- DTS compiles with dtc with no warnings; the DTB appended to the kernel inside `bootA_mainline.img` is byte-identical to the built DTB; the DTB section is byte-identical to the vendor DTB.
- Boot image header matches stock field by field (see above); image is exactly 16 MiB.
- Decompressed kernel ends at 0x40ef60f0, below the DTB load address and, including the relocated decompressor, below OP-TEE at 0x41900000 (the build fails if not).
- `e2fsck -fn` clean; 300 MiB exactly.
- `file`: kernel zImage is an ARM boot executable; python3, systemd, sshd, wpa_supplicant, fw_printenv are ELF 32-bit ARM EABI5 with `/lib/ld-linux-armhf.so.3`; `readelf -A`: ARMv7, VFPv3-D16, VFP argument passing (hard float).
- **QEMU smoke test** (`qemu-system-arm -M virt`, Cortex-A7 x2, 512 MB): the same zImage (without the appended K2 DTB) and a copy of the rootfs on a GPT disk with partitions named `rootfsA` and `UDISK`. Booted to multi-user, 21 of 21 self-checks passed: root by PARTLABEL, UDISK mount, locked root, no key, sshd password logins off, host keys generated, units enabled/disabled as intended, brcmfmac/uvcvideo/goodix modules load, Python imports, and `klipper-k2.service` started a stand-in `klippy.py`. **This is not a board test:** QEMU's `virt` machine shares no peripheral with the T113.

Not verified (needs the hardware):
- That the vendor U-Boot boots this image at all, and that the kernel comes up with the appended DTB.
- Every peripheral: UARTs including ttyS5, eMMC, USB, watchdog, touch.
- Second CPU core via PSCI. The vendor kernel uses its own method; if the boot hangs at `psci:` or only one core appears, remove the `psci` node.
- Wi-Fi: the vendor bcmdhd firmware blob under brcmfmac, and the PG15/PG16 polarity.
- `fw_setenv` from Debian against the vendor env (same geometry as stock; check `fw_printenv` output first).
- Mainline klippy at commit 29d4ec2 under Python 3.13 with the prebuilt `c_helper.so`.
- CPU voltage: the vendor tree drives vdd-cpu from PWM7. Nothing here touches it; `clk_ignore_unused` keeps the bootloader's state. There is no cpufreq.
- Display and backlight: not enabled. The screen will show whatever U-Boot left on it.

## 5. Proposed flash and slot switch (for review, NOT run)

Preconditions: no print running; stock system running from slot B; a 3.3 V serial adapter on the uart0 console is strongly advised (section 7).
This overwrites the old 1.1.6.4 firmware in slot A (copies exist in `backups/parts/bootA.img` and `rootfsA.img`). A later Creality OTA would write into slot A again.

On the PC (the host and the copy step are yours to choose):
```
scp bootA_mainline.img rootfsA_mainline.ext4 root@PRINTER_IP:/mnt/UDISK/
```
On the printer, stock system:
```
cd /mnt/UDISK
sha256sum bootA_mainline.img rootfsA_mainline.ext4          # must equal section 1 (or your .custom hash)
fw_printenv boot_partition root_partition                   # expect bootB / rootfsB
ls -l /dev/by-name/bootA /dev/by-name/rootfsA               # expect mmcblk0p4 / mmcblk0p6
grep -E 'mmcblk0p(4|6) ' /proc/mounts                       # must print nothing

dd if=bootA_mainline.img    of=/dev/by-name/bootA   bs=1M conv=fsync
dd if=rootfsA_mainline.ext4 of=/dev/by-name/rootfsA bs=1M conv=fsync
sync
dd if=/dev/by-name/bootA   bs=1M count=16  | sha256sum      # read back, compare
dd if=/dev/by-name/rootfsA bs=1M count=300 | sha256sum

fw_setenv boot_partition bootA
fw_setenv root_partition rootfsA
fw_printenv boot_partition root_partition
reboot
```
Only `boot_partition` matters to the mainline kernel; `root_partition` is set as well to keep the environment consistent. `fw_setenv` is assumed to exist on stock (its `/etc/fw_env.config` does); check with `which fw_setenv`. If busybox `dd` rejects `conv=fsync`, drop it and rely on `sync`.

## 6. Rollback

- From the mainline system (SSH or serial): `fw_setenv boot_partition bootB; fw_setenv root_partition rootfsB; reboot`. Slot B is never written by any step above.
- If slot A does not boot, or boots without network and without a key: there is **no path that works from the PC alone**. Options, none tested:
  1. U-Boot prompt on the serial console: `setenv boot_partition bootB; setenv root_partition rootfsB; saveenv; reset`. The env has `bootdelay=0`, so it is not known whether the prompt can be reached.
  2. FEL / Creality's USB recovery tool, or restoring `backups/emmc_system_no_udisk.img`.
- Ways to lower the risk before committing (suggestions, not run):
  - From stock, `fw_setenv bootdelay 3` and confirm on the serial console that autoboot can be interrupted. If it can, try the image once without changing the slot: `sunxi_flash read 43000000 bootA; bootm 43000000` at the U-Boot prompt. Because root is fixed in the kernel's own DTB, this boots slot A for one boot only; a power cycle returns to slot B.

## 7. Open risk: does the vendor U-Boot fall back to the other slot by itself?

**No automatic fallback was found. Treat a failed slot A boot as staying failed until someone switches the slot by hand.**

What was looked at (the 36 MiB before the first partition in `emmc_system_no_udisk.img`, and `env.txt`):
- Environment: `bootcmd=run setargs_nand boot_normal`, `boot_normal=sunxi_flash read 43000000 ${boot_partition};bootm 43000000`. No `bootcount`, `bootlimit`, `altbootcmd`, `upgrade_available`, and nothing that runs if `bootm` fails. The only update state is `swu_software`, `swu_param`, `swu_next` (swupdate) and `version` / `old_version`.
- U-Boot strings: none of `bootcount`, `bootlimit`, `altbootcmd`, `upgrade_available`, `boot_success` appear. `root_partition` appears with `root_partition is %s`, `mmcblk0p%d`, `set root to %s`: U-Boot only turns the name into a `root=` argument. `set-active-boot-slot` appears once (fastboot command name, no retry logic near it).
- boot0 (first stage) contains its own kernel-loading path: `switch_kernel_flag`, `switch_rootfs_flag`, `sunxi_switch_rootfs`, `rootfs@` / `rootfs_backup@`, `rtc[%d] value`, `boot image checksum error`, `Jump to Linux`. This looks like Allwinner's boot0 fast-boot with an RTC-flag slot switch. Whether it is active on this unit, and what sets those flags, is not known. It is not evidence of a fallback, but it is unexplained code on the boot path: if it is active, the checksum it checks and the slot it picks are not understood.
- A watchdog reset would run the same `bootcmd` with the same `boot_partition`, so it would not change slots either.

Also unknown: whether the vendor `bootm` or boot0 verifies anything about the boot image beyond the Android header (the `id` field differs from stock, as it must).

## 8. Changes on 2026-11-12 (after slot A failed to come up) and the FEL test path

Slot A booted once on 2026-11-11 22:40 and never reached the network; the cause is unknown (no console).
Rebuilt so the next test is safe and visible:

- **USB debug console:** the Micro USB (OTG) port is a USB device port now (`dr_mode = "peripheral"`, VBUS on PF3 no
  longer driven; before, the port was a host and drove 5 V into whatever was plugged in). The kernel's g_serial
  gadget runs on it as `1f3a:efe8` with no serial number, the same identity as FEL mode, so the PC's usbipd
  binding carries it to WSL as `/dev/ttyACM0`. Kernel messages go there from the moment the gadget is up, the
  log buffer from boot is replayed, and a root shell autologs on `ttyGS0` (bring-up only:
  `/etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf`). The internal hub that stock runs on
  port 0 (05e3:0610) is unavailable in this mode; the camera is on port 1 and unaffected.
- **Watchdog** (`&wdt`, reserved in the SoC dtsi) enabled for reboot; `panic=10`; `rootwait=40` (a missing eMMC now
  panics and reboots instead of waiting forever).
- **ramoops** at 0x5ff00000 (1 MiB): the kernel log survives a reset and can be read over FEL (`/root/k2ramoops.sh`).
- **Klipper service** uses `/mnt/UDISK/klipper-mainline/klippy-glibc` (c_helper.so built for Debian's glibc).
- **FEL test boot** (`/root/k2felboot.sh` in WSL): mainline SPL for DRAM init only, then the kernel with the FEL DTB
  variant (`sun8i-t113i-creality-k2-fel.dts`: no PSCI, nothing else differs) is written to 0x41000000 and started.
  Root is still `PARTLABEL=rootfsA` on the eMMC. No boot slot is changed: any reset comes back up in stock.
  CPU stays at 408 MHz in this path (the SPL is built with `CONFIG_SYS_CLK_FREQ=408000000` because in FEL mode
  nothing sets the CPU voltage for 1008 MHz).

Files: `bootA_mainline.img` sha256 `99e94687...` (vendor U-Boot path, same kernel, PSCI kept), `zImage-dtb-fel`
(FEL path). The customised rootfs (key + Wi-Fi + autologin) is in WSL `~/k2os/custom/base.ext4.custom`, not in
this folder because it holds the Wi-Fi password.

Order for the next test: stock back up -> copy `debian_boot.log` from UDISK if it exists -> dd the new rootfs to
`rootfsA` (no env change) -> FEL+RST -> `k2felboot.sh` and watch `/dev/ttyACM0`.

## 9. Bring-up on the printer, 2026-11-12 (slot A is the boot slot since 10:57)

Fixes found with the FEL test boot (all in the build files now):

| Symptom (console / ramoops) | Cause | Fix |
|---|---|---|
| `sunxi-mmc 4022000.mmc: error rounding clk to 400000: -22`, no root fs, `VFS: Unable to mount root fs` (the 2026-11-11 hang) | board DTS never set the 24 MHz crystal (`&dcxo`) | `&dcxo { clock-frequency = <24000000>; }` |
| `ttyS2` 3274 framing errors, `mcu: Timeout on connect` | APB1 (all UARTs) left at 24 MHz: 230400 baud is 7 % off | `&ccu` assigned-clocks: APB1 from PLL_PERIPH0 at 100 MHz (231481 baud, +0.5 %) |
| `Authentication refused: bad ownership or modes for directory /root` | overlay copied from NTFS, every mode 777 | `build_rootfs.sh` normalises overlay modes, `/root` 700 |
| `Dependency failed for mnt-UDISK.mount` (FEL path, 58 s userspace) | 15 s device timeout | fstab `x-systemd.device-timeout=90s` |
| cold power-on: motor boards found only in discovery round 3 of 3 | OS boots in 17 s, boards later | `klipper-k2.service.d/10-motor-boards.conf`: start at >= 30 s uptime; service enabled |
| no internal USB hub / no camera | stock `usb_host_5v.sh` pins never set | GPIO hogs: PF5 hub reset low, PG18 port power on, PF2 camera power on |

Port 0 / chamber camera (working since 2026-11-12 evening, boot image v7 `8ff92d45…`): USB port 0 is shared
between the Micro USB socket and the chamber camera. PG7 is the plug detect (0 = PC plugged), PF3 switches the
camera's VBUS (active low). Plain mainline OTG cannot be used: the host controller driver requests host mode
whenever ehci0/ohci0 probe, and the PHY then turned VBUS on into the connected PC (~4 min during a FEL test).
`kernel-patches/0001-phy-sun4i-usb-k2-vbus-follows-id.patch` adds the DT flag `k2,vbus-follows-id`: port 0 VBUS
follows only the id pin (PC plugged: VBUS off, peripheral mode; nothing plugged: VBUS on, host mode for the
camera), and host-mode requests from the HCD are ignored. `build_kernel.sh` applies every patch in
`kernel-patches/` and now fails when `make` fails (the first patch build silently packed the old zImage with the
new DTB). Verified at boot without the PC: "id low (nothing attached): VBUS on", camera found. Not verified: VBUS
switching off when a PC is plugged in again (the Micro USB is hard to reach and stays unplugged; FEL work needs
it plugged back in).

Installed live on the printer (not yet in `build_rootfs.sh`; the scripts in `bringup/` redo it):
- apt lists and cache on UDISK (`/etc/apt/apt.conf.d/99k2-udisk`); root fs has ~16 MB free.
- Debian packages: gpiod, v4l-utils, sudo, nginx-light, ustreamer, python3-{tornado,serial-asyncio,pil,distro,
  libnacl,paho-mqtt,zeroconf,dbus-fast,ldap3,periphery,venv,pip}, curl, unzip.
- Moonraker (git master) in `/mnt/UDISK/debian/moonraker`, venv `/mnt/UDISK/debian/moonraker-env`
  (system site packages + streaming-form-data from piwheels, inotify-simple, preprocess-cancellation,
  importlib_metadata, apprise), data dir `/mnt/UDISK/debian/printer_data` (config -> klippy's config dir,
  gcodes -> the existing gcodes dir), `moonraker.service`, port 7125, klippy socket `/tmp/klippy_uds`.
  `bringup/k2_moonraker_setup.sh`.
- Mainsail (latest release zip) in `/mnt/UDISK/debian/mainsail`, nginx on port 80. Cameras via the template
  `k2-cam@.service` (ustreamer, MJPEG passthrough 1280x720 @ 15, device by `/dev/v4l/by-id` path, settings in
  `/etc/default/k2-cam-<name>`): `k2-cam@nozzle` :8080 at `/webcam/`, `k2-cam@chamber` :8081 at `/webcam2/`;
  Moonraker `[webcam nozzle]` and `[webcam chamber]`. `bringup/k2_mainsail_setup.sh` (copy the whole `bringup/`
  folder; it installs the unit files from there) and `bringup/k2_moonraker_setup.sh`.
- klippy patches (`printer_patches/`): `k2_mcu_blwait.py` (wait out Creality's 15 s MCU bootloader window after
  any MCU reset) and `k2_mcu_autorestart.py` (an MCU still shut down when klippy starts gets one automated
  FIRMWARE_RESTART; tested with M112 + klippy restart: ready in 35 s, 5/5 boards).
- SSH: user `k2` (key only, passwordless sudo), `PermitRootLogin no`. The USB console still autologs root
  (physical access only; bring-up aid).
- PC side (`~/.k2`): `config.json` points at the printer (`moonraker_urls`, `snapshot_url`, `klippy_uds`,
  `ssh_user` k2; stock settings kept in `config.stock.json`); `k2_watch.py`, `guard.py` (Obico ML) and `mk.py`
  use it.
