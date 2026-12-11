#!/bin/sh
# GLKVM-PIVOT-HOOK 1
#
# glkvm-open pivot boot hook. Installed in place of the vendor firmware's
# /etc/init.d/S09re-mountall.sh (through the mounted overlay; the stock file
# stays in the squashfs at /rom). The vendor's rcS sources it in a subshell,
# with $1 = start, right after S08overlayfs has switched to the overlay root.
#
# What it does at boot, in this order:
#   1. exactly what the stock script does (it runs the stock file from /rom)
#   2. decides: stock boot, unless /userdata/glkvm/try-once exists (one-shot
#      trial) or /userdata/glkvm/boot-ours exists and the boot counter is < 2
#   3. consumes the decision FIRST (deletes try-once, or counts the boot) and
#      syncs, so a hang or a power cut after this point lands in stock
#   4. checks the staged tree (see verify_tree); any doubt = stock boot
#   5. hands the root over to /userdata/glkvm/root (pivot_root; the vendor
#      root stays reachable at /vendor). rcS then finds our S10udev next.
# Every failure before pivot_root falls through to the normal stock boot.
#
# Run by hand (changes nothing, safe on the live system):
#   sh S09re-mountall.sh dry-run [--full]   what would happen at the next boot
#   sh S09re-mountall.sh selftest           exercise every decision branch
#   sh S09re-mountall.sh check              exit 0 if an armed trial would pivot
#
# No "set -e", no "set -u": this file must never be able to stop the vendor's
# boot. Written for busybox ash.

GLKVM_BASE=${GLKVM_BASE:-/userdata/glkvm}
GLKVM_TREE=${GLKVM_TREE:-$GLKVM_BASE/root}
GLKVM_STOCK=${GLKVM_STOCK:-/rom/etc/init.d/S09re-mountall.sh}
GLKVM_DRY=0
GLKVM_MODE=
GLKVM_REASON=

# Files the boot cannot do without, checked by sha256 against the manifest
# on every pivot (the whole tree is checked at staging time and by
# "dry-run --full"; at boot that would cost several seconds of eMMC reads).
GLKVM_KEYFILES="usr/bin/busybox usr/lib/ld-linux-aarch64.so.1 usr/lib/libc.so.6
etc/init.d/S10udev etc/init.d/rcK etc/init.d/glkvm-functions etc/init.d/S03hwinfo
etc/init.d/S04userdata etc/init.d/S41network etc/init.d/S51dropbear etc/init.d/S98pivotwatch
usr/sbin/glkvm-pivot-rc usr/sbin/glkvm-pivot-watch usr/sbin/dropbear root/.ssh/authorized_keys
usr/lib/modules/6.1.141/gl-hw-info.ko usr/sbin/nginx etc/kvmd/main.yaml"

glkvm_say() {
	echo "glkvm-hook: $*"
	[ "$GLKVM_DRY" = 1 ] && return 0
	[ -d "$GLKVM_BASE" ] || return 0
	# keep the log small: it is on the partition we may be about to pivot into
	if [ -f "$GLKVM_BASE/hook.log" ] && [ "$(wc -c < "$GLKVM_BASE/hook.log")" -gt 65536 ]; then
		tail -n 100 "$GLKVM_BASE/hook.log" > "$GLKVM_BASE/hook.log.tmp" 2>/dev/null \
			&& mv -f "$GLKVM_BASE/hook.log.tmp" "$GLKVM_BASE/hook.log"
	fi
	echo "$(date -u '+%Y-%m-%d %H:%M:%S' 2>/dev/null) up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" \
		>> "$GLKVM_BASE/hook.log" 2>/dev/null
	return 0
}

# The stock script's job, for the case where the stock file cannot be read
# (it should always be there: /rom is the vendor squashfs).
glkvm_stock_inline() {
	if [ ! -d /userdata/media ]; then
		mkdir -p /userdata/media
		mount -a
	fi
	if [ -n "$(mount | grep /rom/var/log)" ]; then
		umount /rom/var/log
		[ ! -d /var/log ] && mkdir -p /var/log
		mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs /var/log
	fi
	echo "OK"
}

glkvm_stock() { # action
	if [ -r "$GLKVM_STOCK" ]; then
		# In a subshell: the stock file ends with "exit $?".
		# shellcheck source=/dev/null
		( set -- "$1"; . "$GLKVM_STOCK" )
	elif [ "$1" = start ]; then
		glkvm_stock_inline
	fi
}

glkvm_count() {
	# Only a missing counter starts at zero. Reject malformed values
	# before doing arithmetic (including numbers outside the shell's range).
	if [ ! -e "$GLKVM_BASE/boot-count" ] && [ ! -L "$GLKVM_BASE/boot-count" ]; then
		echo 0
		return
	fi
	c=$(cat "$GLKVM_BASE/boot-count" 2>/dev/null) || c=
	case "$c" in
	0|1|2) echo "$c" ;;
	*) echo 99 ;;
	esac
}

# Sets GLKVM_MODE (trial|persistent) and returns 0 to pivot, or returns 1
# with GLKVM_REASON for a stock boot. Reads only.
glkvm_decide() {
	GLKVM_MODE=
	if [ ! -d "$GLKVM_BASE" ]; then GLKVM_REASON="nothing staged ($GLKVM_BASE missing)"; return 1; fi
	if [ -e "$GLKVM_BASE/disabled" ]; then GLKVM_REASON="disabled ($GLKVM_BASE/disabled exists)"; return 1; fi
	if [ -e "$GLKVM_BASE/try-once" ]; then
		GLKVM_MODE=trial
		GLKVM_REASON="one-shot flag try-once is set"
		return 0
	fi
	if [ -e "$GLKVM_BASE/boot-ours" ]; then
		c=$(glkvm_count)
		if [ "$c" -ge 2 ]; then
			GLKVM_REASON="boot-ours is set but the boot counter is $c (>= 2): our system did not report healthy"
			return 1
		fi
		GLKVM_MODE=persistent
		GLKVM_REASON="boot-ours is set, boot counter $c"
		return 0
	fi
	GLKVM_REASON="not armed (no try-once, no boot-ours)"
	return 1
}

# Make the decision stick BEFORE anything risky. Returns 1 if it could not
# be recorded (then we must not pivot: the next boot would try again).
glkvm_commit() {
	case "$GLKVM_MODE" in
	trial)
		rm -f "$GLKVM_BASE/try-once" "$GLKVM_BASE/confirmed" || return 1
		sync || return 1
		[ -e "$GLKVM_BASE/try-once" ] && return 1
		;;
	persistent)
		c=$(glkvm_count)
		[ "$c" -lt 2 ] || return 1
		echo $((c + 1)) > "$GLKVM_BASE/boot-count.tmp" || return 1
		sync || return 1
		mv -f "$GLKVM_BASE/boot-count.tmp" "$GLKVM_BASE/boot-count" || return 1
		sync || return 1
		[ "$(glkvm_count)" = $((c + 1)) ] || return 1
		;;
	*) return 1 ;;
	esac
	return 0
}

# $1 = full: also hash every file in the manifest. Reads only.
glkvm_verify_tree() {
	t=$GLKVM_TREE
	m=$GLKVM_BASE/manifest.sha256
	[ -d "$t" ] || { GLKVM_REASON="no tree at $t"; return 1; }
	[ -s "$m" ] || { GLKVM_REASON="no manifest"; return 1; }
	# 1. the manifest is the one staging verified the whole tree against
	id=$(sha256sum < "$m" 2>/dev/null | cut -d' ' -f1)
	[ -n "$id" ] && [ "$id" = "$(cat "$GLKVM_BASE/tree.id" 2>/dev/null)" ] \
		|| { GLKVM_REASON="manifest does not match tree.id"; return 1; }
	# 2. built for this kernel (a vendor update may have changed it)
	k=$(cat "$GLKVM_BASE/kernel" 2>/dev/null)
	[ -n "$k" ] && [ "$k" = "$(uname -r)" ] \
		|| { GLKVM_REASON="tree is for kernel '$k', running $(uname -r)"; return 1; }
	# 3. nothing added or removed since staging
	n=$(find "$t" -xdev 2>/dev/null | wc -l)
	[ "$n" = "$(cat "$GLKVM_BASE/tree.count" 2>/dev/null)" ] \
		|| { GLKVM_REASON="tree has $n entries, staged with $(cat "$GLKVM_BASE/tree.count" 2>/dev/null)"; return 1; }
	# 4. mount points and the entry script the hand-over relies on
	for d in vendor proc sys dev run tmp userdata; do
		[ -d "$t/$d" ] || { GLKVM_REASON="tree has no /$d"; return 1; }
	done
	grep -q GLKVM-PIVOT-ENTRY "$t/etc/init.d/S10udev" 2>/dev/null \
		|| { GLKVM_REASON="tree's S10udev is not the pivot entry"; return 1; }
	[ -s "$t/root/.ssh/authorized_keys" ] || { GLKVM_REASON="tree has no SSH keys: it could not be reached"; return 1; }
	# 5. the files the boot cannot do without, by hash
	for f in $GLKVM_KEYFILES; do
		want=$(grep "  \./$f\$" "$m" | cut -d' ' -f1)
		[ -n "$want" ] || { GLKVM_REASON="$f is not in the manifest"; return 1; }
		got=$(sha256sum < "$t/$f" 2>/dev/null | cut -d' ' -f1)
		[ "$got" = "$want" ] || { GLKVM_REASON="$f does not match the manifest"; return 1; }
	done
	if [ "$1" = full ]; then
		( cd "$t" && sha256sum -c "$m" >/dev/null 2>&1 ) \
			|| { GLKVM_REASON="full check: at least one file does not match the manifest"; return 1; }
	fi
	return 0
}

# Point of no return is the pivot_root line; everything before it is undone
# on failure and the stock boot carries on.
glkvm_handover() {
	mnt=/mnt
	if mountpoint -q "$mnt" 2>/dev/null; then GLKVM_REASON="$mnt is already a mount point"; return 1; fi
	mount -o bind "$GLKVM_TREE" "$mnt" || { GLKVM_REASON="bind mount failed"; return 1; }
	if ! mount -o remount,bind,ro "$mnt"; then
		umount "$mnt"; GLKVM_REASON="read-only remount failed"; return 1
	fi
	# fresh volatile directories for us; the vendor's /run and /tmp stay
	# behind under /vendor with whatever its early scripts left there
	if ! mount -t tmpfs -o mode=0755,nosuid,nodev,size=32m tmpfs "$mnt/run"; then
		umount "$mnt"; GLKVM_REASON="tmpfs on /run failed"; return 1
	fi
	if ! mount -t tmpfs -o mode=1777,nosuid,nodev,size=192m tmpfs "$mnt/tmp"; then
		umount "$mnt/run"; umount "$mnt"; GLKVM_REASON="tmpfs on /tmp failed"; return 1
	fi
	if ! { mkdir -p "$mnt/run/glkvm-open" && echo "$GLKVM_MODE" > "$mnt/run/glkvm-open/pivot"; }; then
		umount "$mnt/tmp"; umount "$mnt/run"; umount "$mnt"; GLKVM_REASON="could not write the pivot marker"; return 1
	fi
	glkvm_say "handing over to $GLKVM_TREE ($GLKVM_MODE)"
	sync
	if ! pivot_root "$mnt" "$mnt/vendor"; then
		umount "$mnt/tmp"; umount "$mnt/run"; umount "$mnt"; GLKVM_REASON="pivot_root failed"; return 1
	fi
	# ---- we are in our root now; commands below are OUR binaries ----
	cd /
	for d in proc dev sys userdata; do
		mount -o move "/vendor/$d" "/$d" || echo "glkvm-hook: WARNING: could not move /$d" > /dev/console 2>/dev/null
	done
	# submounts travel with their parent; pick up any that did not
	for d in dev/pts dev/shm sys/kernel/config sys/kernel/debug sys/fs/pstore userdata/media; do
		if mountpoint -q "/vendor/$d" 2>/dev/null && [ -d "/$d" ]; then mount -o move "/vendor/$d" "/$d" 2>/dev/null; fi
	done
	umount /vendor/oem 2>/dev/null
	return 0
}

glkvm_boot() {
	if ! glkvm_decide; then
		glkvm_say "stock boot: $GLKVM_REASON"
		return 1
	fi
	glkvm_say "pivot requested: $GLKVM_REASON"
	if ! glkvm_commit; then
		glkvm_say "stock boot: could not record the decision on $GLKVM_BASE"
		return 1
	fi
	if ! glkvm_verify_tree quick; then
		glkvm_say "stock boot: tree check failed: $GLKVM_REASON"
		return 1
	fi
	if ! glkvm_handover; then
		glkvm_say "stock boot: hand-over failed: $GLKVM_REASON"
		return 1
	fi
	return 0
}

glkvm_dry_run() { # [--full]
	GLKVM_DRY=1
	echo "glkvm-hook dry run (nothing is changed)"
	echo "  base:    $GLKVM_BASE"
	echo "  flags:   try-once=$([ -e "$GLKVM_BASE/try-once" ] && echo SET || echo no) boot-ours=$([ -e "$GLKVM_BASE/boot-ours" ] && echo SET || echo no) boot-count=$(glkvm_count) disabled=$([ -e "$GLKVM_BASE/disabled" ] && echo SET || echo no)"
	echo "  stock:   $GLKVM_STOCK $([ -r "$GLKVM_STOCK" ] && echo "(readable, will be run first)" || echo "(NOT readable: built-in copy would be used)")"
	if glkvm_decide; then
		echo "  decide:  PIVOT ($GLKVM_MODE): $GLKVM_REASON"
	else
		echo "  decide:  STOCK: $GLKVM_REASON"
	fi
	if glkvm_verify_tree "$([ "$1" = --full ] && echo full || echo quick)"; then
		echo "  tree:    OK ($(cat "$GLKVM_BASE/tree.count" 2>/dev/null) entries, id $(cut -c1-16 "$GLKVM_BASE/tree.id" 2>/dev/null), $([ "$1" = --full ] && echo "every file hashed" || echo "key files hashed"))"
		v=0
	else
		echo "  tree:    REJECTED: $GLKVM_REASON"
		v=1
	fi
	for tool in pivot_root mountpoint sha256sum find sync; do
		command -v "$tool" >/dev/null 2>&1 || { echo "  tools:   MISSING $tool"; v=1; }
	done
	mountpoint -q /mnt 2>/dev/null && { echo "  /mnt:    BUSY (hand-over would be refused)"; v=1; }
	echo "  would move: $(for d in proc dev sys userdata; do mountpoint -q /$d 2>/dev/null && printf '/%s ' "$d"; done)"
	if [ -n "$GLKVM_MODE" ] && [ "$v" = 0 ]; then
		echo "  result:  next boot PIVOTS into our system ($GLKVM_MODE)"
	elif [ "$v" = 0 ]; then
		echo "  result:  next boot is STOCK (would pivot if armed)"
	else
		echo "  result:  next boot is STOCK"
	fi
	return $v
}

# Every decision branch against throw-away copies of the control files in
# /tmp. The real tree is only read. Nothing is mounted or pivoted.
glkvm_selftest() {
	real=$GLKVM_BASE
	scratch=${TMPDIR:-/tmp}/glkvm-hook-selftest.$$
	mkdir -m 700 "$scratch" || return 1
	tmp=$scratch/case
	fails=0
	run_case() { # name expect(pivot:trial|pivot:persistent|stock) setup...
		name=$1 expect=$2; shift 2
		rm -rf "$tmp"; mkdir -p "$tmp"
		for f in manifest.sha256 tree.id tree.count kernel; do cp "$real/$f" "$tmp/$f" 2>/dev/null; done
		GLKVM_BASE=$tmp GLKVM_TREE=$real/root GLKVM_DRY=1
		for step in "$@"; do eval "$step"; done
		if glkvm_decide && glkvm_verify_tree quick; then got="pivot:$GLKVM_MODE"; else got=stock; fi
		if [ "$got" = "$expect" ]; then r=PASS; else r=FAIL; fails=$((fails + 1)); fi
		printf '  %-4s %-44s -> %-16s %s\n' "$r" "$name" "$got" "($GLKVM_REASON)"
	}
	echo "glkvm-hook selftest (control files copied to $tmp, real tree read-only)"
	run_case "not armed" stock
	run_case "try-once" pivot:trial ': > "$tmp/try-once"'
	run_case "try-once + disabled" stock ': > "$tmp/try-once"' ': > "$tmp/disabled"'
	run_case "try-once + manifest altered" stock ': > "$tmp/try-once"' 'echo x >> "$tmp/manifest.sha256"'
	run_case "try-once + key file hash wrong" stock ': > "$tmp/try-once"' \
		'sed "s|^[0-9a-f]*  \./usr/bin/busybox\$|0000000000000000000000000000000000000000000000000000000000000000  ./usr/bin/busybox|" "$real/manifest.sha256" > "$tmp/manifest.sha256"' \
		'sha256sum < "$tmp/manifest.sha256" | cut -d" " -f1 > "$tmp/tree.id"'
	run_case "try-once + entry count differs" stock ': > "$tmp/try-once"' 'echo 1 > "$tmp/tree.count"'
	run_case "try-once + other kernel" stock ': > "$tmp/try-once"' 'echo mismatch > "$tmp/kernel"'
	run_case "try-once + no tree" stock ': > "$tmp/try-once"' 'GLKVM_TREE="$tmp/nonexistent"'
	run_case "boot-ours, counter absent" pivot:persistent ': > "$tmp/boot-ours"'
	run_case "boot-ours, counter 1" pivot:persistent ': > "$tmp/boot-ours"' 'echo 1 > "$tmp/boot-count"'
	run_case "boot-ours, counter 2" stock ': > "$tmp/boot-ours"' 'echo 2 > "$tmp/boot-count"'
	run_case "boot-ours, empty counter" stock ': > "$tmp/boot-ours"' ': > "$tmp/boot-count"'
	run_case "boot-ours, oversized counter" stock ': > "$tmp/boot-ours"' 'echo 999999999999999999999999 > "$tmp/boot-count"'
	run_case "boot-ours, counter garbage" stock ': > "$tmp/boot-ours"' 'echo x1 > "$tmp/boot-count"'
	run_case "try-once wins over a spent counter" pivot:trial ': > "$tmp/try-once"' ': > "$tmp/boot-ours"' 'echo 5 > "$tmp/boot-count"'
	# the commit step, on the copies
	rm -rf "$tmp"; mkdir -p "$tmp"; GLKVM_BASE=$tmp; GLKVM_DRY=1
	: > "$tmp/try-once"; : > "$tmp/confirmed"; GLKVM_MODE=trial
	if glkvm_commit && [ ! -e "$tmp/try-once" ] && [ ! -e "$tmp/confirmed" ]; then echo "  PASS commit(trial) removes try-once and confirmed"; else echo "  FAIL commit(trial)"; fails=$((fails + 1)); fi
	echo 1 > "$tmp/boot-count"; GLKVM_MODE=persistent
	if glkvm_commit && [ "$(cat "$tmp/boot-count")" = 2 ]; then echo "  PASS commit(persistent) counts 1 -> 2"; else echo "  FAIL commit(persistent)"; fails=$((fails + 1)); fi
	rm -rf "$scratch"
	GLKVM_BASE=$real GLKVM_TREE=$real/root
	if [ "$fails" = 0 ]; then echo "selftest: all branches behave as designed"; return 0; fi
	echo "selftest: $fails FAILED"; return 1
}

case "$1" in
start)
	glkvm_stock start
	glkvm_stock_rc=$?
	if glkvm_boot; then
		# The vendor's rcS now continues with its next script NAME, which
		# resolves in our root: /etc/init.d/S10udev, our entry point.
		exit 0
	fi
	exit $glkvm_stock_rc
	;;
dry-run)
	glkvm_dry_run "$2"
	exit $?
	;;
selftest)
	glkvm_selftest
	exit $?
	;;
check)
	GLKVM_DRY=1
	if glkvm_verify_tree quick; then exit 0; fi
	echo "glkvm-hook: $GLKVM_REASON"
	exit 1
	;;
*)
	# stop, restart, reload: the stock script's business only
	glkvm_stock "$1"
	exit $?
	;;
esac
