# K2 Plus built-in LCD under mainline DRM (2026-11-12)

Prepared offline. **Nothing was run on the printer; nothing here is tested on hardware.**
Verified on the PC: the kernel and both DTBs build with no warnings, every new config option is in the
built `.config`, the built DTBs contain the nodes below. Everything else is marked [V] (read from a vendor
tree or the stock kernel) or [G] (guess), as in the DTS.

## 1. What the vendor trees say

Sources: U-Boot's own FDT (WSL `~/k2os/uboot_fdt.dts`), the vendor kernel DT (`os_extract/vendor_d2a000.dtb`
= WSL `~/k2os/vendor.dts`), and the stock 5.4 kernel image (`os_extract/bootB_Image`, disassembled).

### Panel identity
- U-Boot's FDT carries **four** panel nodes; U-Boot reads the panel ID over SPI (`st7701_spi_read_data`) and
  picks one by `lcd_id_*`:

  | U-Boot node | `lcd_driver_name` | `lcd_ic` | `lcd_id_1/2/3` |
  |---|---|---|---|
  | `lcd0@5461000` | `st7701_9bit_spi_tjc_480_800` | st7701 | 0x54 0x01 0x01 |
  | `lcd0_1@5462000` | `st7701_9bit_spi_tjc_lc_480_800` | st7701 | 0x54 0x01 0x02 |
  | `lcd0_2@5464000` | `gc9503cv_ue_480_800` | gc9503cv | 0x95 0x04 |
  | `lcd0_3@5461000` | `st7701_9bit_spi_dc_480_800` | st7701 | 0xdc 0x43 0x48 |

- The stock cmdline of this unit has `lcm_id=gc9503cv_ue_480_800` (given to me, not re-read here) -> this unit
  has the **GalaxyCore GC9503CV** panel, node `lcd0_2`. The vendor kernel DT only has `lcd0@5461000` (the ST7701
  "tjc" values); the stock kernel contains drivers for all four names and picks one from `lcm_id`.
- `os_extract/st7701_init.txt` has the three ST7701 sequences only. **The GC9503CV sequence was missing; it is
  traced in section 3 below.**

### Timings (all variants: 480 x 800, 56 x 93 mm, dclk 25 MHz, `lcd_if` 0 = parallel RGB, `lcd_hv_if` 0)

| | gc9503cv (`lcd0_2`, used) | st7701 (`lcd0`, `lcd0_1`, `lcd0_3`) |
|---|---|---|
| `lcd_ht` / `lcd_hbp` / `lcd_hspw` | 540 / 20 / 20 | 510 / 20 / 10 |
| `lcd_vt` / `lcd_vbp` / `lcd_vspw` | 860 / 20 / 20 | 844 / 24 / 4 |
| DRM h: front / back / sync | 40 / 0 / 20 | 10 / 10 / 10 |
| DRM v: front / back / sync | 40 / 0 / 20 | 20 / 20 / 4 |
| refresh | 53.8 Hz | 58.1 Hz |

Allwinner `lcd_hbp` includes the sync pulse (BSP and mainline both write `hbp - 1` into TCON0_BASIC1, mainline
computes it as `htotal - hsync_start`), so DRM back porch = `lcd_hbp - lcd_hspw` and front porch =
`lcd_ht - lcd_x - lcd_hbp`. Same vertically (`lcd_vt` is written x2 by both).

Other properties, identical in all four nodes: `lcd_frm` 1 (dither to 18 bit), `lcd_io_phase` 0,
`lcd_hv_clk_phase` 2, `lcd_hv_sync_polarity` 0, `lcd_gamma_en`/`lcd_cmap_en`/`lcd_bright_curve_en` 0,
`lcd_backlight` 255, `lcd_pwm_used` 1, `lcd_pwm_ch` 5, `lcd_pwm_freq` 10000, `lcd_pwm_pol` 1. No `lcd_power*`
entries (panel supply is not switched by the SoC).

### Pins and GPIOs
| What | Pin | Source |
|---|---|---|
| RGB666 data, CLK, DE, HSYNC, VSYNC | PD0..PD21, function lcd0 (mux 2), 30 mA, no pull | U-Boot `rgb18@0` (drive 2), kernel DT `rgb18@0` (drive-strength 0x1e) |
| backlight enable `lcd_bl_en` | PF0, active high | both trees |
| backlight PWM | PWM5 on PF6 (function pwm5), 10 kHz, active high | `lcd_pwm_*`, pinctrl `pwm5@0` |
| `lcd_gpio_0` panel reset | PE13 | |
| `lcd_gpio_1` SPI SCK | PB11 | |
| `lcd_gpio_2` SPI SDA | PB10 | |
| `lcd_gpio_3` SPI CS (active low) | PB12 | |
| `lcd_gpio_4` | PB9: **driven low** by the gc9503cv power-on code (purpose unknown; the ST7701 code does not touch it) | stock kernel |

Bank F (PF0, PF6) runs at 1.8 V [V, vendor pinctrl supplies]. Boot logo: `disp_reserve=1536000,0x5c91f000` =
480 x 800 x 4 bytes (still reserved in the DTS).

## 2. What the DTS and kernel now do

`sun8i-t113i-creality-k2.dts` (additions only; the old TODO comment is left as it was):
- `backlight` (`gpio-backlight`, PF0) and `panel` (`"creality,k2-plus-lcd", "panel-dpi"`, panel-simple driver)
  with the gc9503cv timings above, `hsync/vsync-active = 0`, `de-active = 1`, `pixelclk-active = 0`,
  `width-mm 56`, `height-mm 93`, `power-supply = vcc-3v3`, linked to `tcon_lcd0` output port 1 **endpoint 0**
  (sun4i-tcon looks the panel up there; endpoint 1 is the DSI link).
- `&de` okay; `&mixer1` and `&tcon_tv0` disabled (only CRTC: mixer0 -> TCON TOP -> TCON LCD0).
- `&tcon_lcd0`: pinctrl `lcd_rgb666_pins` (PD0..PD21), overridden to 30 mA, bias off.
- `&pio` hog `lcd-backlight-pwm`: PF6 output high (100 % duty; there is no D1/T113 PWM driver in 6.12).
- **Not claimed on purpose:** PE13 (panel reset) and PB9..PB12 (SPI). Linux has no init sequence for the panel,
  so it must never pulse reset. The pins stay exactly as U-Boot left them and remain usable from userspace
  (section 6, step 6).
- The FEL variant DTB includes all of this (checked in the built `zImage-dtb-fel`).

How it is expected to come up: the TCON probe defers until the panel is registered, the panel defers until
the backlight is registered, then sun4i-drm binds (mixer0, tcon-top, tcon-lcd0). sun4i-tcon resets the TCON at
bind, so the panel loses its pixel clock for a moment; fbdev emulation then sets 480x800 and fbcon draws tty1.
The panel controller keeps the init U-Boot sent, as long as nobody resets or unpowers it.

`kernel.config.fragment` (appended): `DRM`, `DRM_SUN4I`, `DRM_SUN8I_MIXER`, `DRM_SUN8I_TCON_TOP`,
`SUN8I_DE2_CCU`, `DRM_PANEL_SIMPLE`, `DRM_FBDEV_EMULATION`, `FB_DEVICE`, `FRAMEBUFFER_CONSOLE`,
`BACKLIGHT_CLASS_DEVICE`, `BACKLIGHT_GPIO`, `CMA`, `DMA_CMA` (all `=y`). The new ones are FBDEV_EMULATION,
FB_DEVICE, FRAMEBUFFER_CONSOLE and BACKLIGHT_GPIO; the rest were already on via `sunxi_defconfig` and are now
pinned. CMA stays 16 MiB (enough for a few 1.5 MiB 480x800x32 buffers). All built in, so the FEL test needs no
new modules (vermagic is unchanged, `6.12.117-k2 SMP preempt mod_unload ARMv7 p2v8`, no MODVERSIONS).

Build (2026-11-12 14:50, `build.sh kernel`): no warnings, no `CONFIG NOT APPLIED`.

| Output | Value |
|---|---|
| `zImage-dtb-fel` sha256 | `4cb7a9aff8b0fc49725fecf3cbf0655fe216054171c2ce453002eebc4ee260fe` |
| `bootA_mainline.img` sha256 | `1a5b6fc7e98c137dea8c24807ddfc6f364979fec3fb90fba8064fec39a526b26` |
| `sun8i-t113i-creality-k2.dtb` sha256 | `6fd36799aace3d3a231973a5e8452a8410643c28d1b89abb51bf90d47ae7e060` (21,922 bytes) |
| Image / zImage | 16,708,752 / 6,450,848 bytes; Image ends at 0x40ff7490 |

The decompressed Image grew by 1 MiB (ARM 1 MiB section alignment; the added fbdev/fbcon/font/backlight
objects are about 0.1 MB). Headroom is now
1.6 MB to the DTB load address 0x41187a00 and 1.9 MB to OP-TEE; `build_kernel.sh` still checks both.
**`bootA_mainline.img` in this folder is now this display build, not the flashed v5 image (`ba6b34ff…`).**
Do not flash it before the FEL test passes.

## 3. GC9503CV init sequence (traced from the stock kernel)

Method as for `st7701_init.txt`: the `gc9503cv_ue_480_800` panel struct in `bootB_Image` (name at
0xc0c1d464) points to `cfg_open_flow` 0xc03fa7d8, which runs `power_on` 0xc03f9124 (0 ms), `gc9503cv_spi_init`
0xc03f97fc (then 200 ms), TCON enable (then 150 ms), backlight on. `gc9503cv_spi_init` is straight-line code:
every write passes an immediate constant to `write_cmd` 0xc03f9230 or `write_data` 0xc03f9398, delays go to
a ms helper 0xc03f9114. 38 commands + 449 data = **487 SPI words, all resolved**, no loops or branches.

- `power_on` ("gc9503cv power on."): PE13 1, 50 ms, 0, 50 ms, 1, 150 ms; then PE13/PB11/PB10/PB12 output high,
  **PB9 output low**; LCD data pins on.
- `gc9503cv_spi_init`: PB12, PB11, PB10 output high, 5 ms, then the list below.
- Word format (both write routines): CS (PB12) high then low at the start of each word and left low; then 9
  bits MSB first, first bit 0 = command / 1 = data; for each bit SCK (PB11) low, SDA (PB10) set, SCK high
  (latched on the rising edge), ~2 us steps; SCK low at the end.
- Close flow (for reference): backlight off, TCON off, then 100 ms and a power-off sequence
  (0xc03f94a8, "gc9503cv power off.": page F0, 28 display off, 10 sleep in, analog power-down writes).

```
[gc9503cv_ue_480_800]  (487 SPI words; delays are the driver's own)
delay 5 ms
3A: 60
F0: 55 AA 52 08 00
F6: 5A 87
C9: 10
CD: 25
F8: 8A
AC: 45
A0: DD
A7: 47
86: 99 A3 A3 51
F8: 8A
87: 04 03 66
FA: 08 08 00 04
A3: 6E
FD: 28 3C 00
9A: 7D
9B: 52
82: 30 30
B0: 00 0E 0E 14 04
B1: 10
7A: 0F 13
7B: 0F 13
69: 14 22 14 22 44 22 08
6D: 1E 00 09 0F 01 1F 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1E 1F 08 10 0A 00 1E
60: 18 08 68 68 18 08 68 68
63: 18 07 68 68 18 07 68 68
64: 18 07 03 21 03 03 18 06 03 22 03 03 68 68 68 68
67: 18 05 03 23 03 03 18 04 03 24 03 03 68 68 68 68
6B: 03
F0: 55 AA 52 08 00
D1: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
D2: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
D3: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
D4: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
D5: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
D6: 00 00 00 01 00 04 00 15 00 22 00 3C 00 50 00 70 00 88 00 DA 01 22 01 90 01 E5 01 E7 02 37 02 87 02 BB 03 08 03 3D 03 80 03 C5 03 D0 03 E0 03 EA 03 FA 03 FF
11:
delay 120 ms
29:
delay 20 ms
```
`3A: 60` selects 18-bit pixels, consistent with the RGB666 wiring.

## 4. Open questions

1. **Panel identity** rests on the `lcm_id` value; it was not re-read in this session. Step A2 below settles it
   from the TCON registers U-Boot programmed (no stock boot needed).
2. **Does the panel keep its init** (a) across the TCON reset when sun4i-drm binds, (b) across DPMS off/on
   (TCON stopped; this is what KlipperScreen blanking does), (c) across an SoC reset into FEL (PE13 floats while
   the SoC is in reset; whether the panel's RESX has a pull-up is unknown). No power is cut in any of these.
   After a power cycle the panel is uninitialised and only U-Boot (or step B6) can fix that.
3. **DCLK edge** (`pixelclk-active = 0` -> DCLK invert, TCON0_IO_POL bit 26) is my reading of
   `lcd_hv_clk_phase = 2` ("180 degrees"); the BSP code was not traced. **Sync polarity**: `lcd_hv_sync_polarity
   = 0` taken as both active low (no invert bits). Step A2 reads what U-Boot actually set.
4. **Clocks:** PLL_VIDEO0 is a candidate parent for both the DE (mixer0 asks for 297 MHz) and TCON LCD0 (25 MHz);
   the TCON may retune PLL_VIDEO0-4x to 600 MHz after the mixer set it, leaving the DE at a lower rate (still
   above the 25 MHz pixel rate). Check `clk_summary` (B4). Fix if needed with `assigned-clocks` or a small
   driver change.
5. **Orientation:** the panel is native 480 x 800 portrait (stock fb0 is 480 x 1600 virtual). How it is mounted
   is not known here; no `rotation` property is set. Look at the fbcon text in B2.
6. **Brightness:** on/off only (gpio-backlight) with PF6 forced high = full brightness. Dimming needs a
   backport of the D1/T113 PWM driver (not in 6.12).
7. **No Linux panel driver** for GC9503CV (6.12 has none; its ST7701 driver is DSI only). Section 3 is the data
   a small SPI panel driver (or a userspace init, B6) would need. PB9's role is unknown.
8. Expected harmless runtime warnings from panel-simple with the generic `panel-dpi` binding:
   `Specify missing bus_format` and `Expected bpc in {6,8} but got: 0` (no FRM dithering as a result;
   the vendor enables it, `lcd_frm = 1`; possible slight banding).
9. The `bootlogo@5c91f000` reservation (1.5 MB) is kept as asked; it can go once DRM owns the display.

## 5. Not changed / not done
OS_BUILD.md is not updated (its section 1 hashes are stale now: `bootA_mainline.img`, the DTB and
`kernel.config` were rewritten by `build.sh kernel`). No rootfs change, nothing installed, printer not contacted.

## 6. Test plan (FEL test boot)

Preconditions: no print running; the printer was booted normally (vendor U-Boot -> panel initialised and
showing the logo) and has **not been power-cycled** since. Python 3 with `python3-periphery` and `gpiod` are
already on the printer (OS_BUILD.md section 9).

### A. Before: read what U-Boot programmed (on the running slot-A mainline system, read-only)
A1. `gpioinfo gpiochip0 | grep -E "line +(41|42|43|44|141|160|166):"` (PB9..PB12, PE13, PF0, PF6): all unused,
    PE13 should show `output`. **Do not run `gpioget` on these lines**: it turns them into inputs and PE13 would
    float (panel reset).

A2. Register dump (MMIO reads of the TCON, the CCU and the PIO; nothing claims them on the current kernel):
```
python3 - <<'EOF'
from periphery import MMIO
t = MMIO(0x05461000, 0x100)
for o in (0x00, 0x10, 0x40, 0x44, 0x48, 0x4c, 0x50, 0x54, 0x58, 0x88, 0x8c):
    print("TCON+%03x = %08x" % (o, t.read32(o)))
c = MMIO(0x02001000, 0x1000)
print("PLL_VIDEO0 %08x  TCON_LCD0_CLK %08x  DE_CLK %08x" % (c.read32(0x040), c.read32(0xb60), c.read32(0x600)))
p = MMIO(0x02000000, 0x200)
print("PB_DAT %08x  PE_DAT %08x  PF_DAT %08x  PD_CFG0..2 %08x %08x %08x" % (p.read32(0x40), p.read32(0xd0),
      p.read32(0x100), p.read32(0x90), p.read32(0x94), p.read32(0x98)))
EOF
```
    Expected for gc9503cv: `+048 = 01df031f`, `+04c = 021b0013`, `+050 = 06b80013`, `+054 = 00130013`.
    ST7701 values instead would be `+04c = 01fd0013`, `+050 = 06980017`, `+054 = 00090003` -> then put the ST7701
    timings (comment in the panel node) into the DTS. `+088` (IO_POL): bit 24 VSYNC invert, 25 HSYNC invert,
    26 DCLK invert, 27 DE invert, bits 28..30 DCLK phase select. Keep `pixelclk-active = 0` if bit 26 is set or
    bits 28..30 = 2; if bits 24..30 are all 0 use `pixelclk-active = 1`. If bit 24/25 is set, the matching
    `*sync-active` must be 1. `+044` low 7 bits = DCLK divider. PE_DAT bit 13 should be 1 (reset released).

### B. FEL boot
B1. Enter FEL with the usual warm path (FEL + RST, or the RTC flag), keep the printer powered. In WSL check
    `sha256sum ~/k2os/out/zImage-dtb-fel` = `4cb7a9af…60fe`, then `/root/k2felboot.sh` as before. Console on
    `/dev/ttyACM0`, root shell on ttyGS0.

B2. Look at the screen, then the log:
```
dmesg | grep -i -E "drm|tcon|mixer|panel|backlight|fb0|goodix|deferred"
```
    Good: `sun4i-drm display-engine: bound 5100000.mixer`, `... bound 5460000.tcon-top`,
    `... bound 5461000.lcd-controller`, `[drm] Initialized sun4i-drm ... on minor 0`,
    `fb0: sun4i-drmdrmfb frame buffer device`; the two panel-simple warnings of 4.8 are expected.
    Bad: `No panel or bridge found... RGB output disabled`, `Couldn't find matching engine`, `failed to bind`,
    anything still in `/sys/kernel/debug/devices_deferred` (`mount -t debugfs none /sys/kernel/debug` first).
    On the panel: fbcon text (the tty1 login prompt), white on black. Note which way it reads (4.5).

B3. Nodes:
```
ls -l /dev/dri/ /dev/fb0
cat /sys/class/drm/card0-Unknown-1/status /sys/class/drm/card0-Unknown-1/modes  # connected / 480x800
# (sun4i-rgb registers the panel connector as type "Unknown"; Xorg's modesetting calls it None-1)
cat /sys/class/graphics/fb0/name /sys/class/graphics/fb0/virtual_size /sys/class/graphics/fb0/bits_per_pixel
cat /sys/class/backlight/backlight/bl_power /sys/class/backlight/backlight/brightness   # 0 / 1
gpioinfo gpiochip0 | grep -E "line +(141|160|166):"   # PF0 "backlight" output, PF6 hog, PE13 unused
```

B4. Clocks and the TCON as mainline programmed it: `grep -E "pll-video0|tcon-lcd0|tcon-pixel|de |mixer0"
    /sys/kernel/debug/clk/clk_summary` (tcon-pixel-clock should be 25000000), then rerun A2 and compare
    `+048..+054` and `+088` with the U-Boot values.

B5. Pixels and blanking:
```
echo 0 > /sys/class/vtconsole/vtcon1/bind           # detach fbcon so it does not redraw
python3 - <<'EOF'
import time
W, H = 480, 800
def fill(bgrx):
    with open("/dev/fb0", "wb") as f: f.write(bytes(bgrx) * (W * H))
for name, px in (("red", (0, 0, 255, 0)), ("green", (0, 255, 0, 0)), ("blue", (255, 0, 0, 0)), ("white", (255, 255, 255, 0))):
    print(name); fill(px); time.sleep(3)
rows = b"".join(bytes(((x * 255) // (W - 1),) * 3 + (0,)) for x in range(W))   # grey ramp left->right
with open("/dev/fb0", "wb") as f: f.write(rows * H)
EOF
echo 1 > /sys/class/graphics/fb0/blank; sleep 3; echo 0 > /sys/class/graphics/fb0/blank   # DPMS off/on (4.2b)
echo 1 > /sys/class/vtconsole/vtcon1/bind
```
    Check: correct colours (red shows red), ramp smooth and not shifted or sparkling (edge, 4.3), backlight goes
    off and on with the blank, and the picture comes back after unblank. Optional with `apt install libdrm-tests`
    (small): `modetest -M sun4i-drm -c` and `modetest -M sun4i-drm -s <connector>:480x800` for a test pattern.

B6. Only if B2/B3 look right but the panel stays white, black or frozen (panel lost its init, 4.2):
    re-send the section 3 sequence from userspace. Save the fenced block of section 3 as `/root/gc9503cv.txt`, then
```
python3 - /root/gc9503cv.txt <<'EOF'
import sys, time
from periphery import GPIO
L = lambda bank, pin: bank * 32 + pin                    # /dev/gpiochip0 line numbers
rst = GPIO("/dev/gpiochip0", L(4, 13), "high")           # PE13 lcd_gpio_0, reset
sck = GPIO("/dev/gpiochip0", L(1, 11), "high")           # PB11 lcd_gpio_1
sda = GPIO("/dev/gpiochip0", L(1, 10), "high")           # PB10 lcd_gpio_2
cs = GPIO("/dev/gpiochip0", L(1, 12), "high")            # PB12 lcd_gpio_3
io4 = GPIO("/dev/gpiochip0", L(1, 9), "low")             # PB9 lcd_gpio_4, stock drives it low
def word(dc, b):
    cs.write(True); cs.write(False)
    for bit in [dc] + [(b >> i) & 1 for i in range(7, -1, -1)]:
        sck.write(False); sda.write(bool(bit)); sck.write(True)
    sck.write(False)
for v, d in ((1, .05), (0, .05), (1, .15)):              # stock power_on reset pulse
    rst.write(bool(v)); time.sleep(d)
for line in open(sys.argv[1]):
    line = line.strip()
    if line.startswith("delay"):
        time.sleep(int(line.split()[1]) / 1000)
    elif line[:2] and line[2:3] == ":":
        word(0, int(line[:2], 16))
        for x in line[3:].split():
            word(1, int(x, 16))
cs.write(True)
EOF
```
    (Sends the reset pulse first, like stock. The TCON keeps running meanwhile; stock sends the sequence before
    enabling the TCON, so if the picture does not appear, blank/unblank as in B5 afterwards.)
    If this brings the panel up, a proper fix is a panel driver with this sequence (4.7).

B7. Touch: `grep -A4 -i goodix /proc/bus/input/devices` (handler `eventN`), then touch the corners:
```
python3 - /dev/input/eventN <<'EOF'
import struct, sys
f = open(sys.argv[1], "rb")
while True:
    s, us, typ, code, val = struct.unpack("<IIHHi", f.read(16))   # 32-bit kernel input_event
    if typ == 3 and code in (53, 54): print("X" if code == 53 else "Y", val)
EOF
```
    Expect X 0..479 and Y 0..799 matching the drawn orientation (or `evtest` if installed). A missing
    `goodix_911_cfg.bin` warning is known and harmless.

B8. Back to normal: reboot (k2felboot.sh's watchdog/RTC-flag behaviour applies as before).

### C. What to change depending on the result
| Result | Change |
|---|---|
| A2 shows ST7701 timings | ST7701 values from the panel-node comment |
| image shifted by a pixel or sparkling | flip `pixelclk-active` |
| picture rolls / no sync | timings: use exactly the A2 values |
| black after DPMS off/on, B6 fixes it | panel loses init without clock: avoid DPMS blanking (backlight-only blanking) or write a panel driver |
| everything works | drop `bootlogo@5c91f000`; then KlipperScreen (section 7) |

## 7. KlipperScreen plan (nothing installed yet)

Constraints: root fs has ~16 MB free; `/mnt/UDISK` (ext4, ~24 GB free) is mounted; Moonraker already runs on
port 7125; 512 MiB RAM shared with klippy, Moonraker, nginx and ustreamer.

Recommended: **X11 + KlipperScreen in a Debian trixie armhf chroot on UDISK**, started by one systemd unit on
the host. X11 is KlipperScreen's default, best-tested backend; Xorg's built-in `modesetting` driver works on
sun4i-drm (software rendering, no GPU needed). A Wayland kiosk (`cage`) is the alternative but adds wlroots
and its renderer requirements for no gain here.

1. Build the chroot on the PC (WSL, same Docker/mmdebstrap/qemu-user path as `build_rootfs.sh`):
   `mmdebstrap --arch=armhf --variant=minbase trixie ks-root.tar` with `xserver-xorg-core xserver-xorg-input-libinput
   xinit x11-xserver-utils xinput python3 python3-venv python3-gi python3-gi-cairo gir1.2-gtk-3.0 librsvg2-common
   python3-jinja2 python3-requests python3-websocket python3-netifaces fonts-dejavu-core git ca-certificates`
   (a few hundred MB; check the result size first).
2. Unpack to `/mnt/UDISK/ks-root`; clone KlipperScreen (a release tag) to `/mnt/UDISK/ks-root/opt/KlipperScreen`;
   `KlipperScreen.conf` with `moonraker_host: 127.0.0.1`, `moonraker_port: 7125`. Use Debian's GTK/PyGObject
   packages (venv with `--system-site-packages`), not pip builds (no compiler on the printer).
3. Host unit `/etc/systemd/system/KlipperScreen.service` (a few hundred bytes on the root fs):
   `RootDirectory=/mnt/UDISK/ks-root`, `MountAPIVFS=yes`, `BindPaths=/dev /tmp`, `BindReadOnlyPaths=/run/udev`,
   `ExecStart=/usr/bin/xinit /usr/bin/python3 /opt/KlipperScreen/screen.py -- :0 vt7 -nocursor -nolisten tcp`,
   `After=moonraker.service`, `RequiresMountsFor=/mnt/UDISK`. Xorg runs as root inside, so no `xserver-xorg-legacy`.
4. Rotation (if the panel is mounted landscape): Xorg `Monitor` section `Option "Rotate"` for the panel output
   (`xrandr` name, expected `None-1`), plus a
   libinput `CalibrationMatrix` for the Goodix device (or `xinput set-prop` at start).
5. Blanking: only after C has shown that DPMS off/on is safe; otherwise disable DPMS in X (`xset -dpms s off`)
   and switch the backlight via `/sys/class/backlight/backlight/bl_power` instead.
6. Check memory (`free -m`) with klippy running before enabling the unit at boot.

## 8. Results, FEL test boot 2026-11-12 (display build)
- A2 on the normal boot: TCON +048 01df031f, +04c 021b0013, +050 06b80013, +054 00130013, +088 04000000:
  GC9503CV confirmed, DCLK inverted, syncs active low (as in the DTS). Mainline programmed identical values,
  pixel clock 25 MHz.
- FEL path: panel held in reset (PE13 floats low without U-Boot): nothing on screen until the GC9503CV sequence
  was sent (`/usr/local/sbin/k2-panel-init`, runs at boot only when PE13 is low).
- Backlight: `lcd_pwm_pol 1` is inverted. PF6 high = dark, PF6 low = full brightness. Hog changed to output-low.
- Colours correct (red/green/blue/white), console text visible.
- Orientation: framebuffer row 0 is the physical LEFT edge, column 0 the physical BOTTOM (square at framebuffer
  0,0 appeared bottom-left, stripe along row 0 appeared on the left edge). The panel's top points left, so
  content must be rotated 90 degrees clockwise: `fbcon=rotate:1` (in bootargs), `xrandr --rotate right` for X.

## 9. KlipperScreen: installed and running, 2026-11-12
- Chroot: `build_ks_root.sh` (mmdebstrap trixie armhf: Xorg + modesetting, xinit, xrandr, xinput, GTK3,
  python3-gi/cairo/jinja2/requests/websocket/netifaces; python3-psutil added on the printer), 453 MB at
  `/mnt/UDISK/ks-root`. KlipperScreen git master 26d2625 (2026-11-07) in `ks-root/opt/KlipperScreen`.
- `klipperscreen/start-x.sh` (in the chroot as /opt/ks/start-x.sh): `xrandr -o right`, DPMS and screensaver off,
  Goodix "Coordinate Transformation Matrix" 0 1 0 -1 0 1 0 0 1. User check: upright, touch lands correctly.
- `klipperscreen/KlipperScreen.conf` -> /opt/ks/KlipperScreen.conf: printer "K2 Plus" at 127.0.0.1:7125.
- `KlipperScreen.service` on the root fs (RootDirectory=/mnt/UDISK/ks-root, binds /dev, /tmp, /run/udev),
  enabled. Memory with everything running: 153 MB used, 327 MB available of 480.
- Not available: camera panel (no mpv), Wi-Fi panel (needs NetworkManager; this OS uses networkd/wpa_supplicant).
- 2026-11-12 17:10 (23:10 UTC): opening the camera panel showed "No module named 'mpv'", and 4 s later KlipperScreen quit
  with status 0; `Restart=on-failure` left the screen dead. The unit now has `Restart=always`.
  `klipperscreen/ks_add_mpv.sh` adds mpv + python3-mpv to the chroot for the camera panel (run as root with
  KlipperScreen stopped).
