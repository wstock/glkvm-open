#!/bin/sh
# verify-image.sh <rootfs.squashfs | rootfs.tar | unpacked-rootfs-dir>
#
# Static checks on a built glkvm-open rootfs; no device needed. Exit 0 only
# if every check passes. See scripts/verify_image.py for what is checked.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src=${1:?usage: verify-image.sh <rootfs.squashfs|rootfs.tar|dir>}
tmp=
cleanup() {
	if [ -n "$tmp" ]; then
		chmod -R u+rwX "$tmp" 2>/dev/null || true
		rm -rf "$tmp"
	fi
}
trap cleanup EXIT
if [ -d "$src" ]; then
	root=$src
else
	tmp=$(mktemp -d)
	root=$tmp/rootfs
	# Skip device nodes on unprivileged hosts. Any extraction error
	# could otherwise leave a partial tree for the verifier.
	case "$src" in
	*.tar) mkdir -p "$root"; tar -xf "$src" -C "$root" --no-same-owner --exclude='./dev/*' --exclude='dev/*' ;;
	*)     unsquashfs -q -n -no-xattrs -d "$root" -excludes "$src" 'dev/*' ;;
	esac
	chmod -R u+rX "$root" 2>/dev/null || true
fi
python3 -I "$here/verify_image.py" "$root" "$here/.."
