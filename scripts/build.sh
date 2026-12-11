#!/bin/bash
# Build the glkvm-open rootfs from a clean checkout.
#
#   scripts/build.sh [--rebuild pkg[,pkg...]] [--clean] [--menuconfig]
#
# Environment:
#   GLKVM_WORK   build directory (Buildroot tree, downloads, output, and the
#                kernel build under kernel/). Default: ~/glkvm-work, the same
#                place kernel/build.sh and uboot/build.sh use. Keep it across
#                runs for incremental builds.
#   GLKVM_ALLOW_NO_KMODS=1   do not build or install our kernel modules: an
#                image without Wi-Fi or vendor-kernel USB extras.
#   GLKVM_POWEROFF_KEY / GLKVM_ADMIN_KEY / GLKVM_HTPASSWD / GLKVM_ROOT_HASH
#                build inputs; default to files in <repo>/inputs (see its README).
#   GLKVM_SITE   directory of site settings baked into the image; defaults to
#                <repo>/inputs/site when that exists.
#   GLKVM_ALLOW_UNPROVISIONED=1   build a test image without them.
#   GLKVM_JOBS   parallel jobs (default: all cores).
#
#                GLKVM_HTPASSWD=locked bakes a placeholder nobody can log in with.
#
# Result: <repo>/output/rootfs.squashfs, rootfs.tar (numeric owners; the form
# the pivot boot and the chroot test use), BUILD-INFO.txt
#
# This is a heavy build (toolchain included, and on the first run the kernel
# whose modules the image carries): give it a real build host.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
WORK=${GLKVM_WORK:-$HOME/glkvm-work}
OUT=$REPO/output
JOBS=${GLKVM_JOBS:-$(nproc)}
# shellcheck source=/dev/null
. "$REPO/buildroot.pin"

rebuild=() clean=0 menuconfig=0
while [ $# -gt 0 ]; do
	case "$1" in
	--rebuild)
		[[ ${2:-} =~ ^[[:alnum:]][[:alnum:]_.+-]*(,[[:alnum:]][[:alnum:]_.+-]*)*$ ]] ||
			{ echo "expected --rebuild pkg[,pkg...]" >&2; exit 2; }
		IFS=, read -ra packages <<< "$2"
		rebuild+=("${packages[@]}")
		shift 2 ;;
	--clean) clean=1; shift ;;
	--menuconfig) menuconfig=1; shift ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

say() { printf '\n== %s\n' "$*"; }
die() { echo "build.sh: $*" >&2; exit 1; }

fetch() { # url sha256 dest
	if [ ! -s "$3" ] || [ "$(sha256sum "$3" | cut -d' ' -f1)" != "$2" ]; then
		rm -f "$3"
		wget -q -O "$3.part" "$1" || curl -fsSL -o "$3.part" "$1" || die "download failed: $1"
		mv "$3.part" "$3"
	fi
	[ "$(sha256sum "$3" | cut -d' ' -f1)" = "$2" ] || die "sha256 mismatch for $3"
}

mkdir -p "$WORK/dl" "$WORK/hosttools/bin" "$OUT"
export PATH="$WORK/hosttools/bin:$PATH"

# --- host tools Buildroot wants and a minimal build host may lack
for t in make gcc g++ patch perl tar unzip rsync bc file wget sed awk; do
	command -v "$t" >/dev/null || die "build host is missing '$t'"
done
if ! command -v cpio >/dev/null; then
	say "no cpio on this host: building GNU cpio into $WORK/hosttools"
	fetch "$CPIO_URL" "$CPIO_SHA256" "$WORK/dl/cpio.tar.gz"
	rm -rf "$WORK/cpio-src" && mkdir -p "$WORK/cpio-src"
	tar -xzf "$WORK/dl/cpio.tar.gz" -C "$WORK/cpio-src" --strip-components=1
	( cd "$WORK/cpio-src" && ./configure --prefix="$WORK/hosttools" --disable-nls >/dev/null \
		&& make -j"$JOBS" >/dev/null && make install >/dev/null ) || die "cpio build failed"
fi

# --- Buildroot, pinned
BR=$WORK/buildroot-$BUILDROOT_VERSION
if [ ! -f "$BR/Makefile" ]; then
	say "fetching Buildroot $BUILDROOT_VERSION"
	fetch "$BUILDROOT_URL" "$BUILDROOT_SHA256" "$WORK/dl/buildroot-$BUILDROOT_VERSION.tar.xz"
	rm -rf "$BR.tmp" && mkdir -p "$BR.tmp"
	tar -xJf "$WORK/dl/buildroot-$BUILDROOT_VERSION.tar.xz" -C "$BR.tmp" --strip-components=1
	mv "$BR.tmp" "$BR"
fi
# Fixes to Buildroot itself that its pinned release does not have yet
# (br-patches/, each says when it goes away). Applied once per tree; a patch
# that no longer applies after a Buildroot bump stops the build, so it is
# looked at and dropped on purpose.
for p in "$REPO"/br-patches/*.patch; do
	[ -e "$p" ] || continue
	h=$(sha256sum < "$p" | cut -d' ' -f1)
	grep -qx "$h  $(basename "$p")" "$BR/.glkvm-patches" 2>/dev/null && continue
	say "Buildroot fix: $(basename "$p")"
	patch -d "$BR" -p1 -F0 -N --dry-run < "$p" >/dev/null ||
		die "br-patches/$(basename "$p") does not apply to Buildroot $BUILDROOT_VERSION: drop it if this release has the fix"
	patch -d "$BR" -p1 -F0 -N -s < "$p"
	echo "$h  $(basename "$p")" >> "$BR/.glkvm-patches"
done

# --- build inputs
pick() { # env-name default-file
	local v=${!1:-}
	if [ -z "$v" ] && [ -r "$REPO/inputs/$2" ]; then v=$REPO/inputs/$2; fi
	printf '%s' "$v"
}
GLKVM_POWEROFF_KEY=$(pick GLKVM_POWEROFF_KEY poweroff_key.pub)
GLKVM_ADMIN_KEY=$(pick GLKVM_ADMIN_KEY admin_key.pub)
GLKVM_ADMIN_KEY2=$(pick GLKVM_ADMIN_KEY2 admin_key2.pub)
if [ "${GLKVM_HTPASSWD:-}" != locked ]; then GLKVM_HTPASSWD=$(pick GLKVM_HTPASSWD htpasswd); fi
if [ -z "${GLKVM_ROOT_HASH:-}" ] && [ -r "$REPO/inputs/root_hash" ]; then
	GLKVM_ROOT_HASH=$(head -n 1 "$REPO/inputs/root_hash")
fi
if [ -z "${GLKVM_SITE:-}" ] && [ -d "$REPO/inputs/site" ]; then GLKVM_SITE=$REPO/inputs/site; fi
export GLKVM_SITE="${GLKVM_SITE:-}"
commit=$(git -C "$REPO" rev-parse --short=12 HEAD 2>/dev/null || echo nogit)
dirty=
if [[ -n $(git -C "$REPO" status --porcelain --untracked-files=no 2>/dev/null) ]]; then dirty=-dirty; fi
GLKVM_VERSION=${GLKVM_VERSION:-$commit$dirty}
GLKVM_BUILD_EPOCH=${GLKVM_BUILD_EPOCH:-$(git -C "$REPO" log -1 --format=%ct 2>/dev/null || date +%s)}
GLKVM_KMODS=${GLKVM_KMODS:-$WORK/kernel/kmods}
GLKVM_KMODS_OPEN=${GLKVM_KMODS_OPEN:-$WORK/kernel/open/kmods}
export GLKVM_KMODS GLKVM_KMODS_OPEN GLKVM_ALLOW_NO_KMODS="${GLKVM_ALLOW_NO_KMODS:-0}"
export GLKVM_POWEROFF_KEY GLKVM_ADMIN_KEY GLKVM_ADMIN_KEY2 GLKVM_HTPASSWD GLKVM_ROOT_HASH="${GLKVM_ROOT_HASH:-}" \
	GLKVM_VERSION GLKVM_BUILD_EPOCH GLKVM_ALLOW_UNPROVISIONED="${GLKVM_ALLOW_UNPROVISIONED:-0}"

O=$WORK/output
mk() { make -C "$BR" O="$O" BR2_EXTERNAL="$REPO/br-external" BR2_DL_DIR="$WORK/dl" "$@"; }

[ "$clean" = 1 ] && { say "removing $O"; rm -rf "$O"; }

# Buildroot refuses to run with a PATH holding spaces or '.' (WSL adds Windows dirs).
PATH=$(printf '%s' "$PATH" | tr ':' '\n' | grep -v -e ' ' -e '^/mnt/' -e '^\.$' -e '^$' | paste -sd:)
export PATH
unset PERL_MM_OPT CFLAGS CXXFLAGS LDFLAGS CC CXX LD_LIBRARY_PATH 2>/dev/null || true

say "configuring (glkvm_rm10_defconfig)"
mk glkvm_rm10_defconfig >/dev/null
[ "$menuconfig" = 1 ] && { mk menuconfig; exit 0; }

for p in "${rebuild[@]}"; do say "dirclean $p"; mk "$p-dirclean"; done

# --- our kernel modules (USB serial and network functions, Wi-Fi driver).
# post-build.sh installs them and refuses any that differs from its pin, so
# settle this now and not after an hour of Buildroot.
kmods_ok() { # every pinned module present with the pinned hash
	[ -d "$GLKVM_KMODS" ] && ( cd "$GLKVM_KMODS" && sha256sum -c --quiet "$REPO/kernel/kmods.sha256" >/dev/null 2>&1 )
}
if [ "$GLKVM_ALLOW_NO_KMODS" != 1 ] && ! kmods_ok; then
	[ "$GLKVM_KMODS" = "$WORK/kernel/kmods" ] || die "GLKVM_KMODS=$GLKVM_KMODS does not hold the modules pinned in kernel/kmods.sha256"
	say "kernel modules are not built yet: building the kernel (kernel/build.sh modules, log: $WORK/kernel-modules.log)"
	# the kernel build wants bison (with m4) and lz4; take Buildroot's own where the host has none
	command -v bison >/dev/null || mk host-bison >"$WORK/host-tools.log" 2>&1 || die "could not build bison, see $WORK/host-tools.log"
	command -v lz4 >/dev/null || mk host-lz4 >>"$WORK/host-tools.log" 2>&1 || die "could not build lz4, see $WORK/host-tools.log"
	if ! KWORK=$WORK/kernel BR_HOST=$O/host/bin "$REPO/kernel/build.sh" modules >"$WORK/kernel-modules.log" 2>&1; then
		tail -n 30 "$WORK/kernel-modules.log" >&2
		die "kernel module build failed. To build without them (no vendor-kernel USB extras, no Wi-Fi): GLKVM_ALLOW_NO_KMODS=1 scripts/build.sh"
	fi
	if ! kmods_ok; then
		( cd "$GLKVM_KMODS" && sha256sum -c "$REPO/kernel/kmods.sha256" ) >&2 || true
		die "the modules just built differ from kernel/kmods.sha256. If that is intended (changed kernel source, config or compiler), copy $GLKVM_KMODS/SHA256SUMS over kernel/kmods.sha256 and run again"
	fi
fi

# --- the open kernel's modules (kernel/open): the same, for the second kernel
okmods_ok() {
	[ -s "$GLKVM_KMODS_OPEN/firmware/fmacfw_8800d80_u02.bin" ] &&
		[ "$(cat "$GLKVM_KMODS_OPEN/RELEASE" 2>/dev/null)" = 6.1.172 ] &&
		( cd "$GLKVM_KMODS_OPEN" && sha256sum -c --quiet "$REPO/kernel/open/kmods.sha256" >/dev/null 2>&1 )
}
if [ "$GLKVM_ALLOW_NO_KMODS" != 1 ] && ! okmods_ok; then
	[ "$GLKVM_KMODS_OPEN" = "$WORK/kernel/open/kmods" ] || die "GLKVM_KMODS_OPEN=$GLKVM_KMODS_OPEN is missing the expected release, firmware or pinned open modules"
	say "open kernel modules are not built yet: building the open kernel (kernel/open/build.sh, log: $WORK/kernel-open.log)"
	command -v bison >/dev/null || mk host-bison >"$WORK/host-tools.log" 2>&1 || die "could not build bison, see $WORK/host-tools.log"
	command -v lz4 >/dev/null || mk host-lz4 >>"$WORK/host-tools.log" 2>&1 || die "could not build lz4, see $WORK/host-tools.log"
	if ! KWORK=$WORK/kernel BR_HOST=$O/host/bin "$REPO/kernel/open/build.sh" all >"$WORK/kernel-open.log" 2>&1; then
		tail -n 30 "$WORK/kernel-open.log" >&2
		die "open kernel build failed"
	fi
	if ! okmods_ok; then
		( cd "$GLKVM_KMODS_OPEN" && sha256sum -c "$REPO/kernel/open/kmods.sha256" ) >&2 || true
		die "the open kernel modules just built differ from kernel/open/kmods.sha256. If that is intended, copy $GLKVM_KMODS_OPEN/SHA256SUMS over kernel/open/kmods.sha256 and run again"
	fi
fi

say "building with $JOBS jobs (log: $WORK/build.log)"
if ! mk -j"$JOBS" >"$WORK/build.log" 2>&1; then
	echo "---- last 80 lines of $WORK/build.log" >&2
	tail -n 80 "$WORK/build.log" >&2
	die "Buildroot build failed"
fi

sq=$O/images/rootfs.squashfs
[ -s "$sq" ] || die "no rootfs.squashfs produced"
size=$(stat -c %s "$sq")
[ "$size" -le $((1024 * 1024 * 1024)) ] || die "rootfs.squashfs is $size bytes: larger than the 1 GiB rootfs partition"

cp -f "$sq" "$OUT/rootfs.squashfs"
cp -f "$O/images/rootfs.tar" "$OUT/rootfs.tar"
{
	echo "glkvm-open $GLKVM_VERSION"
	echo "built: $(date -u '+%Y-%m-%d %H:%M:%S') UTC on $(uname -srm)"
	echo "buildroot: $BUILDROOT_VERSION"
	echo "build epoch (clock floor): $GLKVM_BUILD_EPOCH"
	echo "site settings: $(cd "$O/target/etc/glkvm-open/site" 2>/dev/null && find . -maxdepth 1 -type f -printf '%f\n' | sort | paste -sd' ' | grep . || echo none)"
	echo "provisioned: $([ -e "$O/target/etc/glkvm-open/UNPROVISIONED" ] && echo "NO (test image)" || echo yes)"
	echo "rootfs.squashfs: $size bytes ($((size / 1024 / 1024)) MiB), sha256 $(sha256sum "$sq" | cut -d' ' -f1)"
	echo
	echo "packages:"
	mk -s --no-print-directory show-info 2>/dev/null \
		| python3 -c 'import json,sys
d=json.load(sys.stdin)
for n,p in sorted(d.items()):
    if p.get("type")=="target" and not p.get("virtual"): print("  %-28s %s" % (n, p.get("version","")))' \
		2>/dev/null || echo "  (show-info unavailable)"
} > "$OUT/BUILD-INFO.txt"

say "verifying the image"
"$REPO/scripts/verify-image.sh" "$OUT/rootfs.squashfs" | tee "$OUT/VERIFY.txt"

say "done: $OUT/rootfs.squashfs ($((size / 1024 / 1024)) MiB)"
