#!/bin/bash
# Pack the open kernel (kernel/open/build.sh) into a FIT for the RM10's
# `recovery` slot (test, 32 MiB at LBA 0x18000) or `boot` (LBA 0x8000).
# Writes nothing to any device.
#
#   kernel/open/mkfit.sh IMAGE DTB VENDOR_BOOT_IMG OUT
#
# The FIT keeps the layout of the vendor's boot image (fdt, kernel, resource;
# external data, sha256 per image) with our kernel and OUR device tree, in
# both places it lives: the FIT's fdt image, and rk-kernel.dtb inside the
# resource image. The second is the one that counts: U-Boot hands the kernel
# rk-kernel.dtb (kernel/rsce.py), and the open kernel's drivers bind to names
# the vendor's device tree does not have. The bitmaps in the resource image
# stay the vendor's.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
[ $# -eq 4 ] || { sed -n '2,14p' "$0"; exit 2; }
IMAGE=$1 DTB=$2 VENDOR=$3 OUT=$4
FIT="python3 -I $HERE/../fit.py"
file -b "$IMAGE" | grep -q 'ARM64 boot executable Image' || { echo "not an arm64 Image: $IMAGE" >&2; exit 1; }
[ "$(strings -a "$IMAGE" | grep -c '^Linux version 6\.1\.172 ')" -ge 1 ] || { echo "Image is not 6.1.172" >&2; exit 1; }
[ "$(head -c 4 "$DTB" | xxd -p)" = d00dfeed ] || { echo "not a device tree blob: $DTB" >&2; exit 1; }
$FIT info "$VENDOR" >/dev/null || { echo "vendor image fails its own hashes" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
import fit
_, imgs = fit.images(open(sys.argv[2], "rb").read())
open(sys.argv[3], "wb").write(next(i["data"] for i in imgs if i["name"] == "resource"))
' "$HERE/.." "$VENDOR" "$T/resource.vendor"
python3 -I "$HERE/../rsce.py" replace "$T/resource.vendor" rk-kernel.dtb "$DTB" "$T/resource"
$FIT build --template "$VENDOR" --out "$OUT" --max-size $((0x10000 * 512)) \
    --set kernel="$IMAGE" --set fdt="$DTB" --set resource="$T/resource"
$FIT info "$OUT"
sha256sum "$OUT"
