#!/bin/sh
# blobs.sh extract <manifest> <rootfs.squashfs> <outdir> <unsquashfs> <set>...
# blobs.sh install <manifest> <extracted-dir> <target-dir> <set>...
# Every file is checked against its sha256 pin; any mismatch fails the build.
set -eu
mode=$1 manifest=$2
wanted() { # $1 = set name; rest = enabled sets
	s=$1; shift
	for w in "$@"; do [ "$w" = "$s" ] && return 0; done
	return 1
}
case "$mode" in
extract)
	img=$3 out=$4 unsq=$5; shift 5
	list=$(mktemp)
	grep -v '^#' "$manifest" | while read -r set _mode _sha path; do
		[ -n "$set" ] || continue
		if wanted "$set" "$@"; then echo "$path"; fi
	done > "$list"
	rm -rf "$out"
	"$unsq" -q -n -no-xattrs -d "$out" -e "$list" "$img" >/dev/null
	rm -f "$list"
	;;
install)
	src=$3 dst=$4; shift 4
	grep -v '^#' "$manifest" | while read -r set fmode sha path; do
		[ -n "$set" ] || continue
		wanted "$set" "$@" || continue
		got=$(sha256sum "$src/$path" | cut -d' ' -f1)
		if [ "$got" != "$sha" ]; then
			echo "glkvm-blobs: sha256 mismatch for $path" >&2
			echo "  pinned $sha" >&2
			echo "  got    $got" >&2
			exit 1
		fi
		install -D -m "$fmode" "$src/$path" "$dst/$path"
	done
	;;
*) echo "usage: $0 extract|install ..." >&2; exit 2 ;;
esac
