#!/usr/bin/env python3
"""Extract one partition image from a Rockchip RKFW/RKAF update.img.

usage: rkfw-extract.py <update.img> <partition-name> <out-file>
       rkfw-extract.py <update.img> --list
"""
import struct
import sys


def parts(f):
    base = 0
    head = f.read(0x66)
    if head[:4] == b"RKFW":
        base = struct.unpack_from("<I", head, 0x21)[0]  # image offset
    f.seek(base)
    h = f.read(0x800)
    if h[:4] != b"RKAF":
        sys.exit("not an RKFW/RKAF image")
    (n,) = struct.unpack_from("<I", h, 0x88)
    for i in range(n):
        o = 0x8C + i * 0x70
        name = h[o:o + 32].split(b"\0")[0].decode()
        path = h[o + 32:o + 92].split(b"\0")[0].decode()
        _nand_size, pos, _addr, _padded, size = struct.unpack_from("<IIIII", h, o + 92)
        yield name, path, base + pos, size


def main():
    img, want, *rest = sys.argv[1:]
    with open(img, "rb") as f:
        table = list(parts(f))
        if want == "--list":
            for name, path, pos, size in table:
                print(f"{name:12} {path:24} offset={pos:#x} size={size}")
            return
        for name, path, pos, size in table:
            if name == want and size and path not in ("RESERVED", "SELF"):
                f.seek(pos)
                left = size
                with open(rest[0], "wb") as out:
                    while left:
                        buf = f.read(min(left, 1 << 20))
                        if not buf:
                            sys.exit("truncated image")
                        out.write(buf)
                        left -= len(buf)
                return
    sys.exit(f"partition {want!r} not found")


if __name__ == "__main__":
    main()
