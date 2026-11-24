#!/bin/bash
# Step 1 of 4, on your PC, with the printer on stock firmware. Writes nothing to the printer's system:
# adds your SSH key, checks the printer, saves a full backup and copies the Creality files the build needs.
. "$(dirname "$0")/common.sh"

say "Connecting to the printer at $PRINTER_IP"
if ! on_stock true 2>/dev/null; then
  echo "Type the root password shown on the printer screen (you only need it this once):"
  ssh -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$MY/known_hosts_stock" "root@$PRINTER_IP" \
    'mkdir -p /etc/dropbear && cat >> /etc/dropbear/authorized_keys && chmod 600 /etc/dropbear/authorized_keys' < "$KEY.pub"
  on_stock true || die "could not log in with the SSH key"
fi

say "Checking that this printer is compatible"
on_stock sh -s < "$ROOT/install/printer/check_stock.sh" || die "see the FAIL lines above. Nothing was changed."

B=$MY/emmc_backup.img.gz
if [ -s "$B" ]; then
  say "Backup already there: $B"
else
  say "Saving a full backup of the system (about 1.1 GB, 10-20 minutes)"
  sectors=$(on_stock 'cat /sys/class/block/$(basename $(readlink -f /dev/by-name/UDISK))/start')
  [ "${sectors:-0}" -gt 0 ] || die "could not find the UDISK partition"
  mb=$(( (sectors + 2047) / 2048 ))
  on_stock "rm -f /tmp/k2b /tmp/k2b.sha; mkfifo /tmp/k2b; sha256sum /tmp/k2b > /tmp/k2b.sha & dd if=/dev/mmcblk0 bs=1M count=$mb 2>/dev/null | tee /tmp/k2b | gzip -1" > "$B.part"
  sleep 3
  want=$(on_stock "cut -d' ' -f1 /tmp/k2b.sha; rm -f /tmp/k2b /tmp/k2b.sha")
  got=$(gzip -dc "$B.part" | sha256sum | cut -d' ' -f1)
  [ -n "$want" ] && [ "$want" = "$got" ] || die "the backup did not verify. Run this step again."
  mv "$B.part" "$B"
  echo "$got  emmc_backup.img" > "$MY/emmc_backup.sha256"
  echo "    verified: $B"
fi

say "Copying the Creality files the build needs"
E=$ROOT/backups/os_extract
mkdir -p "$E/wifi"
on_stock cat /lib/firmware/fw_bcm43456c5_ag.bin > "$E/wifi/fw_bcm43456c5_ag.bin"
on_stock cat /lib/firmware/nvram_ap6256.txt > "$E/wifi/nvram_ap6256.txt"
python3 - "$B" "$E/vendor_d2a000.dtb" <<'PY'
import gzip, struct, sys
OFFSET = 0xd2a000          # where Creality's bootloader area keeps the device tree
with gzip.open(sys.argv[1]) as f:
    f.seek(OFFSET)
    magic, size = struct.unpack('>II', f.read(8))
    if magic != 0xd00dfeed or not 1000 < size < 1000000:
        sys.exit('no device tree at 0x%x in the backup' % OFFSET)
    f.seek(OFFSET)
    open(sys.argv[2], 'wb').write(f.read(size))
print('    device tree: %d bytes' % size)
PY

say "Step 1 done. Keep this file safe, it is your way back: $B"
echo "Next:  bash install/2_build.sh"
