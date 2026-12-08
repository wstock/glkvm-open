#!/usr/bin/env python3
"""Read, check and rebuild the Rockchip FIT images of the GL-RM10 (boot, recovery).

The vendor FITs keep their payloads outside the tree ("external data"): a
0x800-byte header holding the FIT tree, then each image at a 0x200-aligned
data-position, each with a sha256 over its raw bytes. U-Boot rejects a FIT
built with embedded data.

  fit.py info  FIT                     list images, recompute hashes
  fit.py diff  A B                     compare the two trees, ignoring sizes/positions/hashes/timestamp
  fit.py build --template FIT --out NEW [--set NAME=FILE]...
        NEW gets the template's header and images, with the named images
        replaced. Every property keeps its place and length: only data-size,
        data-position, hash values and totalsize change (timestamp too if
        SOURCE_DATE_EPOCH is set).

Run with python3 -I. Nothing here talks to a device.
"""
import argparse, hashlib, os, struct, sys

HDR = 0x800
ALIGN = 0x200
TAIL = 0x400     # both vendor images end 0x400 after the last payload


def parse(blob):
    """-> (props, order): props[(path, name)] = (value_offset, length); order = image names in tree order."""
    magic, _tot, off_dt, off_str = struct.unpack_from(">4I", blob, 0)
    if magic != 0xD00DFEED:
        sys.exit("not a FIT/FDT")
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
            ln, no = struct.unpack_from(">II", blob, p); p += 8
            e = blob.index(b"\0", off_str + no)
            props[("/".join(path), blob[off_str + no:e].decode())] = (p, ln)
            p = (p + ln + 3) & ~3
        elif tag == 9:
            return props, order
        elif tag != 4:
            sys.exit(f"bad FDT tag {tag} at {p - 4:#x}")


def u32(blob, props, path, name):
    off, ln = props[(path, name)]
    return int.from_bytes(blob[off:off + ln], "big")


def images(blob):
    props, order = parse(blob[:HDR])
    out = []
    for n in order:
        pos, size = u32(blob, props, f"/images/{n}", "data-position"), u32(blob, props, f"/images/{n}", "data-size")
        ho, hl = props[(f"/images/{n}/hash", "value")]
        out.append(dict(name=n, pos=pos, size=size, hash=blob[ho:ho + hl].hex(), data=blob[pos:pos + size]))
    return props, out


def cmd_info(a):
    blob = open(a.fit, "rb").read()
    props, imgs = images(blob)
    bad = 0
    print(f"{a.fit}: {len(blob)} bytes, totalsize property {u32(blob, props, '', 'totalsize'):#x}, "
          f"sha256 {hashlib.sha256(blob).hexdigest()}")
    end = HDR
    for i in imgs:
        ok = hashlib.sha256(i["data"]).hexdigest() == i["hash"] and len(i["data"]) == i["size"]
        aligned = i["pos"] % ALIGN == 0 and i["pos"] == (end + ALIGN - 1) // ALIGN * ALIGN
        end = i["pos"] + i["size"]
        bad += (not ok) + (not aligned)
        print(f"  {i['name']:9} pos {i['pos']:#9x} size {i['size']:#9x} sha256 {i['hash'][:16]}.. "
              f"{'hash OK' if ok else 'HASH MISMATCH'}{'' if aligned else ' POSITION NOT AS VENDOR LAYS OUT'}")
    conf = {k[1]: blob[v[0]:v[0] + v[1]].rstrip(b"\0").decode() for k, v in props.items()
            if k[0] == "/configurations/conf" and k[1] in ("kernel", "fdt", "ramdisk", "multi")}
    print(f"  configuration: {conf}; file ends {len(blob) - end:#x} after the last payload")
    return 1 if bad or len(blob) != u32(blob, props, "", "totalsize") else 0


VOLATILE = {"data-size", "data-position", "value", "timestamp", "totalsize"}


def tree(blob):
    props, _ = parse(blob[:HDR])
    return {k: (v[1], None if k[1] in VOLATILE else blob[v[0]:v[0] + v[1]]) for k, v in props.items()}


def cmd_diff(a):
    A, B = tree(open(a.a, "rb").read(HDR)), tree(open(a.b, "rb").read(HDR))
    n = 0
    for k in sorted(set(A) | set(B)):
        if A.get(k) != B.get(k):
            n += 1
            print(f"  {k[0]}.{k[1]}: {'absent' if k not in A else A[k]} -> {'absent' if k not in B else B[k]}")
    print(f"{n} structural difference(s) (sizes, positions, hashes, timestamp, totalsize not counted)")
    return 0


def cmd_build(a):
    tpl = open(a.template, "rb").read()
    props, imgs = images(tpl)
    repl = dict(s.split("=", 1) for s in a.set)
    for n in repl:
        if n not in [i["name"] for i in imgs]:
            sys.exit(f"template has no image '{n}'")
    hdr = bytearray(tpl[:HDR])

    def put(path, name, raw):
        off, ln = props[(path, name)]
        assert len(raw) == ln, (path, name)
        hdr[off:off + ln] = raw

    body, pos = bytearray(), HDR
    for i in imgs:
        data = open(repl[i["name"]], "rb").read() if i["name"] in repl else i["data"]
        pad = -pos % ALIGN
        body += b"\0" * pad; pos += pad
        put(f"/images/{i['name']}", "data-position", pos.to_bytes(4, "big"))
        put(f"/images/{i['name']}", "data-size", len(data).to_bytes(4, "big"))
        put(f"/images/{i['name']}/hash", "value", hashlib.sha256(data).digest())
        body += data; pos += len(data)
    body += b"\0" * TAIL; pos += TAIL
    put("", "totalsize", pos.to_bytes(4, "big"))
    if os.environ.get("SOURCE_DATE_EPOCH"):          # else the template's stamp stays: same inputs, same bytes
        put("", "timestamp", int(os.environ["SOURCE_DATE_EPOCH"]).to_bytes(4, "big"))
    if a.max_size and pos > a.max_size:
        sys.exit(f"{pos} bytes does not fit in {a.max_size}")
    open(a.out, "wb").write(bytes(hdr) + bytes(body))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("info"); s.add_argument("fit")
    s = sub.add_parser("diff"); s.add_argument("a"); s.add_argument("b")
    s = sub.add_parser("build"); s.add_argument("--template", required=True); s.add_argument("--out", required=True)
    s.add_argument("--set", action="append", default=[]); s.add_argument("--max-size", type=int, default=0)
    a = ap.parse_args()
    sys.exit({"info": cmd_info, "diff": cmd_diff, "build": cmd_build}[a.cmd](a))


if __name__ == "__main__":
    main()
