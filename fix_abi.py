#!/usr/bin/env python3
"""把 arm64e 切片的 cpusubtype 补上 ABI v1 标记 0x80000002（fat 表 + Mach-O 头两处）。"""
import struct, sys

def patch_image(d, base):
    if struct.unpack('<I', d[base:base+4])[0] != 0xfeedfacf:
        return False
    cpu, sub = struct.unpack('<ii', d[base+4:base+12])
    if cpu != 0x0100000c:
        return False
    if (sub & 0xff) != 2:
        return False
    struct.pack_into('<I', d, base+8, 0x80000002)
    return True

def main(path):
    d = bytearray(open(path, 'rb').read())
    magic = struct.unpack('>I', d[:4])[0]
    changed = []
    if magic in (0xcafebabe, 0xbebafeca):
        n = struct.unpack('>I', d[4:8])[0]
        for i in range(n):
            cpu, sub, off, size, al = struct.unpack('>iiIII', d[8+i*20:8+(i+1)*20])
            if cpu == 0x0100000c and (sub & 0xff) == 2 and (sub & 0xffffffff) != 0x80000002:
                struct.pack_into('>I', d, 8+i*20+4, 0x80000002)
                patch_image(d, off)
                changed.append(f"fat[{i}]")
    else:
        if patch_image(d, 0):
            changed.append("thin")
    open(path, 'wb').write(bytes(d))
    print("patched:", changed or "none")

main(sys.argv[1])
