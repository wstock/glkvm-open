#!/bin/sh
# verify-image.sh <rootfs.squashfs | rootfs.tar | unpacked-rootfs-dir>
#
# Static checks on a built glkvm-open rootfs; no device needed. Exit 0 only
# if every check passes. See scripts/verify_image.py for what is checked.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src=${1:?usage: verify-image.sh <rootfs.squashfs|rootfs.tar|dir>}
tmp=
cleanup() { [ -n "$tmp" ] && chmod -R u+rwX "$tmp" 2>/dev/null && rm -rf "$tmp"; return 0; }
trap cleanup EXIT
if [ -d "$src" ]; then
	root=$src
else
	tmp=$(mktemp -d)
	root=$tmp/rootfs
	case "$src" in
	*.tar) mkdir -p "$root" && tar -xf "$src" -C "$root" --no-same-owner --exclude='./dev/*' 2>/dev/null || true ;;
	*)     unsquashfs -q -n -no-xattrs -d "$root" "$src" >/dev/null 2>&1 || [ -d "$root/etc" ] ;;
	esac
	chmod -R u+rX "$root" 2>/dev/null || true
fi
exec python3 -I "$here/verify_image.py" "$root" "$here/.."
