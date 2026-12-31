#!/usr/bin/env python3
"""把 arm64e slice 里 __cfstring 的 isa 从「普通 bind」改成「auth bind(DA, div=0x6ae1)」。

原版 prefs 的 cfstring isa 是 auth bind（Apple clang 发射 ARM64_RELOC_AUTHENTICATED_POINTER），
而 linux 上的 clang 只发射普通 UNSIGNED 重定位，ld64 于是写成普通 bind，
dyld 载入后 isa 是未签名裸指针 -> objc_msgSend 的 isa 认证失败 -> SIGBUS。
本脚本只改 bits 0..50，保留 next(51..61)/bind(62)/auth(63) 语义位，因此不会破坏链。
用法: python3 patch_cfstring_auth.py <fat 或 thin macho> [--dry] [--all-slices]
"""
import struct, sys

ISA_DIV = 0x6ae1     # objc isa discriminator（与原版 prefs 完全一致）
ISA_KEY = 2          # ptrauth key DA
ISA_ADDRDIV = 1

def patch_thin(b, label, dry=False):
    if len(b) < 32:
        return 0
    cputype, cpusub = struct.unpack('<II', b[4:12])
    if cputype & 0xffffff != 0xc:
        print(f'  {label}: 非 arm64，跳过')
        return 0
    is_e = (cpusub & 0xff == 2)
    if not is_e and not ALL_SLICES:
        print(f'  {label}: sub=0x{cpusub:x} 不是 arm64e，跳过')
        return 0
    ncmds = struct.unpack('<I', b[16:20])[0]
    off, segs = 32, []
    for _ in range(ncmds):
        cmd, cs = struct.unpack('<II', b[off:off+8])
        if cmd == 0x19:
            name = b[off+8:off+24].rstrip(b'\0').decode()
            vmaddr = struct.unpack('<Q', b[off+24:off+32])[0]
            fileoff = struct.unpack('<Q', b[off+40:off+48])[0]
            ns = struct.unpack('<I', b[off+64:off+68])[0]
            p = off + 72
            for _ in range(ns):
                segs.append((b[p:p+16].rstrip(b'\0').decode(), vmaddr, fileoff,
                             struct.unpack('<Q', b[p+32:p+40])[0],
                             struct.unpack('<Q', b[p+40:p+48])[0]))
                p += 80
        off += cs
    patched = 0
    # 需要 auth 的节：cfstring isa / block 字面量 isa(__const) / 集合字面量类字段
    AUTH_SECTS = {'__cfstring', '__const', '__objc_arrayobj', '__objc_dictobj', '__objc_intobj'}
    for sect, vmaddr, fileoff, addr, size in segs:
        if sect not in AUTH_SECTS or size == 0:
            continue
        fo = addr - vmaddr + fileoff
        # __cfstring 记录为 32 字节(isa8/flags4+pad4/str8/len4+pad4)，
        # isa 永远是本段内「bind 且非 auth」的 8 字节槽，str 指针是 rebase，故按 8 字节扫描即可
        for k in range(0, size - 7, 8):
            v = struct.unpack('<Q', b[fo+k:fo+k+8])[0]
            if not (v >> 62) & 1:          # 不是 bind（可能是 rebase/0），跳过
                continue
            if (v >> 63) & 1:              # 已是 auth bind
                continue
            nxt = (v >> 51) & 0x7ff
            ordinal = v & 0xffffff
            nv = ((nxt << 51) | (ISA_KEY << 49) | (ISA_ADDRDIV << 48)
                  | (ISA_DIV << 32) | ordinal | (1 << 62) | (1 << 63))
            print(f'  {label}: cfstring@+{k:#04x} ord={ordinal} {v:#018x} -> {nv:#018x} (auth bind, key=DA div=0x{ISA_DIV:x})')
            if not dry:
                b[fo+k:fo+k+8] = struct.pack('<Q', nv)
            patched += 1
    return patched

def main():
    global ALL_SLICES
    ALL_SLICES = '--all-slices' in sys.argv
    path = sys.argv[1]
    dry = '--dry' in sys.argv
    data = bytearray(open(path, 'rb').read())
    magic = struct.unpack('>I', data[:4])[0]
    total = 0
    if magic in (0xcafebabe, 0xcafebabf):
        n = struct.unpack('>I', data[4:8])[0]
        wide = magic == 0xcafebabf
        hdr = 32 if wide else 20
        for i in range(n):
            base = 8 + hdr * i
            if wide:
                cpu, sub = struct.unpack('>II', data[base:base+8])
                o, size = struct.unpack('>QQ', data[base+8:base+24])
            else:
                cpu, sub, o, size = struct.unpack('>IIII', data[base:base+16])
            sl = bytearray(data[o:o+size])
            c = patch_thin(sl, f'{path}[{i}] cpu=0x{cpu&0xffffff:x} sub=0x{sub:x}', dry)
            if c:
                data[o:o+size] = sl
                total += c
    else:
        total = patch_thin(data, path, dry)
    print(f'{path}: 共修补 {total} 处 cfstring isa' + ('（dry-run 未写盘）' if dry else ''))
    if total and not dry:
        open(path, 'wb').write(data)

if __name__ == '__main__':
    main()
