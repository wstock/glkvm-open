#!/usr/bin/env python3
"""Rockchip resource image (RSCE): list it, or replace one of its files.

    rsce.py info IMAGE
    rsce.py replace IMAGE NAME FILE OUT

The resource image is the third payload of the RM10's boot FIT. It holds the
bitmaps U-Boot shows and rk-kernel.dtb, and rk-kernel.dtb is the device tree
U-Boot hands to the kernel: the FIT's own fdt image is not what the kernel
gets (seen 2026-12-09: a FIT with a new fdt and the old resource booted with
the old device tree). So a changed device tree has to go in here.

Layout, as read off the vendor's image (512-byte blocks, little endian):
  block 0   "RSCE", u16 version, u16 c_version, u8 header blocks,
            u8 table offset (blocks), u8 entry size (blocks), pad,
            u32 number of entries
  entries   "ENTR", path[220], hash[32], u32 hash size (20: SHA-1 of the
            content), u32 content offset (blocks), u32 content size (bytes)
  contents  each padded to a block
"""
import hashlib
import struct
import sys

BLOCK = 512


def parse(blob):
    if blob[:4] != b"RSCE":
        sys.exit("not a resource image (no RSCE magic)")
    hdr_blocks, tbl_off, ent_blocks = blob[8], blob[9], blob[10]
    (count,) = struct.unpack_from("<I", blob, 12)
    entries = []
    for k in range(count):
        at = (tbl_off + k * ent_blocks) * BLOCK
        e = blob[at:at + ent_blocks * BLOCK]
        if e[:4] != b"ENTR":
            sys.exit(f"entry {k}: no ENTR tag")
        name = e[4:224].split(b"\0", 1)[0].decode()
        hsize, off, size = struct.unpack_from("<III", e, 256)
        data = blob[off * BLOCK:off * BLOCK + size]
        if len(data) != size:
            sys.exit(f"{name}: content runs past the end of the image")
        entries.append({"name": name, "hash": e[224:224 + hsize], "data": data, "raw": e})
    return blob[:tbl_off * BLOCK], ent_blocks, entries


def build(head, ent_blocks, entries):
    tbl_off = len(head) // BLOCK
    at = tbl_off + len(entries) * ent_blocks
    table, body = b"", b""
    for e in entries:
        raw = bytearray(e["raw"])
        digest = hashlib.sha1(e["data"]).digest()
        raw[224:256] = digest.ljust(32, b"\0")
        struct.pack_into("<III", raw, 256, len(digest), at, len(e["data"]))
        table += bytes(raw)
        padded = e["data"] + b"\0" * (-len(e["data"]) % BLOCK)
        body += padded
        at += len(padded) // BLOCK
    return head + table + body


def main():
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "info":
        _, _, entries = parse(open(a[1], "rb").read())
        for e in entries:
            ok = "sha1 OK" if hashlib.sha1(e["data"]).digest() == e["hash"] else "SHA1 MISMATCH"
            print(f"{len(e['data']):9d}  {e['name']:36s} {ok}")
    elif len(a) == 5 and a[0] == "replace":
        blob = open(a[1], "rb").read()
        head, ent_blocks, entries = parse(blob)
        if build(head, ent_blocks, entries)[:len(blob)].rstrip(b"\0") != blob.rstrip(b"\0"):
            sys.exit("this image does not rebuild to itself: its layout is not the one this tool knows")
        hit = [e for e in entries if e["name"] == a[2]]
        if len(hit) != 1:
            sys.exit(f"{a[2]}: not in the image")
        hit[0]["data"] = open(a[3], "rb").read()
        open(a[4], "wb").write(build(head, ent_blocks, entries))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
