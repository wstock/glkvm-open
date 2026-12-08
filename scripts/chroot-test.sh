#!/bin/sh
# chroot-test.sh: try the glkvm-open userland on the RUNNING vendor system,
# without flashing anything.
#
# Runs ON THE KVM, as root, under the vendor firmware (kernel 6.1.141, with
# the vendor's capture modules already loaded). It mounts our rootfs image
# read-only, stops the vendor's KVM services (kvmd, janus, nginx, kvmd-media,
# the splitter daemon, the USB gadget and the watchdog that would restart
# them), and starts ours inside a chroot against the live kernel. The
# vendor's network, SSH, NTP, udev and syslog keep running untouched, so the
# SSH session you start this from stays up.
#
#   chroot-test.sh start [options]
#   chroot-test.sh stop          restore the vendor services
#   chroot-test.sh status
#   chroot-test.sh shell         a shell inside the chroot
#
# The vendor kernel has NO loop driver, so a squashfs image cannot be mounted
# from a file there. The root is therefore an unpacked directory tree on
# /userdata, used read-only (bind mount, remounted ro):
#
# options for start:
#   --dir DIR           an unpacked rootfs (default /userdata/glkvm/root, the
#                       tree scripts/pivot/install.sh --stage puts there)
#   --tar FILE          unpack this rootfs.tar to /userdata/glkvm-chroot first
#                       and use that
#   --image FILE        loop-mount a squashfs: only for a kernel with loop
#                       support, i.e. not the stock one
#   --keep-gadget       leave the vendor's USB gadget in place (do not test
#                       our kvmd-otg; the server's USB keyboard does not blip)
#   --no-vendor-login   do not copy the vendor's web password hash; the seed
#                       htpasswd baked into our image is used instead
#   --auto-restore MIN  run "stop" by itself after MIN minutes (default 30,
#                       0 = never). Cancel with: rm /tmp/glkvm-chroot/auto-restore
#
# Nothing here is persistent except the directory /userdata/glkvm-open (our
# config; the vendor never reads it) and, with --tar, /userdata/glkvm-chroot.
# The open janus plugin instead of the vendor's (A/B test, video only):
#   touch /userdata/glkvm-open/janus-open-plugin; chroot-test.sh stop; chroot-test.sh start ...
# and back: rm /userdata/glkvm-open/janus-open-plugin, stop, start.
# A reboot always brings the vendor system back.
#
# What is NOT exercised by this test (needs a real flash): our init order
# from power-on, the read-only root and /userdata mounting (S04userdata), the
# MAC/DHCP path (S41network), the clock restore, dropbear and tailscale
# start-up, and boot time to :443.
set -u

STATE=/tmp/glkvm-chroot
MNT=$STATE/root
PERSIST=/userdata/glkvm-open
KERNEL=6.1.141

# Vendor services, in the order the vendor starts them. Stopped in reverse.
VENDOR_SVCS="S50kvmd-otg S52lt86102_setup S98kvmd S98kvmd-media S99gl_kvm_monitor S99kvmd-janus S99kvmd-nginx"
# Ours, in start order (S55kvmd-otg is dropped with --keep-gadget).
OUR_SVCS="S55kvmd-otg S56lt86102 S60kvmd S61kvmd-janus S62kvmd-nginx"

say() { echo "chroot-test: $*"; }
STARTING=0
die() {
	echo "chroot-test: ERROR: $*" >&2
	# a failure part-way through start must not leave the console half-switched
	if [ "$STARTING" = 1 ]; then STARTING=0; do_stop; fi
	exit 1
}

in_chroot() { chroot "$MNT" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 HOME=/root "$@"; }

mounted() { grep -q " $1 " /proc/mounts; }

bind() { # src dst [recursive]
	if [ "${3:-}" = r ]; then mount --rbind "$1" "$2"; else mount --bind "$1" "$2"; fi \
		|| die "bind $1 -> $2 failed"
}

kill_chroot_procs() { # every process whose root is our chroot
	sig=$1
	for p in /proc/[0-9]*; do
		[ "$(readlink "$p/root" 2>/dev/null)" = "$MNT" ] && kill "-$sig" "${p#/proc/}" 2>/dev/null
	done
}

umount_all() {
	# deepest first; lazy as a last resort so a stuck mount cannot block the restore
	for m in $(awk -v p="$MNT" '$2 == p || index($2, p "/") == 1 { print $2 }' /proc/mounts | sort -r); do
		umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null
	done
}

vendor() { # action svc...
	a=$1; shift
	for s in "$@"; do
		[ -x "/etc/init.d/$s" ] || continue
		say "vendor $s $a"
		"/etc/init.d/$s" "$a" >/dev/null 2>&1
	done
}

do_stop() {
	[ -d "$STATE" ] || { say "not started"; return 0; }
	rm -f "$STATE/auto-restore"
	if [ -d "$MNT/etc/init.d" ]; then
		for s in $(tr ' ' '\n' < "$STATE/our-svcs" 2>/dev/null | sort -r); do
			[ -x "$MNT/etc/init.d/$s" ] && in_chroot "/etc/init.d/$s" stop >/dev/null 2>&1
		done
	fi
	kill_chroot_procs TERM; sleep 2; kill_chroot_procs KILL; sleep 1
	umount_all
	[ -r "$STATE/loopdev" ] && losetup -d "$(cat "$STATE/loopdev")" 2>/dev/null
	if mounted "$MNT"; then say "WARNING: $MNT is still mounted (lazy unmount pending)"; fi

	# Bring the vendor stack back, only what we stopped, in vendor order.
	if [ -r "$STATE/stopped" ]; then
		# shellcheck disable=SC2046
		vendor start $(cat "$STATE/stopped")
	fi
	rm -rf "$STATE/stopped" "$STATE/loopdev" "$STATE/started" "$STATE/our-svcs" "$STATE"/kvmd-config.*
	rmdir "$MNT" "$STATE" 2>/dev/null
	say "vendor services restored. Check: netstat -ltn | grep :443"
}

do_start() {
	image='' tar='' dir='' keep_gadget=0 vendor_login=1 auto=30
	while [ $# -gt 0 ]; do
		case "$1" in
		--image) image=$2; shift 2 ;;
		--dir) dir=$2; shift 2 ;;
		--tar) tar=$2; shift 2 ;;
		--keep-gadget) keep_gadget=1; shift ;;
		--no-vendor-login) vendor_login=0; shift ;;
		--auto-restore) auto=$2; shift 2 ;;
		*) die "unknown option $1" ;;
		esac
	done

	[ "$(id -u)" = 0 ] || die "must run as root"
	[ "$(uname -r)" = "$KERNEL" ] || die "kernel is $(uname -r), this image's modules are for $KERNEL"
	[ -d /proc/gl-hw-info ] || die "/proc/gl-hw-info missing: is this the vendor system?"
	[ -e "$STATE/started" ] && die "already started (run: $0 stop)"
	grep -q '^rockit ' /proc/modules || say "note: rockit modules are not loaded yet; ours will load its own copies"
	mkdir -p "$MNT" || die "cannot create $MNT"

	# --- the root
	if [ -n "$image" ]; then
		[ -r "$image" ] || die "$image not readable"
		grep -qw loop /proc/devices || die "this kernel has no loop driver: use --dir or --tar"
		loop=$(losetup -f 2>/dev/null) || loop=''
		[ -n "$loop" ] && losetup "$loop" "$image" || die "losetup failed"
		echo "$loop" > "$STATE/loopdev"
		mount -t squashfs -o ro "$loop" "$MNT" || { losetup -d "$loop"; die "mount of $image failed"; }
	else
		if [ -n "$tar" ]; then
			[ -r "$tar" ] || die "$tar not readable"
			dir=/userdata/glkvm-chroot
			say "unpacking $tar to $dir"
			rm -rf "$dir" && mkdir -p "$dir" && tar -xf "$tar" -C "$dir" || die "unpack failed"
		fi
		dir=${dir:-/userdata/glkvm/root}
		[ -x "$dir/usr/bin/kvmd" ] || die "$dir is not an unpacked glkvm-open rootfs (stage one with scripts/pivot/install.sh --stage, or use --tar)"
		mount -o bind "$dir" "$MNT" || die "bind mount of $dir failed"
		mount -o remount,bind,ro "$MNT" || say "WARNING: could not make the tree read-only"
	fi
	[ -x "$MNT/usr/bin/kvmd" ] || { umount_all; die "$MNT does not look like a glkvm-open rootfs"; }
	say "image: $(cat "$MNT/etc/glkvm-open/version" 2>/dev/null)"

	# From here on any failure restores the vendor system.
	trap 'say "interrupted: restoring"; STARTING=0; do_stop; exit 1' INT TERM
	touch "$STATE/started"
	: > "$STATE/our-svcs"
	STARTING=1

	# --- kernel interfaces: shared with the live system
	bind /proc "$MNT/proc"
	bind /sys "$MNT/sys" r
	bind /dev "$MNT/dev" r
	# --- volatile paths: private, so nothing of ours lands in the vendor's
	# /run or /tmp and the vendor's leftovers cannot confuse ours
	mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs "$MNT/run" || die "tmpfs /run"
	mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs "$MNT/tmp" || die "tmpfs /tmp"
	mkdir -p "$MNT/run/kvmd" "$MNT/run/lock" "$MNT/tmp/kvmd-nginx" "$MNT/run/udev"
	[ -d /run/udev ] && bind /run/udev "$MNT/run/udev"
	cp /etc/resolv.conf "$MNT/run/resolv.conf" 2>/dev/null

	# --- persistent paths, laid out exactly as S04userdata does at boot
	mkdir -p "$PERSIST/kvmd-user/ssl" "$PERSIST/dropbear" "$PERSIST/tailscale"
	if [ "$vendor_login" = 1 ] && [ ! -s "$PERSIST/kvmd-user/htpasswd" ] && [ -s /etc/kvmd/user/htpasswd ]; then
		cp /etc/kvmd/user/htpasswd "$PERSIST/kvmd-user/htpasswd"
		say "web login: copied the vendor's current htpasswd"
	fi
	[ -s "$PERSIST/kvmd-user/htpasswd" ] || cp "$MNT/usr/share/glkvm-open/seed/htpasswd" "$PERSIST/kvmd-user/htpasswd" 2>/dev/null \
		|| : > "$PERSIST/kvmd-user/htpasswd"
	chmod 600 "$PERSIST/kvmd-user/htpasswd"
	for f in totp.secret boot.yaml; do [ -e "$PERSIST/kvmd-user/$f" ] || : > "$PERSIST/kvmd-user/$f"; done
	[ -e "$PERSIST/kvmd-user/override.yaml" ] || echo '{}' > "$PERSIST/kvmd-user/override.yaml"
	bind /userdata "$MNT/userdata" r
	bind "$PERSIST/kvmd-user" "$MNT/etc/kvmd/user"

	# --- config sanity before touching the vendor services
	if ! in_chroot /usr/bin/kvmd -m >"$STATE/kvmd-config.txt" 2>"$STATE/kvmd-config.err"; then
		cat "$STATE/kvmd-config.err" >&2
		say "our kvmd rejects its configuration: no vendor service was stopped"
		trap - INT TERM; STARTING=0; do_stop
		exit 1
	fi
	say "kvmd -m: configuration valid"

	# --- stop the vendor KVM services (monitor first, or it restarts them)
	stop_list=$VENDOR_SVCS
	[ "$keep_gadget" = 1 ] && stop_list=$(echo "$stop_list" | sed 's/S50kvmd-otg //')
	: > "$STATE/stopped"
	for s in $stop_list; do [ -x "/etc/init.d/$s" ] && echo "$s" >> "$STATE/stopped"; done
	vendor stop S99gl_kvm_monitor
	# shellcheck disable=SC2046
	vendor stop $(echo "$stop_list" | tr ' ' '\n' | grep -v gl_kvm_monitor | sort -r)
	sleep 1
	for n in ustreamer janus kvmd-media nginx; do killall "$n" 2>/dev/null; done
	sleep 1

	# --- start ours
	svcs=$OUR_SVCS
	if [ "$keep_gadget" = 1 ]; then
		svcs=$(echo "$svcs" | sed 's/S55kvmd-otg //')
		[ -d /run/kvmd/otg ] && cp -a /run/kvmd/otg "$MNT/run/kvmd/otg"
	fi
	echo "$svcs" > "$STATE/our-svcs"
	for s in $svcs; do
		say "ours: $s start"
		in_chroot "/etc/init.d/$s" start || say "WARNING: $s start returned $?"
		[ "$s" = S55kvmd-otg ] && sleep 5      # kvmd-otg's init delay
	done

	if [ "$auto" != 0 ]; then
		touch "$STATE/auto-restore"
		( sleep $((auto * 60)); [ -e "$STATE/auto-restore" ] && "$0" stop >/tmp/glkvm-chroot-restore.log 2>&1 ) </dev/null >/dev/null 2>&1 &
		say "auto-restore in $auto min (cancel: rm $STATE/auto-restore)"
	fi
	trap - INT TERM
	STARTING=0

	# --- first look
	i=0; while [ ! -S "$MNT/run/kvmd/kvmd.sock" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
	echo
	do_status
	cat <<EOF

Check by hand (each is an assumption the off-device build could not test):
  1. https://<kvm>/  loads the open web UI and logs in
  2. video: WebRTC (H.264) plays; switch to MJPEG in the UI and it plays too
  3. keyboard and mouse reach the server; virtual media: upload a small ISO, attach, see it on the server
  4. logread | grep -E 'kvmd|janus|ustreamer|nginx|lt86102' | tail -50   (errors, restart loops)
  5. memsink protocol, can the OPEN reader take the vendor streamer's frames (decides whether
     the closed janus plugin can go):
       chroot $MNT ustreamer-dump --sink kvmd::ustreamer::h264 --count 5 --output /dev/null
  6. curl -sk https://127.0.0.1/api/info -u admin:<pw> | head -c 300
  7. $0 stop   then confirm the vendor UI is back
EOF
}

do_status() {
	if [ ! -e "$STATE/started" ]; then say "not running"; return 0; fi
	say "chroot at $MNT ($(cat "$MNT/etc/glkvm-open/version" 2>/dev/null))"
	for n in kvmd lt86102 kvmd-janus; do
		pid=$(cat "$MNT/run/glkvm-supervise.$n.pid" 2>/dev/null)
		if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then echo "  $n: supervised, pid $pid"; else echo "  $n: NOT RUNNING"; fi
	done
	[ -S "$MNT/run/kvmd/kvmd.sock" ] && echo "  kvmd API socket: present" || echo "  kvmd API socket: MISSING"
	[ -S "$MNT/run/kvmd/janus-ws.sock" ] && echo "  janus websocket: present" || echo "  janus websocket: missing (appears once janus is up)"
	if netstat -ltn 2>/dev/null | grep -q ':443 '; then echo "  :443: listening"; else echo "  :443: NOT listening"; fi
	ls /dev/hidg* >/dev/null 2>&1 && echo "  USB HID gadget: $(echo /dev/hidg*)" || echo "  USB HID gadget: no /dev/hidg*"
	[ -e "$STATE/auto-restore" ] && echo "  auto-restore: armed"
	return 0
}

case "${1:-}" in
start) shift; do_start "$@" ;;
stop) do_stop ;;
status) do_status ;;
shell) [ -e "$STATE/started" ] || die "not started"; in_chroot /bin/sh -l ;;
*) sed -n '2,/^set -u/p' "$0" | sed 's/^# \{0,1\}//; /^set -u/d'; exit 2 ;;
esac
