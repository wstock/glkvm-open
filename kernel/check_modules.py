#!/usr/bin/env python3
"""Would the vendor's closed kernel modules load into a kernel built here?

Checks, per .ko: vermagic against the built kernel's, every undefined symbol
against the built Module.symvers (or another module of the set), and whether
the module carries CRCs (__versions) or a signature. With --vendor-symbols
(one name per line, e.g. from the vendor kernel's kallsyms) it also lists
exported-looking symbols the vendor kernel has and the built one lacks.

This cannot prove struct layouts match: without CONFIG_MODVERSIONS nothing can,
short of the vendor's .config. Run with python3 -I. Exit 0 = nothing missing.
"""
import argparse, re, struct, sys
from pathlib import Path


def elf_sections(data):
    assert data[:6] == b"\x7fELF\x02\x01", "not a 64-bit LE ELF"
    shoff, = struct.unpack_from("<Q", data, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
    secs = []
    for i in range(shnum):
        name, typ, _flags, _addr, off, size, link, _info, _al, entsize = struct.unpack_from(
            "<IIQQQQIIQQ", data, shoff + i * shentsize)
        secs.append(dict(name=name, type=typ, off=off, size=size, link=link, entsize=entsize))
    strtab = secs[shstrndx]
    for s in secs:
        end = data.index(b"\0", strtab["off"] + s["name"])
        s["name"] = data[strtab["off"] + s["name"]:end].decode()
    return secs


def module_info(path):
    data = path.read_bytes()
    secs = elf_sections(data)
    by = {s["name"]: s for s in secs}
    undefined, defined = set(), set()
    for s in secs:
        if s["type"] != 2:  # SHT_SYMTAB
            continue
        st = secs[s["link"]]
        for off in range(s["off"], s["off"] + s["size"], 24):
            name, info, _other, shndx, _value, _size = struct.unpack_from("<IBBHQQ", data, off)
            if not name:
                continue
            end = data.index(b"\0", st["off"] + name)
            sym = data[st["off"] + name:end].decode()
            bind = info >> 4
            if shndx == 0:
                undefined.add(sym)
            elif bind in (1, 2):  # GLOBAL, WEAK
                defined.add(sym)
    mi = by.get(".modinfo")
    info = {}
    if mi:
        for item in data[mi["off"]:mi["off"] + mi["size"]].split(b"\0"):
            if b"=" in item:
                k, v = item.decode(errors="replace").split("=", 1)
                info.setdefault(k, v)
    return dict(undefined=undefined, defined=defined, info=info,
                has_crcs="__versions" in by,
                signed=data.rstrip(b"\0").endswith(b"~Module signature appended~\n"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True, type=Path, help="kernel O= directory")
    ap.add_argument("--modules", required=True, type=Path, help="directory holding the vendor .ko files")
    ap.add_argument("--vendor-symbols", type=Path)
    a, _ = ap.parse_known_args()

    exported = {}
    for line in (a.build / "Module.symvers").read_text().splitlines():
        f = line.split("\t")
        exported[f[1]] = f[0]
    release = (a.build / "include/config/kernel.release").read_text().strip() \
        if (a.build / "include/config/kernel.release").exists() else None
    cfg = (a.build / ".config").read_text()
    on = lambda k: re.search(rf"^CONFIG_{k}=y", cfg, re.M) is not None
    built_magic = None
    if release:
        built_magic = release + " " + " ".join(
            p for p, k in (("SMP", "SMP"), ("preempt", "PREEMPT_BUILD"), ("mod_unload", "MODULE_UNLOAD"),
                           ("modversions", "MODVERSIONS")) if on(k)) + " aarch64"
    print(f"built kernel vermagic: {built_magic}  (MODVERSIONS={'y' if on('MODVERSIONS') else 'n'}, "
          f"MODULE_SIG={'y' if on('MODULE_SIG') else 'n'})")

    mods = {p.name: module_info(p) for p in sorted(a.modules.glob("*.ko"))}
    if not mods:
        sys.exit(f"no .ko files in {a.modules}")
    provided = set().union(*(m["defined"] for m in mods.values()))
    bad = 0
    for name, m in mods.items():
        missing = sorted(s for s in m["undefined"] if s not in exported and s not in provided)
        magic = m["info"].get("vermagic")
        ok_magic = built_magic is None or magic == built_magic
        bad += len(missing) + (0 if ok_magic else 1)
        print(f"{name}: vermagic '{magic}' {'OK' if ok_magic else 'MISMATCH'}; "
              f"{len(m['undefined'])} imports, {len(missing)} unresolved; "
              f"crcs={'yes' if m['has_crcs'] else 'no'} signed={'yes' if m['signed'] else 'no'} "
              f"depends={m['info'].get('depends', '')}")
        for s in missing:
            print(f"    MISSING {s}")
    if a.vendor_symbols:
        vend = set(a.vendor_symbols.read_text().split())
        ks = {s[len("__ksymtab_"):] for s in vend if s.startswith("__ksymtab_")}
        if ks:
            gone = sorted(ks - set(exported))
            new = sorted(k for k, v in exported.items() if v and k not in ks and exported[k] is not None)
            print(f"vendor kernel exports {len(ks)} symbols; {len(gone)} of them are not exported by this build")
            for s in gone[:200]:
                print(f"    VENDOR-ONLY {s}")
        else:
            print("vendor symbol list has no __ksymtab_ entries; skipped the export comparison")
    print("RESULT:", "nothing missing" if not bad else f"{bad} problem(s)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
