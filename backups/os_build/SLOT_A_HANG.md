# Why slot A did not come up (2026-11-11 22:40 flash), evidence read 2026-11-12

Read from the stock system (slot B) after the env restore on 2026-11-12 10:28.

## What was on slot A
- `bootA` on the eMMC: sha256 `b7d55009cc1b...` = the first mainline image (not the rebuilt one in this folder).
- Its kernel command line (from the appended DTB):
  `console=ttyS0,115200 earlycon=uart8250,mmio32,0x02500000 root=PARTLABEL=rootfsA rootfstype=ext4 rootwait rw clk_ignore_unused`
  No `panic=`, no `rootwait` timeout, no ramoops node, no USB gadget console.

## What the eMMC shows
`slotA_rootfs_superblock.bin` (ext4 superblock of `rootfsA`, read with `dd` from stock):

| Field | Value |
|---|---|
| label | rootfsA |
| last mount time | never (0) |
| mount count | 0 |
| last write | 2026-11-11 22:31:46 CST (image write, before the reboot) |
| state | clean |

No kernel ever mounted slot A's root filesystem.

## Logs that do not exist
- `debian_boot.log`: not on UDISK. The Debian failsafe/self-check runs from rootfsA, which was never mounted,
  so it never ran. This is also why the "revert to slot B after 8 minutes" never happened.
- ramoops: none. The image on slot A had no ramoops region, the stock kernel has no pstore, and DRAM has been
  re-initialised by boot0/SPL several times since.

## Conclusion
The hang is before userspace: the kernel either did not start or died early under the vendor U-Boot hand-off,
or it started and waited forever for `PARTLABEL=rootfsA` (`rootwait` without a timeout, no `panic=` to reboot).
The screen showing the frozen Creality logo says nothing either way (vendor U-Boot draws it; mainline has no
display driver yet). Without a console these cannot be told apart.

## How the rebuilt image answers it (FEL test boot only, no slot change)
`zImage-dtb-fel` has `rootwait=40 panic=10`, ramoops at 0x5ff00000 and the g_serial console on the micro-USB
(`/dev/ttyACM0` in WSL via usbipd). Boot it from RAM with `/root/k2felboot.sh`:
- console shows "Waiting for root device" then a panic -> eMMC/partition problem in Linux;
- console shows nothing -> kernel/early boot problem (check ramoops with `/root/k2ramoops.sh`);
- it boots in FEL but not from the slot -> the vendor U-Boot hand-off is the problem.
