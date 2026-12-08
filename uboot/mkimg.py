#!/usr/bin/env python3
"""Pack a U-Boot built by uboot/build.sh for the GL-RM10. Writes no device.

  mkimg.py uboot  --vendor uboot.img --uboot u-boot-nodtb.bin [--keep-vendor-copy] --out NEW
      NEW is the vendor's 4 MiB `uboot` partition image (two identical 2 MiB
      FIT copies) with only the "uboot" payload replaced. The ATF pieces and
      the U-Boot device tree stay the vendor's bytes. As in the vendor image
      the payload is LZMA; `hash` covers the stored bytes, `digest` the
      uncompressed ones.
  mkimg.py chain  --template BOOTFIT --uboot u-boot-nodtb.bin --dtb DTB [--stub chainstub.bin] --out NEW
      NEW is a boot-style FIT whose "kernel" is U-Boot (with DTB appended),
      loaded and entered at 0x40200000: the installed U-Boot starts ours from
      the `recovery` slot without anything boot-critical being written.
  mkimg.py info FILE
Run with python3 -I.
"""
import argparse, hashlib, lzma, struct, sys

ALIGN, TEXT_BASE, COPY = 0x200, 0x40200000, 0x200000
CHAIN_BASE = 0x41000000


def parse(blob):
    """-> (hdr_len, props{(path,name):(off,len)}, image names in order)"""
    magic, tot, off_dt, off_str = struct.unpack_from(">4I", blob, 0)
    if magic != 0xD00DFEED:
        sys.exit("not a FIT")
    p, path, props, order = off_dt, [], {}, []
    while True:
        tag, = struct.unpack_from(">I", blob, p); p += 4
        if tag == 1:
            e = blob.index(b"\0", p); path.append(blob[p:e].decode()); p = (e + 4) & ~3
            if len(path) == 3 and path[1] == "images":
                order.append(path[2])
        elif tag == 2:
            path.pop()
        elif tag == 3:
            ln, no = struct.unpack_from(">2I", blob, p); p += 8
            e = blob.index(b"\0", off_str + no)
            props[("/".join(path), blob[off_str + no:e].decode())] = (p, ln)
            p = (p + ln + 3) & ~3
        elif tag == 9:
            return tot, props, order
        elif tag != 4:
            sys.exit("bad FDT tag")


def u32(blob, props, path, name):
    off, ln = props[(path, name)]
    assert ln == 4, (path, name)
    return struct.unpack_from(">I", blob, off)[0]


def load(blob):
    hdr, props, order = parse(blob)
    imgs = []
    for n in order:
        pos, size = u32(blob, props, f"/images/{n}", "data-position"), u32(blob, props, f"/images/{n}", "data-size")
        imgs.append((n, blob[pos:pos + size]))
    return hdr, props, imgs


def rebuild(blob, repl, patch=()):
    """Same header bytes and layout rules; only sizes, positions and hashes change."""
    hdr_len, props, imgs = load(blob)
    hdr = bytearray(blob[:hdr_len])

    def put(path, name, raw):
        off, ln = props[(path, name)]
        assert len(raw) == ln, (path, name, ln, len(raw))
        hdr[off:off + ln] = raw

    first = u32(blob, props, f"/images/{imgs[0][0]}", "data-position")
    body, pos = bytearray(), first
    for n, data in imgs:
        raw = None
        if n in repl:
            data, raw = repl[n]
        pad = -pos % ALIGN
        body += b"\0" * pad; pos += pad
        put(f"/images/{n}", "data-position", struct.pack(">I", pos))
        put(f"/images/{n}", "data-size", struct.pack(">I", len(data)))
        put(f"/images/{n}/hash", "value", hashlib.sha256(data).digest())
        if (f"/images/{n}/digest", "value") in props and raw is not None:
            put(f"/images/{n}/digest", "value", hashlib.sha256(raw).digest())
        body += data; pos += len(data)
    for path, name, val in patch:
        put(path, name, struct.pack(">I", val))
    return hdr, body, pos, props


def cmd_info(a):
    blob = open(a.file, "rb").read()
    for base in range(0, len(blob), COPY) if len(blob) == 2 * COPY else [0]:
        hdr, props, imgs = load(blob[base:])
        print(f"FIT at {base:#x}: header {hdr:#x}")
        for n, d in imgs:
            off, _ = props[(f"/images/{n}/hash", "value")]
            ok = blob[base + off:base + off + 32] == hashlib.sha256(d).digest()
            print(f"  {n:9} {len(d):#9x} sha256 {hashlib.sha256(d).hexdigest()[:16]} hash {'OK' if ok else 'BAD'}")
            if not ok:
                return 1
    return 0


def cmd_uboot(a):
    ven = open(a.vendor, "rb").read()
    if len(ven) != 2 * COPY or ven[:COPY] != ven[COPY:]:
        sys.exit("vendor uboot.img is not two identical 2 MiB copies")
    raw = open(a.uboot, "rb").read()
    if struct.unpack_from("<Q", raw, 8)[0] != TEXT_BASE:
        sys.exit("u-boot-nodtb.bin is not linked at 0x40200000")
    comp = lzma.compress(raw, format=lzma.FORMAT_ALONE, preset=9)
    assert lzma.decompress(comp) == raw
    one = ven[:COPY]
    hdr, body, pos, props = rebuild(one, {"uboot": (comp, raw)})
    first = u32(one, props, "/images/uboot", "data-position")
    img = bytes(hdr) + b"\0" * (first - len(hdr)) + bytes(body)
    # the vendor's FIT totalsize is the end of the last payload rounded up to 0x200
    off, _ = props[("", "totalsize")]
    img = img[:off] + struct.pack(">I", (pos + ALIGN - 1) & ~(ALIGN - 1)) + img[off + 4:]
    if len(img) > COPY:
        sys.exit("does not fit in 2 MiB")
    img += b"\0" * (COPY - len(img))
    # SPL tries the second copy when the first fails its hashes, so the second
    # stays the vendor's: a bad write or a rejected image falls back to it.
    open(a.out, "wb").write(img + (one if a.keep_vendor_copy else img))
    return 0


def cmd_chain(a):
    tpl = open(a.template, "rb").read()
    raw = open(a.uboot, "rb").read() + open(a.dtb, "rb").read()
    at = TEXT_BASE
    if a.stub:
        # The vendor U-Boot does not hand over everything it loads as "kernel"
        # (the appended device tree goes missing), so a stub at CHAIN_BASE,
        # built from chainstub.S, copies U-Boot and its tree into place itself.
        stub = open(a.stub, "rb").read()
        raw += b"\0" * (-len(raw) % 8)
        mark = struct.pack("<Q", 0xdeadbeefcafef00d)
        assert stub.count(mark) == 1 and len(stub) <= 0x1000
        stub = stub.replace(mark, struct.pack("<Q", len(raw)))
        raw, at = stub + b"\0" * (0x1000 - len(stub)) + raw, CHAIN_BASE
    hdr, body, pos, props = rebuild(tpl, {"kernel": (raw, None)},
                                    [("/images/kernel", "load", at), ("/images/kernel", "entry", at)])
    body += b"\0" * 0x400; pos += 0x400
    off, _ = props[("", "totalsize")]
    hdr[off:off + 4] = struct.pack(">I", pos)
    first = u32(tpl, props, "/images/fdt", "data-position")
    open(a.out, "wb").write(bytes(hdr) + b"\0" * (first - len(hdr)) + bytes(body))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("info"); s.add_argument("file")
    s = sub.add_parser("uboot"); s.add_argument("--vendor", required=True); s.add_argument("--uboot", required=True); s.add_argument("--out", required=True); s.add_argument("--keep-vendor-copy", action="store_true")
    s = sub.add_parser("chain"); s.add_argument("--template", required=True); s.add_argument("--uboot", required=True); s.add_argument("--dtb", required=True); s.add_argument("--out", required=True); s.add_argument("--stub")
    a = ap.parse_args()
    sys.exit({"info": cmd_info, "uboot": cmd_uboot, "chain": cmd_chain}[a.cmd](a))


if __name__ == "__main__":
    main()
