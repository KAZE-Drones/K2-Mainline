#!/bin/bash
# After a failed FEL test boot and a FEL+RST press: DRAM init, then read the kernel log the
# failed boot left in the ramoops area (0x5ff00000, 1 MiB) and print its text.
set -u
timeout 5 sunxi-fel version || exit 1
timeout 60 sunxi-fel spl ${K2_WSL_HOME:-$HOME}/k2rescue/k2spl_stop1.bin || exit 1
timeout 120 sunxi-fel read 0x5ff00000 0x100000 /root/ramoops.bin || exit 1
python3 - <<"P"
import re
b=open("/root/ramoops.bin","rb").read()
t=re.sub(rb"[^\x09\x0a\x20-\x7e]",b"",b).decode()
lines=[l for l in t.splitlines() if re.match(r"\s*<?\[\s*\d+\.\d+\]|^\[",l) or "Kernel panic" in l]
print("\n".join(lines[-150:]) if lines else "no kernel log text found")
P
