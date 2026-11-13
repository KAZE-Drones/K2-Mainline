K2 Plus mainline host image (slot A). See backups/os_build/OS_BUILD.md.

Back to the stock system (slot B):
    fw_printenv boot_partition root_partition      # sanity check first
    fw_setenv boot_partition bootB
    fw_setenv root_partition rootfsB
    reboot

Serial ports: ttyS0 console, ttyS2 mainboard MCU, ttyS3 nozzle MCU,
ttyS5 RS485 motor bus (230400 8N1).
Klipper: systemctl start klipper-k2   (disabled by default, /etc/default/klipper-k2)
Wi-Fi:   /etc/wpa_supplicant/wpa_supplicant-wlan0.conf (placeholder until filled in)
SSH:     keys only, /root/.ssh/authorized_keys (placeholder until filled in)
