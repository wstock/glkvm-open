#!/bin/bash
# Build U-Boot proper for the GL-RM10 from Rockchip's public tree, on the build host.
# Nothing here touches the KVM. See uboot/README.md.
#   uboot/build.sh            -> $UWORK/build/u-boot-nodtb.bin
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
UWORK=${UWORK:-$HOME/glkvm-work/uboot}
SRC=$UWORK/u-boot
REPO=https://github.com/rockchip-linux/u-boot
COMMIT=1c535d65b8509f388d09e49fb6961f49fda35a1d      # next-dev, 2026-07-28
TC=$HOME/glkvm-work/kernel/tools                     # toolchain fetched by kernel/build.sh tools
export PATH=$TC/bin:$TC/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/bin:$PATH:$HOME/glkvm-work/output/host/bin
export ARCH=arm CROSS_COMPILE=aarch64-none-linux-gnu-
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1767225600}
[ -d "$SRC/.git" ] || git clone -b next-dev "$REPO" "$SRC"
git -C "$SRC" checkout -q -f "$COMMIT"
git -C "$SRC" clean -qfd
for p in "$HERE"/patches/*.patch; do patch -d "$SRC" -p1 -F0 < "$p"; done
rm -rf "$UWORK/build"
make -C "$SRC" O="$UWORK/build" rv1126b_defconfig >/dev/null
make -C "$SRC" O="$UWORK/build" -j"$(nproc)" ${GLKVM_KCFLAGS:+KCFLAGS="$GLKVM_KCFLAGS"} u-boot-nodtb.bin u-boot.dtb 2>&1 | tail -3
ls -l "$UWORK/build/u-boot-nodtb.bin"; sha256sum "$UWORK/build/u-boot-nodtb.bin"
strings -a "$UWORK/build/u-boot-nodtb.bin" | grep '^U-Boot 20' | head -1 || true
