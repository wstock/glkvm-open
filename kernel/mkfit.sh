#!/bin/bash
# Pack a kernel built by kernel/build.sh into test FITs for the RM10's `recovery`
# partition (32 MiB at LBA 0x18000). Writes nothing to any device.
#
#   kernel/mkfit.sh IMAGE VENDOR_UNPACKED_DIR [OUT_DIR]
#
# IMAGE                arch/arm64/boot/Image from the build
# VENDOR_UNPACKED_DIR  holds boot.img and recovery.img from GL.iNet's official
#                      RM10 1.10.3 firmware (never in git)
# OUT_DIR              default output/kernel (gitignored)
#
# Both FITs carry our kernel with the VENDOR device tree and the VENDOR resource
# image (which holds rk-kernel.dtb, the copy U-Boot itself reads for the reset key).
# Names: recovery-test-$TAG_A.img / recovery-test-$TAG_B.img (defaults a, b; an
# empty TAG_B skips the second).
#   recovery-test-a.img  the vendor boot FIT's layout: fdt, kernel, resource
#   recovery-test-b.img  the vendor recovery FIT's layout: fdt, kernel, ramdisk,
#                        resource, in case U-Boot wants a ramdisk in recovery mode.
#                        The ramdisk is an initramfs with no /init, so the kernel
#                        falls through to root= from the device tree as in (a).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 2 ] || { sed -n '2,20p' "$0"; exit 2; }
IMAGE=$1 VENDOR=$2 OUT=${3:-$HERE/../output/kernel}
FIT="python3 -I $HERE/fit.py"
PART_BYTES=$((0x10000 * 512))
mkdir -p "$OUT"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

file -b "$IMAGE" | grep -q 'ARM64 boot executable Image' || { echo "not an arm64 Image: $IMAGE" >&2; exit 1; }
[ "$(strings -a "$IMAGE" | grep -c '^Linux version 6\.1\.141 ')" -ge 1 ] || { echo "Image is not 6.1.141" >&2; exit 1; }
for f in boot.img recovery.img; do $FIT info "$VENDOR/$f" >/dev/null || { echo "vendor $f fails its own hashes" >&2; exit 1; }; done

# vendor boot resource, for both variants
python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import fit
blob = open(sys.argv[2], "rb").read()
_, imgs = fit.images(blob)
open(sys.argv[3], "wb").write(next(i["data"] for i in imgs if i["name"] == "resource"))
' "$HERE" "$VENDOR/boot.img" "$T/resource"

# initramfs without /init: one empty directory, newc cpio, gzip, no timestamps
python3 -I -c '
import gzip, sys
def ent(name, mode, nlink):
    n = name.encode() + b"\0"
    h = "070701" + "".join("%08X" % v for v in (0, mode, 0, 0, nlink, 0, 0, 0, 0, 0, 0, len(n), 0))
    b = h.encode() + n
    return b + b"\0" * (-len(b) % 4)
cpio = ent("dev", 0o040755, 2) + ent("TRAILER!!!", 0, 1)
cpio += b"\0" * (-len(cpio) % 512)
open(sys.argv[1], "wb").write(gzip.compress(cpio, 9, mtime=0))
' "$T/ramdisk"

TAG_A=${TAG_A-a} TAG_B=${TAG_B-b}
made=recovery-test-$TAG_A.img
$FIT build --template "$VENDOR/boot.img" --out "$OUT/recovery-test-$TAG_A.img" --max-size $PART_BYTES \
    --set kernel="$IMAGE"
if [ -n "$TAG_B" ]; then
    made="$made recovery-test-$TAG_B.img"
    $FIT build --template "$VENDOR/recovery.img" --out "$OUT/recovery-test-$TAG_B.img" --max-size $PART_BYTES \
        --set kernel="$IMAGE" --set ramdisk="$T/ramdisk" --set resource="$T/resource"
fi

for f in $made; do
    $FIT info "$OUT/$f"
done
echo "== structure against the vendor FIT each was modelled on"
$FIT diff "$VENDOR/boot.img" "$OUT/recovery-test-$TAG_A.img"
[ -z "$TAG_B" ] || $FIT diff "$VENDOR/recovery.img" "$OUT/recovery-test-$TAG_B.img"
( cd "$OUT" && sha256sum recovery-test-*.img > SHA256SUMS && cat SHA256SUMS )
