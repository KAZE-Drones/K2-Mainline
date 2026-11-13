#!/usr/bin/env python3
"""Parse an Android boot image header (v0-v2) and print every field.
Usage: parse_bootimg.py IMG [IMG...]   (reads only the header + kernel magic)"""
import struct, sys, hashlib

def parse(path):
    with open(path, "rb") as f:
        h = f.read(4096)
        magic = h[:8]
        (ksz, kaddr, rsz, raddr, ssz, saddr, tags, page, hver, oslv) = struct.unpack_from("<10I", h, 8)
        name = h[48:64].rstrip(b"\0").decode("latin1")
        cmdline = h[64:576].rstrip(b"\0").decode("latin1")
        idhex = h[576:608].hex()
        extra = h[608:1632].rstrip(b"\0").decode("latin1")
        out = dict(magic=magic.decode("latin1"), kernel_size=ksz, kernel_addr=hex(kaddr),
                   ramdisk_size=rsz, ramdisk_addr=hex(raddr), second_size=ssz,
                   second_addr=hex(saddr), tags_addr=hex(tags), page_size=page,
                   header_version=hver, os_version=hex(oslv), name=name, cmdline=cmdline,
                   extra_cmdline=extra, id=idhex)
        if hver >= 1:
            rdtbo_sz, rdtbo_off, hsize = struct.unpack_from("<IQI", h, 1632)
            out.update(recovery_dtbo_size=rdtbo_sz, recovery_dtbo_offset=rdtbo_off, header_size=hsize)
        if hver >= 2:
            dtb_sz, dtb_addr = struct.unpack_from("<IQ", h, 1648)
            out.update(dtb_size=dtb_sz, dtb_addr=hex(dtb_addr))
        f.seek(page)
        k = f.read(ksz)
        out["kernel_sha256"] = hashlib.sha256(k).hexdigest()
        out["kernel_is_zImage"] = (len(k) > 0x30 and struct.unpack_from("<I", k, 0x24)[0] == 0x016F2818)
        pages = lambda n: (n + page - 1) // page
        out["payload_end"] = page * (1 + pages(ksz) + pages(rsz) + pages(ssz)
                                     + pages(out.get("recovery_dtbo_size", 0)) + pages(out.get("dtb_size", 0)))
        f.seek(0, 2); out["file_size"] = f.tell()
    return out

if __name__ == "__main__":
    res = [parse(p) for p in sys.argv[1:]]
    keys = list(res[0].keys())
    for r in res:
        for k in r:
            if k not in keys: keys.append(k)
    for k in keys:
        vals = [str(r.get(k, "-")) for r in res]
        same = "" if len(set(vals)) == 1 or len(res) == 1 else "   <-- differs"
        print(f"{k:22s} " + " | ".join(vals) + same)
