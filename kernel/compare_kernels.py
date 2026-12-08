#!/usr/bin/env python3
"""Compare a vendor kernel image with one built here, function by function.

There is no vendor .config and no MODVERSIONS, so this is the nearest thing to
an ABI check: with the same compiler, the same source and the same options a
function compiles to the same instructions, and a struct whose layout differs
shows up as different load/store offsets in every function that touches it.

  compare_kernels.py --vendor-syms V.syms --vendor-image kernel.bin \
                     --system-map System.map --image Image [--show PREFIX]...

V.syms: "address type name" lines for the vendor image (its kallsyms, e.g.
`nm` on the output of vmlinux-to-elf). Both images must be raw arm64 Images
linked at the same base. Instructions whose encoding depends on link addresses
(b, bl, adr, adrp, and the add/ldr/str that follows an adrp) are masked.
Run with python3 -I.
"""
import argparse, re, struct, sys
from collections import Counter

STRIP = re.compile(r"\.(isra|constprop|part|cold)\.\d+")


def load(path):
    out = []
    for line in open(path):
        f = line.split()
        if len(f) >= 3 and re.fullmatch(r"[0-9a-f]{16}", f[0]):
            out.append((int(f[0], 16), f[1], f[2]))
    out.sort()
    return out


def functions(syms, base, image):
    """name -> list of masked instruction words; only names that occur once."""
    addrs = sorted({a for a, _, _ in syms})
    nxt = {a: b for a, b in zip(addrs, addrs[1:])}
    seen, funcs = Counter(), {}
    for a, t, n in syms:
        if t in "Tt":
            seen[n] += 1
    for a, t, n in syms:
        if t not in "Tt" or seen[n] != 1 or a not in nxt or STRIP.search(n):
            continue
        lo, hi = a - base, nxt[a] - base
        if lo < 0 or hi > len(image) or hi - lo > 1 << 16 or (hi - lo) % 4:
            continue
        words = list(struct.unpack_from(f"<{(hi - lo) // 4}I", image, lo))
        page = set()                                    # registers holding an adrp result
        for i, w in enumerate(words):
            rd, rn = w & 0x1F, (w >> 5) & 0x1F
            if w & 0x7C000000 == 0x14000000:            # b / bl
                words[i] = w & 0xFC000000
                if w >> 31:
                    page.clear()
            elif w & 0x1F000000 == 0x10000000:          # adr / adrp
                words[i] = w & 0x9F00001F
                if w >> 31:
                    page.add(rd)
                else:
                    page.discard(rd)
            elif w & 0x7F800000 == 0x11000000 and rn in page:   # add imm: low 12 bits of an address,
                words[i] = w & 0xFFC003FF                       # or an offset from a section anchor
                page.add(rd)                                    # (rd now points into static data)
            elif w & 0x3B000000 == 0x39000000 and rn in page:   # ldr/str [static data, #off]
                words[i] = w & 0xFFC003FF
                if (w >> 22) & 1:
                    page.discard(rd)
            elif w & 0xFF000000 in (0x58000000, 0x18000000):    # ldr literal
                words[i] = w & 0xFF00001F
                page.discard(rd)
            elif w & 0x3A000000 == 0x28000000:          # ldp/stp
                if rn in page:
                    words[i] = w & 0xFFC07FFF
                if (w >> 22) & 1:
                    page.discard(rd); page.discard((w >> 10) & 0x1F)
            elif w & 0x3B000000 in (0x38000000, 0x39000000):
                if (w >> 22) & 1:                       # a load overwrites its destination
                    page.discard(rd)
            elif w & 0xFFFFFC1F == 0xD65F0000:          # ret
                page.clear()
            else:
                page.discard(rd)
        while words and words[-1] in (0xD503201F, 0):   # trailing nop padding
            words.pop()
        funcs[n] = words
    return funcs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--vendor-syms", required=True)
    ap.add_argument("--vendor-image", required=True)
    ap.add_argument("--system-map", required=True)
    ap.add_argument("--image", required=True)
    ap.add_argument("--show", action="append", default=[], help="list differing functions with this name prefix")
    ap.add_argument("--names", help="file of function names to report on individually")
    a = ap.parse_args()
    vs, bs = load(a.vendor_syms), load(a.system_map)
    def base(syms):  # kallsyms without KALLSYMS_ALL has _stext only; arm64 puts it 64 KiB in
        d = {n: x for x, _, n in syms}
        return d["_text"] if "_text" in d else d["_stext"] - 0x10000
    vbase, bbase = base(vs), base(bs)
    vf = functions(vs, vbase, open(a.vendor_image, "rb").read())
    bf = functions(bs, bbase, open(a.image, "rb").read())
    common = sorted(set(vf) & set(bf))
    same = [n for n in common if vf[n] == bf[n]]
    samelen = [n for n in common if len(vf[n]) == len(bf[n]) and vf[n] != bf[n]]
    print(f"functions: vendor {len(vf)}, built {len(bf)}, in both {len(common)}")
    print(f"identical code: {len(same)} ({100 * len(same) / len(common):.1f}%); "
          f"same length but different: {len(samelen)}; different length: {len(common) - len(same) - len(samelen)}")
    diff = [n for n in common if vf[n] != bf[n]]
    kinds, memfuncs = Counter(), []
    for n in samelen:
        k = set()
        for x, y in zip(vf[n], bf[n]):
            if x == y:
                continue
            if x & 0x3B000000 == 0x39000000 and y & 0x3B000000 == 0x39000000 and x & 0xFFC003FF == y & 0xFFC003FF:
                k.add("mem-offset")          # ldr/str [reg, #imm] with another imm: a field moved
            elif x & 0x3A000000 == 0x28000000 and y & 0x3A000000 == 0x28000000 and x & 0xFFC07FFF == y & 0xFFC07FFF:
                k.add("mem-offset")          # ldp/stp
            elif x & 0x7F800000 == 0x11000000 and y & 0x7F800000 == 0x11000000 and x & 0xFFC003FF == y & 0xFFC003FF:
                k.add("add-imm")             # &ptr->field, or a size
            elif x & 0x1F800000 == 0x12800000 and y & 0x1F800000 == 0x12800000:
                k.add("mov-imm")             # constants: line numbers, sizes, flags
            else:
                k.add("other")
        key = "+".join(sorted(k))
        kinds[key] += 1
        if "mem-offset" in k:
            memfuncs.append(n)
    print("same-length differences by kind:", dict(kinds.most_common()))
    print(f"functions whose only visible change includes a moved load/store offset: {len(memfuncs)}")
    a._memfuncs = memfuncs
    for p in a.show:
        hits = [n for n in diff if n.startswith(p)]
        tot = [n for n in common if n.startswith(p)]
        print(f"  {p}*: {len(hits)} of {len(tot)} differ: {' '.join(hits[:60])}")
    if a.show:
        print("  moved-offset sample:", " ".join(a._memfuncs[:150]))
    if a.names:
        tally, differing = Counter(), []
        for n in open(a.names).read().split():
            if n in vf and n in bf:
                tally["identical" if vf[n] == bf[n] else "different"] += 1
                if vf[n] != bf[n]:
                    differing.append(f"{n}({len(vf[n])}/{len(bf[n])})")
            else:
                tally["not a function in both (data, or absent)"] += 1
        print(f"named symbols ({a.names}): {dict(tally)}")
        print("  different (vendor/built instruction count):", " ".join(differing))
    vonly = sorted({n for _, t, n in vs if t in "Tt"} - {STRIP.sub("", n) for _, _, n in bs} - {n for _, _, n in bs})
    print(f"function names only in the vendor image: {len([n for n in vonly if not STRIP.search(n)])}")


if __name__ == "__main__":
    main()
