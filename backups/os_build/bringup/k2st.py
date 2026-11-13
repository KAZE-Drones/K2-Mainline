#!/usr/bin/env python3
import struct,subprocess
subprocess.run(["sunxi-fel","read","0x27f00","128","/tmp/k2rd.bin"],check=True,timeout=20)
st=struct.unpack("<32I",open("/tmp/k2rd.bin","rb").read())
tag={0x4b32444f:"DRY RUN OK",0x4b32574f:"WRITTEN AND VERIFIED",0x4b324552:"ERROR"}.get(st[0],"no final status")
prog={1:"started",2:"buffers ok",3:"pinmux done",4:"sunxi_mmc_init returned",5:"mmc_init returned",6:"GPT header read",7:"GPT entries ok",8:"old env read",9:"writing"}.get(st[31]&0xffff if st[31]>>16==0x4b32 else -1,"none (0x%08x)"%st[31])
print("result: %s | last step: %s | write mode %d | step %d err %d"%(tag,prog,st[1],st[2],st[3]))
print("buf crc A %08x B %08x (want acf2855d 485b8748) | mmc_init rc %d | capacity %d sectors | gpt entries lba %d"%(st[4],st[5],st[6] if st[6]<0x80000000 else st[6]-(1<<32),st[7],st[8]))
print("eMMC env now: valid A %d B %d | flags A %d B %d | boot_partition A=%r B=%r"%(st[11],st[12],st[13],st[14],chr(st[17]) if st[17] else None,chr(st[18]) if st[18] else None))
if st[1]: print("readback crc A %08x B %08x"%(st[15],st[16]))
print("mmc log: last cmd %d (cmds sent %d) arg %08x | rint %08x | end code %08x | fifo status %08x | timer 20ms -> %d ms | SMHC BGR %08x CLK %08x"%(st[21]&0xff,st[21]>>8,st[22],st[24],st[25],st[26],st[27],st[19],st[20]))
print("fifo: words read before stop %d"%st[28])
