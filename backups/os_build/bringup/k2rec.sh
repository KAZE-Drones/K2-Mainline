#!/bin/bash
# Record the K2 mainline USB console (/dev/ttyACM0) across reboots for N seconds.
T=${1:-600}; LOG=/root/k2rec_$(date +%Y%m%d_%H%M%S).log
modprobe cdc_acm 2>/dev/null
end=$(( $(date +%s) + T ))
echo "recording until $(date -d @$end +%T)" | tee $LOG
while [ $(date +%s) -lt $end ]; do
  if [ -e /dev/ttyACM0 ]; then
    echo "--- console attached $(date +%T)" >> $LOG
    timeout $(( end - $(date +%s) )) cat /dev/ttyACM0 >> $LOG 2>/dev/null
    echo "--- console gone $(date +%T)" >> $LOG
  fi
  sleep 1
done
echo $LOG
