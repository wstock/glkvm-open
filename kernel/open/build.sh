#!/bin/bash
# Build the open kernel for the GL-RM10: Rockchip's public develop-6.1 tree
# (Linux 6.1.172) with the patches in kernel/open/patches, and the AIC8800
# Wi-Fi driver from the chip maker's public source as external modules.
# No closed module loads into this kernel and none is needed: the video
# encoder driver is Rockchip's open one. Nothing here touches the KVM.
#
#   kernel/open/build.sh [tools|src|config|build|wifi|kmods|all]
#
# Work directory: $KWORK/open (KWORK default ~/glkvm-work/kernel); the
# toolchain and downloads are shared with kernel/build.sh.
# Result: $KWORK/open/build/arch/arm64/boot/{Image,dts/rockchip/rv1126bp-gl-rm10.dtb}
# and $KWORK/open/kmods/ (the Wi-Fi modules, stripped, with SHA256SUMS and the
# kernel release in RELEASE).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
KWORK=${KWORK:-$HOME/glkvm-work/kernel}
W=$KWORK/open
SRC=$W/linux
OUT=$W/build
DL=$KWORK/dl
TOOLS=$KWORK/tools

K_COMMIT=77168c8d5ab82399f65a80e9f807b50ba37cf483
K_URL=https://github.com/rockchip-linux/kernel/archive/$K_COMMIT/linux-$K_COMMIT.tar.gz
K_SHA256=aba6a6b4085e7a6692dd4f1116e9f4e135d2fca4d06cf3f4d4d4c42ba961c074
K_RELEASE=6.1.172

A_COMMIT=5562c254b0231be34588dc608ec28c4f1d613285
A_URL=https://github.com/radxa-pkg/aic8800/archive/$A_COMMIT/aic8800-$A_COMMIT.tar.gz
A_SHA256=a5d1dc573c07b23fa50fba653ae51da11e2d74e2ecfdd6d0a1cf6afa9a06be74
A_DRV=src/SDIO/driver_fw/driver/aic8800

TC_NAME=gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu
DEFCONFIG=rv1126bp_gl_rm10_defconfig
DTB=rockchip/rv1126bp-gl-rm10.dtb
JOBS=${JOBS:-$(nproc)}

BR_HOST=${BR_HOST:-$HOME/glkvm-work/output/host/bin}
export PATH=$TOOLS/bin:$TOOLS/$TC_NAME/bin:$PATH:$BR_HOST
export ARCH=arm64 CROSS_COMPILE=aarch64-none-linux-gnu-
export KBUILD_BUILD_USER=glkvm-open KBUILD_BUILD_HOST=build KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP=${KBUILD_BUILD_TIMESTAMP:-"Thu Jan  1 00:00:00 UTC 2026"}

say() { echo "== $*" >&2; }
die() { echo "kernel/open/build.sh: $*" >&2; exit 1; }
fetch() { # url sha256 dest
    [ -s "$3" ] || { curl -fL --retry 3 -o "$3.part" "$1" && mv "$3.part" "$3"; }
    echo "$2  $3" | sha256sum -c --quiet - || die "checksum mismatch: $3"
}
stamp() { # name files...: sha256 over what a stage was made from
    cat "$@" | sha256sum | cut -d' ' -f1
}

do_tools() { "$HERE/../build.sh" tools; }

do_src() {
    mkdir -p "$DL" "$W"
    local want; want=$(stamp "$HERE"/patches/*.patch <(echo "$K_COMMIT"))
    if [ "$(cat "$W/src.stamp" 2>/dev/null)" = "$want" ]; then say "source already patched"; return; fi
    say "kernel source $K_COMMIT"
    fetch "$K_URL" "$K_SHA256" "$DL/linux-$K_COMMIT.tar.gz"
    rm -rf "$SRC" "$W/src.stamp"; mkdir -p "$SRC"
    tar -C "$SRC" --strip-components=1 -xf "$DL/linux-$K_COMMIT.tar.gz"
    local p
    for p in "$HERE"/patches/*.patch; do
        say "apply $(basename "$p")"
        ( cd "$SRC" && git apply --check "$p" && git apply "$p" ) || die "does not apply: $p"
    done
    : > "$SRC/.scmversion"       # the release is exactly 6.1.172, no "+"
    echo "$want" > "$W/src.stamp"
}

do_config() {
    make -C "$SRC" O="$OUT" "$DEFCONFIG" >/dev/null
    "$SRC/scripts/kconfig/merge_config.sh" -m -O "$OUT" "$OUT/.config" "$HERE/rm10.config" >/dev/null
    make -C "$SRC" O="$OUT" olddefconfig >/dev/null
    # every option the fragment asks for must have survived olddefconfig
    local line bad=0
    while read -r line; do
        case "$line" in
        CONFIG_*=*) grep -qxF "$line" "$OUT/.config" || { echo "not set as asked: $line" >&2; bad=1; } ;;
        "# CONFIG_"*" is not set") o=${line#\# }; o=${o%% *}; ! grep -q "^$o=" "$OUT/.config" || { echo "still set: $o" >&2; bad=1; } ;;
        esac
    done < "$HERE/rm10.config"
    [ $bad = 0 ] || die "the configuration dropped options from rm10.config"
    [ "$(make -C "$SRC" O="$OUT" -s kernelrelease)" = "$K_RELEASE" ] || die "kernel release is not $K_RELEASE"
}

do_build() {
    make -C "$SRC" O="$OUT" -j"$JOBS" Image modules "$DTB" > "$W/build.log" 2>&1 ||
        { grep -E -B2 -A6 "error|Error" "$W/build.log" | head -60 >&2; die "kernel build failed, see $W/build.log"; }
    ls -l "$OUT/arch/arm64/boot/Image" "$OUT/arch/arm64/boot/dts/$DTB"
    strings -a "$OUT/arch/arm64/boot/Image" | grep '^Linux version' | head -n 1 || true
    sha256sum "$OUT/arch/arm64/boot/Image" "$OUT/arch/arm64/boot/dts/$DTB"
}

do_wifi() {
    fetch "$A_URL" "$A_SHA256" "$DL/aic8800-$A_COMMIT.tar.gz"
    rm -rf "$W/aic8800"; mkdir -p "$W/aic8800"
    tar -C "$W/aic8800" --strip-components=1 -xf "$DL/aic8800-$A_COMMIT.tar.gz"
    local p
    for p in "$HERE"/aic8800/*.patch; do
        ( cd "$W/aic8800" && git apply --check "$p" && git apply "$p" ) || die "does not apply: $p"
    done
    make -C "$OUT" M="$W/aic8800/$A_DRV" -j"$JOBS" \
        CONFIG_PLATFORM_ROCKCHIP2=y CONFIG_PLATFORM_UBUNTU=n CONFIG_AIC_WLAN_SUPPORT=m \
        CONFIG_AIC8800_WLAN_SUPPORT=m CONFIG_AIC8800_BTLPM_SUPPORT=m \
        CONFIG_AIC_FW_PATH='"/lib/firmware/aic8800D80"' modules > "$W/wifi.log" 2>&1 ||
        { grep -E -B2 -A6 "error" "$W/wifi.log" | head -40 >&2; die "Wi-Fi driver build failed, see $W/wifi.log"; }
}

do_kmods() {
    # Stripped of debug info and the build-id note, as in kernel/build.sh: the
    # same source then gives the same file in any work directory. The chip's
    # firmware and settings files (public, with the RM10's transmit power from
    # aic8800/0002) go beside them for the rootfs build.
    local d=$W/kmods f
    rm -rf "$d"; mkdir -p "$d/firmware"
    for f in $(find "$W/aic8800/$A_DRV" -name '*.ko' | sort); do
        "${CROSS_COMPILE}strip" --strip-debug --remove-section=.note.gnu.build-id -o "$d/$(basename "$f")" "$f"
    done
    [ -s "$d/aic8800_bsp.ko" ] && [ -s "$d/aic8800_fdrv.ko" ] || die "Wi-Fi modules not built"
    cp -p "$W/aic8800/src/SDIO/driver_fw/fw/aic8800D80/"* "$d/firmware/"
    echo "$K_RELEASE" > "$d/RELEASE"
    ( cd "$d" && sha256sum *.ko > SHA256SUMS && cat SHA256SUMS && ls firmware | wc -l )
}

case "${1:-all}" in
    tools) do_tools;; src) do_src;; config) do_config;; build) do_build;; wifi) do_wifi;; kmods) do_kmods;;
    all) do_tools; do_src; do_config; do_build; do_wifi; do_kmods;;
    *) die "usage: build.sh [tools|src|config|build|wifi|kmods|all]";;
esac
