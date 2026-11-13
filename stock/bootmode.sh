#!/bin/sh
# Choose what the stock Creality OS starts at boot: stock klipper or mainline klippy.
#   sh bootmode.sh status
#   sh bootmode.sh mainline    disable mcu_update + stock klipper, enable mainline klippy + its Moonraker (port 7126)
#   sh bootmode.sh stock       the reverse (MCUs must be reflashed to stock firmware separately,
#                              or simply reboot: mcu_update then reflashes both MCUs by itself)
# Nothing under /usr/share/klipper is touched. Copies of the original init scripts are kept in
# /mnt/UDISK/klipper-mainline/stock_init/.
D=/mnt/UDISK/klipper-mainline
KEEP=$D/stock_init

install_scripts() {
    mkdir -p $KEEP $D/logs $D/printer_data/config $D/printer_data/gcodes $D/printer_data/logs $D/printer_data/comms
    for f in mcu_update klipper moonraker; do [ -f $KEEP/$f ] || cp -p /etc/init.d/$f $KEEP/$f; done
    cat > /etc/init.d/klipper_mainline <<'EOF'
#!/bin/sh /etc/rc.common
# Mainline klippy from /mnt/UDISK/klipper-mainline (installed by bootmode.sh)
START=55
STOP=10
USE_PROCD=1
D=/mnt/UDISK/klipper-mainline
start_service() {
    mkdir -p $D/logs
    procd_open_instance
    procd_set_param env HOME=/mnt/UDISK
    procd_set_param command taskset 0x2 /usr/bin/python3 $D/klippy/klippy.py $D/config/printer.cfg -l $D/logs/klippy.log -a /tmp/klippy_uds_mainline
    procd_set_param respawn 3600 10 0
    procd_close_instance
}
EOF
    cat > /etc/init.d/moonraker_mainline <<'EOF'
#!/bin/sh /etc/rc.common
# Second Moonraker instance (stock Moonraker code) attached to mainline klippy, port 7126
START=57
STOP=10
USE_PROCD=1
D=/mnt/UDISK/klipper-mainline
start_service() {
    procd_open_instance
    procd_set_param env HOME=/mnt/UDISK
    procd_set_param command /usr/share/moonraker-env/bin/python /usr/share/moonraker/moonraker.py -d $D/printer_data -c $D/printer_data/config/moonraker.conf -l $D/printer_data/logs/moonraker.log
    procd_set_param respawn 3600 10 0
    procd_close_instance
}
EOF
    chmod 755 /etc/init.d/klipper_mainline /etc/init.d/moonraker_mainline
    [ -f $D/printer_data/config/moonraker.conf ] || cat > $D/printer_data/config/moonraker.conf <<'EOF'
[server]
host: 0.0.0.0
port: 7126
klippy_uds_address: /tmp/klippy_uds_mainline
max_upload_size: 1024

[file_manager]
queue_gcode_uploads: False
enable_object_processing: False
enable_inotify_warnings: False

[database]

[data_store]
temperature_store_size: 600
gcode_store_size: 1000

[machine]
provider: none
validate_service: False
validate_config: False

[authorization]
force_logins: False
cors_domains:
  *
trusted_clients:
  10.0.0.0/8
  127.0.0.0/8
  169.254.0.0/16
  172.16.0.0/12
  192.168.0.0/16
  FE80::/10
  ::1/128

[octoprint_compat]

[history]
EOF
}

status() {
    echo "rc.d links:"; ls /etc/rc.d | grep -E "mcu_update|klipper|moonraker" | tr '\n' ' '; echo
    ps w | grep -v grep | grep -E "klippy.py|moonraker.py" | cut -c1-150
}

case "$1" in
    mainline)
        install_scripts
        /etc/init.d/klipper stop 2>/dev/null
        /etc/init.d/mcu_update disable
        /etc/init.d/klipper disable
        /etc/init.d/klipper_mainline enable
        /etc/init.d/moonraker_mainline enable
        echo BOOTMODE=mainline; status;;
    stock)
        /etc/init.d/klipper_mainline stop 2>/dev/null; /etc/init.d/moonraker_mainline stop 2>/dev/null
        /etc/init.d/klipper_mainline disable 2>/dev/null; /etc/init.d/moonraker_mainline disable 2>/dev/null
        /etc/init.d/mcu_update enable
        /etc/init.d/klipper enable
        echo BOOTMODE=stock; status;;
    status) status;;
    *) echo "usage: $0 status|mainline|stock"; exit 2;;
esac
