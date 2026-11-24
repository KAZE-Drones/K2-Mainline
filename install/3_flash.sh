#!/bin/bash
# Step 3 of 4, on your PC, with the printer on stock firmware and idle. Writes Debian to slot A, flashes the
# two MCUs through Creality's own bootloader, switches the boot slot and reboots. Stock stays in slot B.
. "$(dirname "$0")/common.sh"

[ -s "$MY/emmc_backup.img.gz" ] || die "no backup found. Run step 1 first."
[ -s "$DIST/SHA256SUMS" ] || die "nothing built yet. Run step 2 first."
(cd "$DIST" && sha256sum -c --quiet SHA256SUMS) || die "the files in dist/ are damaged. Run step 2 again."
MAIN=$(basename "$(ls "$DIST"/mcu0_140_G32-mcu0_*.bin)")
NOZ=$(basename "$(ls "$DIST"/noz0_130_G30-noz0_*.bin)")

say "Checking the printer"
on_stock sh -s < "$ROOT/install/printer/check_stock.sh" || die "see the FAIL lines above. Nothing was changed."

cat <<EOF

This will:
  1. Stop Creality's Klipper.
  2. Write Debian to slot A and read it back to check it. Stock stays untouched in slot B.
  3. Flash the main board and toolhead MCUs through Creality's bootloader (the bootloaders are not touched).
  4. Set the printer to boot slot A and reboot.

Keep the power on until step 4 of the install has finished.
EOF
read -r -p 'Type FLASH to continue: ' answer
[ "$answer" = FLASH ] || die "cancelled. Nothing was changed."

say "Copying files to the printer"
on_stock 'mkdir -p /mnt/UDISK/k2install /mnt/UDISK/klipper-mainline /mnt/UDISK/k2fw'
for f in bootA.img rootfsA.ext4 "$MAIN" "$NOZ" SHA256SUMS; do
  send on_stock "$DIST/$f" "/mnt/UDISK/k2install/$f"
done
send on_stock "$ROOT/install/printer/flash_stock.sh" /mnt/UDISK/k2install/flash_stock.sh
send on_stock "$ROOT/stock/mcu_bl_flash.sh" /mnt/UDISK/klipper-mainline/mcu_bl_flash.sh
send on_stock "$ROOT/k2fw/k2_fw_pack.py" /mnt/UDISK/klipper-mainline/k2_fw_pack.py
send on_stock "$ROOT/k2fw/k2_fw_pack.py" /mnt/UDISK/k2fw/k2_fw_pack.py
send on_stock "$ROOT/k2fw/k2-fw" /mnt/UDISK/k2fw/k2-fw

say "Flashing (about 5 minutes, do not power off)"
on_stock sh /mnt/UDISK/k2install/flash_stock.sh || die "see the message above."

say "Step 3 done. The printer is rebooting into Debian."
echo "Next:  bash install/4_setup.sh"
