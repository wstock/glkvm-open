#!/bin/bash
# Build a GL-RM10 kernel from public source on the build host.
# Nothing here touches the KVM. See kernel/README.md.
#
#   kernel/build.sh [tools|src|bump|patch|config|build|check|kmods|modules|all]
#
#   modules   everything the rootfs build needs and nothing else: tools, src,
#             bump, patch, config, build, kmods (scripts/build.sh runs this
#             itself when the modules are not there yet)
#   all       the same without kmods, plus `check` against the vendor's closed
#             modules, which you have to supply (see README.md)
#
# Work directory (sources, toolchain, objects): $KWORK, default ~/glkvm-work/kernel.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
KWORK=${KWORK:-$HOME/glkvm-work/kernel}
SRC=$KWORK/linux
OUT=$KWORK/build
DL=$KWORK/dl
TOOLS=$KWORK/tools

# GL.iNet's published tree: 6.1.118 + Rockchip BSP + RM10 board files.
GL_REPO=https://github.com/gl-inet/kernel-6.1
GL_COMMIT=72f030f46063a2b69395f73d0ac9d28081dd0dfc

BASE_SUBLEVEL=118
TARGET_SUBLEVEL=141        # the vendor modules' vermagic: "6.1.141 SMP mod_unload aarch64"

# The compiler the vendor kernel was built with (from its version string).
TC_NAME=gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu
TC_URL=https://developer.arm.com/-/media/Files/downloads/gnu-a/10.3-2021.07/binrel/$TC_NAME.tar.xz
TC_SHA256=1e33d53dea59c8de823bbdfe0798280bdcd138636c7060da9d77a97ded095a84
FLEX_URL=https://github.com/westes/flex/releases/download/v2.6.4/flex-2.6.4.tar.gz
FLEX_SHA256=e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995

DEFCONFIG=${DEFCONFIG:-rv1126bp_gl_rm10_defconfig}
DTB=${DTB:-rockchip/rv1126bp-gl-rm10.dtb}
JOBS=${JOBS:-$(nproc)}

# Buildroot's host tools (bison, m4, lz4) from the userland build, if present.
BR_HOST=${BR_HOST:-$HOME/glkvm-work/output/host/bin}
export PATH=$TOOLS/bin:$TOOLS/$TC_NAME/bin:$PATH:$BR_HOST
export ARCH=arm64 CROSS_COMPILE=aarch64-none-linux-gnu-
# Same banner fields every time; the vendor's own are "vscode@ad634294c0db", "#1 SMP <date>".
export KBUILD_BUILD_USER=glkvm-open KBUILD_BUILD_HOST=build KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP=${KBUILD_BUILD_TIMESTAMP:-"Thu Jan  1 00:00:00 UTC 2026"}

say() { echo "== $*" >&2; }
die() { echo "kernel/build.sh: $*" >&2; exit 1; }
fetch() { # url sha256 dest
    [ -s "$3" ] || curl -fL --retry 3 -o "$3.part" "$1" && { [ -s "$3" ] || mv "$3.part" "$3"; }
    echo "$2  $3" | sha256sum -c --quiet - || die "checksum mismatch: $3"
}

do_tools() {
    mkdir -p "$DL" "$TOOLS/bin"
    if [ ! -x "$TOOLS/$TC_NAME/bin/${CROSS_COMPILE}gcc" ]; then
        say "toolchain $TC_NAME"
        fetch "$TC_URL" "$TC_SHA256" "$DL/$TC_NAME.tar.xz"
        tar -C "$TOOLS" -xf "$DL/$TC_NAME.tar.xz"
    fi
    if ! command -v flex >/dev/null; then
        say "flex 2.6.4 (not on this host, no root to install it)"
        fetch "$FLEX_URL" "$FLEX_SHA256" "$DL/flex-2.6.4.tar.gz"
        rm -rf "$KWORK/flex-2.6.4"; tar -C "$KWORK" -xf "$DL/flex-2.6.4.tar.gz"
        ( cd "$KWORK/flex-2.6.4" && ./configure --prefix="$TOOLS" --disable-nls --disable-shared >/dev/null \
          && make -j"$JOBS" >/dev/null && make install >/dev/null )
    fi
    for t in flex bison bc openssl "${CROSS_COMPILE}gcc"; do command -v "$t" >/dev/null || die "missing tool: $t"; done
    "${CROSS_COMPILE}gcc" --version | head -1
}

do_src() {
    if [ ! -d "$SRC/.git" ]; then
        say "fetch $GL_REPO at $GL_COMMIT"
        # the pinned commit by name: the branch head moves with every vendor sync
        git init -q "$SRC"
        git -C "$SRC" remote add origin "$GL_REPO"
        git -C "$SRC" fetch -q --depth 1 origin "$GL_COMMIT" || { rm -rf "$SRC"; die "cannot fetch $GL_COMMIT from $GL_REPO"; }
        git -C "$SRC" checkout -q FETCH_HEAD
    fi
    local head; head=$(git -C "$SRC" rev-parse HEAD)
    [ "$head" = "$GL_COMMIT" ] || die "source is $head, expected $GL_COMMIT (a new vendor sync: review before building)"
    echo "$head"
}

do_bump() {
    # Bring 6.1.118 to 6.1.141 with kernel.org's incremental patches. -F0: with
    # fuzz a hunk can land in the wrong place in vendor-modified files.
    local cur; cur=$(sed -n 's/^SUBLEVEL = //p' "$SRC/Makefile")
    [ "$cur" = "$TARGET_SUBLEVEL" ] && { say "already at 6.1.$cur"; return; }
    [ "$cur" = "$BASE_SUBLEVEL" ] || die "tree is at 6.1.$cur, expected $BASE_SUBLEVEL or $TARGET_SUBLEVEL"
    mkdir -p "$DL/incr" "$KWORK/rejects"
    ( cd "$DL/incr" && curl -fsSLO https://cdn.kernel.org/pub/linux/kernel/v6.x/incr/sha256sums.asc )
    local v p
    for v in $(seq $((BASE_SUBLEVEL + 1)) "$TARGET_SUBLEVEL"); do
        p=patch-6.1.$((v - 1))-$v.xz
        [ -s "$DL/incr/$p" ] || curl -fsSL -o "$DL/incr/$p" "https://cdn.kernel.org/pub/linux/kernel/v6.x/incr/$p"
        ( cd "$DL/incr" && grep " $p\$" sha256sums.asc | sha256sum -c --quiet - ) || die "checksum: $p"
        xz -dc "$DL/incr/$p" | ( cd "$SRC" && patch -p1 -F0 -N -s --no-backup-if-mismatch ) \
            || echo "rejects in 6.1.$v" >&2
    done
    ( cd "$SRC" && find . -name '*.rej' | sort ) > "$KWORK/rejects/list.txt"
    say "$(wc -l < "$KWORK/rejects/list.txt") reject files, list in $KWORK/rejects/list.txt"
}

do_patch() {
    # Patches stack on the same files, so "is it applied" is a record, not a
    # reverse-apply test.
    local p applied=$KWORK/applied-patches
    touch "$applied"
    for p in "$HERE"/patches/*.patch; do
        [ -e "$p" ] || continue
        if grep -qx "$(sha256sum < "$p" | cut -d' ' -f1)  $(basename "$p")" "$applied"; then
            say "already applied: $(basename "$p")"
        elif grep -q "  $(basename "$p")\$" "$applied"; then
            die "$(basename "$p") changed since it was applied: start from a fresh tree (rm -rf $SRC $applied)"
        else
            ( cd "$SRC" && git apply --check "$p" ) || die "does not apply: $p"
            say "apply $(basename "$p")"; ( cd "$SRC" && git apply "$p" )
            echo "$(sha256sum < "$p" | cut -d' ' -f1)  $(basename "$p")" >> "$applied"
        fi
    done
    ( cd "$SRC" && find . -name '*.rej' -delete -o -name '*.orig' -delete )
    # setlocalversion would append "+" (dirty tree): the release must be exactly 6.1.141.
    : > "$SRC/.scmversion"
}

do_config() {
    make -C "$SRC" O="$OUT" "$DEFCONFIG" >/dev/null
    if [ -s "$HERE/config.fragment" ]; then
        "$SRC/scripts/kconfig/merge_config.sh" -m -O "$OUT" "$OUT/.config" "$HERE/config.fragment" >/dev/null
    fi
    make -C "$SRC" O="$OUT" olddefconfig >/dev/null
    make -C "$SRC" O="$OUT" -s kernelrelease
}

do_build() {
    make -C "$SRC" O="$OUT" -j"$JOBS" Image modules "$DTB" 2>&1 | tee "$KWORK/build.log" | grep -E "error|Error|warning: .*(undefined|implicit)|^  (LD|OBJCOPY) +(vmlinux|arch/arm64/boot/Image)" || true
    [ -s "$OUT/arch/arm64/boot/Image" ] || die "no Image, see $KWORK/build.log"
    ls -l "$OUT/arch/arm64/boot/Image" "$OUT/arch/arm64/boot/dts/$DTB" "$OUT/Module.symvers"
    # no -m1: grep leaving early kills strings with SIGPIPE, and under pipefail
    # that ended the script here before the next stage
    strings -a "$OUT/arch/arm64/boot/Image" | grep '^Linux version' | head -n 1 || true
}

do_kmods() {
    # The modules the rootfs carries (post-build.sh copies $KWORK/kmods): our
    # own builds of the gadget functions and of the in-tree aic8800 Wi-Fi
    # driver. Debug info stripped, and the build-id note with it: that id is a
    # hash over the debug info, which names the build directory, so with it
    # the same source gave different files in every work directory and the
    # pins in kmods.sha256 only held on one machine. Without it the modules
    # are byte-identical wherever they are built (checked at two paths). The
    # list with hashes goes beside them.
    local d=$KWORK/kmods m f
    rm -rf "$d"; mkdir -p "$d"
    for m in drivers/usb/gadget/function/u_serial drivers/usb/gadget/function/usb_f_acm \
             drivers/usb/gadget/function/usb_f_ncm \
             drivers/net/wireless/aic8800/aic8800_bsp/aic8800_bsp \
             drivers/net/wireless/aic8800/aic8800_fdrv/aic8800_fdrv; do
        f=$OUT/$m.ko
        [ -s "$f" ] || die "module not built: $m.ko"
        "${CROSS_COMPILE}strip" --strip-debug --remove-section=.note.gnu.build-id -o "$d/$(basename "$f")" "$f"
    done
    ( cd "$d" && sha256sum *.ko > SHA256SUMS && cat SHA256SUMS )
    sha256sum "$OUT/arch/arm64/boot/Image"
}

do_check() {
    # Vendor modules: directory of the closed .ko files (never in git).
    python3 -I "$HERE/check_modules.py" --build "$OUT" --modules "${VENDOR_KO:-$KWORK/vendor-ko}" \
        ${VENDOR_IMAGE:+--vendor-image "$VENDOR_IMAGE"} --nm "${CROSS_COMPILE}nm" --readelf "${CROSS_COMPILE}readelf"
}

case "${1:-all}" in
    tools) do_tools;; src) do_src;; bump) do_bump;; patch) do_patch;;
    config) do_config;; build) do_build;; check) do_check;; kmods) do_kmods;;
    modules) do_tools; do_src; do_bump; do_patch; do_config; do_build; do_kmods;;
    all) do_tools; do_src; do_bump; do_patch; do_config; do_build; do_check;;
    *) die "usage: build.sh [tools|src|bump|patch|config|build|check|kmods|modules|all]";;
esac
