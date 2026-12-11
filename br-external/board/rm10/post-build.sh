#!/bin/sh
# Buildroot post-build hook: final shaping of the target tree.
#
# Build inputs (environment, all paths to files outside git):
#   GLKVM_POWEROFF_KEY  public key that may only run /sbin/poweroff
#   GLKVM_ADMIN_KEY     public key with a normal root shell
#   GLKVM_ADMIN_KEY2    optional second one
#   GLKVM_HTPASSWD      htpasswd file for the web UI (user "admin"), or the
#                       word "locked" for a placeholder nobody can log in with
#   GLKVM_ROOT_HASH     optional: crypt(3) hash for root (serial console
#                       login). Unset = root has no usable password.
#   GLKVM_SITE          optional: directory of *.conf files with this site's
#                       settings (addresses, URLs), installed as
#                       /etc/glkvm-open/site/ and read under the files of the
#                       same name in /userdata/glkvm-open
#   GLKVM_ALLOW_UNPROVISIONED=1  build without keys/htpasswd (test images:
#                       nobody can log in over SSH or the web UI).
#   GLKVM_KMODS         directory of our kernel modules (kernel/build.sh kmods);
#                       GLKVM_ALLOW_NO_KMODS=1 builds without them
#   GLKVM_BUILD_EPOCH   clock floor for the RTC-less board (default: now)
#   GLKVM_VERSION       free-form version string
set -eu
T=$(realpath "${1:?missing target directory}")

die() { echo "post-build: $*" >&2; exit 1; }

if [ "$T" = / ] || [ ! -d "$T/etc/init.d" ]; then
	die "invalid target directory"
fi

# --- init scripts Buildroot packages install that we replace or do not want
rm -f "$T/etc/init.d/S50nginx" "$T/etc/init.d/S20seedrng" "$T/etc/init.d/S01seedrng" \
	"$T/etc/init.d/S20urandom" "$T/etc/init.d/S49chronyd" "$T/etc/init.d/S50crond"
# Buildroot's own network and dropbear scripts: ours are S41network and
# S51dropbear (not S40/S50, which are names the vendor firmware uses: see
# pivot-entry).
rm -f "$T/etc/init.d/S40network" "$T/etc/init.d/S50dropbear"
# renamed to S03hwinfo; an incremental build still has the old file
rm -f "$T/etc/init.d/S03glhwinfo"
# iptables ships a restore-from-file script; ours is S50firewall (and the name
# is one the vendor firmware also uses, which a pivot boot must not meet)
rm -f "${T:?}/etc/init.d/S35iptables"
# D-Bus and BlueZ are started by our S65bluetooth, only with the Fingerbot
# dongle present. BlueZ keeps its device cache under /var/lib/bluetooth: on
# this read-only root that is a link into /tmp (the robot's address lives in
# the dongle, so nothing needs to persist).
rm -f "$T/etc/init.d/S30dbus" "$T/etc/init.d/S30dbus-daemon" "$T/etc/init.d/S40bluetoothd"
rm -rf "$T/var/lib/bluetooth"
ln -s /tmp/bluetooth "$T/var/lib/bluetooth"
# S10udev becomes the pivot-boot entry point; eudev's script moves to S11.
if [ -e "$T/etc/init.d/S10udev" ] && ! grep -q GLKVM-PIVOT-ENTRY "$T/etc/init.d/S10udev"; then
	mv -f "$T/etc/init.d/S10udev" "$T/etc/init.d/S11udev"
fi
[ -x "$T/etc/init.d/S11udev" ] || die "eudev's init script is missing"
mv -f "$T/etc/init.d/pivot-entry" "$T/etc/init.d/S10udev"
chmod 755 "$T/etc/init.d/S10udev"
rm -rf "$T/etc/nginx" "$T/usr/html" "$T/etc/network" "$T/var/www"
# libv4l's two DVB charset modules; they need the rest of glibc's gconv, which is not installed
rm -rf "$T/usr/lib/gconv"
rm -f "$T/etc/kvmd/user/.keep" "$T/etc/kvmd/override.d/.keep"

# --- mount points and persistent-path targets on the read-only root
rm -rf "$T/etc/dropbear"
mkdir -p "$T/etc/dropbear" "$T/userdata" "$T/etc/kvmd/user" "$T/etc/kvmd/override.d" \
	"$T/root/.ssh" "$T/usr/share/glkvm-open/seed" "$T/etc/glkvm-open" \
	"$T/vendor" "$T/usr/lib/janus/loggers" "$T/usr/lib/janus/events"
chmod 700 "$T/root" "$T/root/.ssh"

# --- identity
echo "${GLKVM_BUILD_EPOCH:-$(date +%s)}" > "$T/etc/glkvm-open/build-epoch"
echo "${GLKVM_VERSION:-unversioned}" > "$T/etc/glkvm-open/version"

# --- site settings: this installation's addresses and URLs, kept out of git
rm -rf "$T/etc/glkvm-open/site"
mkdir -p "$T/etc/glkvm-open/site"
if [ -n "${GLKVM_SITE:-}" ]; then
	[ -d "$GLKVM_SITE" ] || die "GLKVM_SITE=$GLKVM_SITE is not a directory"
	for f in "$GLKVM_SITE"/*.conf; do
		[ -f "$f" ] || continue
		case "${f##*/}" in
		access.conf|idle.conf|wake.conf|lcd.conf|dns.conf) ;;
		*) die "site file ${f##*/}: not a settings file the image reads from /etc/glkvm-open/site" ;;
		esac
		grep -qiE 'psk=|passw|PRIVATE KEY|tskey-' "$f" && die "site file ${f##*/} looks like it holds a secret: the image is not the place"
		install -m 644 "$f" "$T/etc/glkvm-open/site/${f##*/}"
	done
fi

# --- provenance: which package installed which file (read by verify-image.sh)
if [ -n "${BUILD_DIR:-}" ] && [ -r "$BUILD_DIR/packages-file-list.txt" ]; then
	sort -u "$BUILD_DIR/packages-file-list.txt" > "$T/usr/share/glkvm-open/packages-file-list.txt"
fi

# --- our own kernel modules (kernel/build.sh kmods on the build host): the
# USB serial and network functions and the Wi-Fi driver. Hashes are pinned in
# kernel/kmods.sha256, so a module from another kernel build cannot slip in.
KREL=6.1.141
KMODS=${GLKVM_KMODS:-}
PINS=$(dirname "$0")/../../../kernel/kmods.sha256
rm -rf "$T/usr/lib/modules/$KREL/glkvm"

# --- the open kernel's modules and Wi-Fi firmware (kernel/open/build.sh):
# the chip maker's public AIC8800 driver, pinned in kernel/open/kmods.sha256,
# and the firmware and settings files published with it. The image carries
# both kernels' modules while both kernels are supported.
OKMODS=${GLKVM_KMODS_OPEN:-}
OPINS=$(dirname "$0")/../../../kernel/open/kmods.sha256
# Never use a path read from the module cache as an rm target.
OREL=6.1.172
rm -rf "$T/usr/lib/modules/$OREL/glkvm" "$T/usr/lib/firmware/aic8800D80"

# Clean both sets above even when skipping installation on a reused target.
if [ "${GLKVM_ALLOW_NO_KMODS:-0}" != 1 ]; then
	[ -d "$KMODS" ] || die "missing kernel modules: run kernel/build.sh kmods or set GLKVM_ALLOW_NO_KMODS=1"
	[ -d "$OKMODS" ] || die "missing open modules: run kernel/open/build.sh or set GLKVM_ALLOW_NO_KMODS=1"
	[ -r "$PINS" ] || die "kernel/kmods.sha256 missing"
	mkdir -p "$T/usr/lib/modules/$KREL/glkvm"
	while read -r digest name; do
		[ -n "$name" ] || continue
		[ -r "$KMODS/$name" ] || die "kernel module $name missing in $KMODS (run kernel/build.sh kmods)"
		[ "$(sha256sum < "$KMODS/$name" | cut -d' ' -f1)" = "$digest" ] ||
			die "kernel module $name differs from kernel/kmods.sha256 (rebuilt? update the pin on purpose)"
		install -m 644 "$KMODS/$name" "$T/usr/lib/modules/$KREL/glkvm/$name"
	done < "$PINS"

	[ -r "$OPINS" ] || die "kernel/open/kmods.sha256 missing"
	[ "$(cat "$OKMODS/RELEASE")" = "$OREL" ] || die "expected release $OREL in $OKMODS/RELEASE"
	mkdir -p "$T/usr/lib/modules/$OREL/glkvm" "$T/usr/lib/firmware/aic8800D80"
	while read -r digest name; do
		[ -n "$name" ] || continue
		[ "$(sha256sum < "$OKMODS/$name" | cut -d' ' -f1)" = "$digest" ] ||
			die "open kernel module $name differs from kernel/open/kmods.sha256 (rebuilt? update the pin on purpose)"
		install -m 644 "$OKMODS/$name" "$T/usr/lib/modules/$OREL/glkvm/$name"
	done < "$OPINS"
	install -m 644 "$OKMODS"/firmware/* "$T/usr/lib/firmware/aic8800D80/"
	[ -s "$T/usr/lib/firmware/aic8800D80/fmacfw_8800d80_u02.bin" ] || die "no Wi-Fi firmware in $OKMODS/firmware"
fi

# --- SSH keys
pubkey() { # file -> one validated public key line on stdout
	[ -r "$1" ] || die "key file $1 not readable"
	grep -q 'PRIVATE KEY' "$1" && die "$1 is a PRIVATE key: supply the .pub file"
	line=$(grep -E '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com) [A-Za-z0-9+/=]+( .*)?$' "$1" | head -n 1)
	[ -n "$line" ] || die "$1 does not hold an OpenSSH public key"
	printf '%s\n' "$line"
}
AK="$T/root/.ssh/authorized_keys"
: > "$AK"
provisioned=1
# pubkey runs in a $( ) subshell, where die cannot stop this script: every
# call is a plain assignment so that its failure does (set -e).
pk=''
if [ -n "${GLKVM_POWEROFF_KEY:-}" ]; then
	pk=$(pubkey "$GLKVM_POWEROFF_KEY") || exit 1
	printf 'command="/sbin/poweroff",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty %s\n' \
		"$pk" >> "$AK"
else
	provisioned=0
fi
if [ -n "${GLKVM_ADMIN_KEY:-}" ]; then
	a=$(pubkey "$GLKVM_ADMIN_KEY") || exit 1
	if [ -n "$pk" ] && [ "$(echo "$a" | cut -d' ' -f2)" = "$(echo "$pk" | cut -d' ' -f2)" ]; then
		die "the admin key and the poweroff key are the same key"
	fi
	printf '%s\n' "$a" >> "$AK"
	# Optional second admin key (another machine's own key,
	# so no private key is ever copied between machines).
	if [ -n "${GLKVM_ADMIN_KEY2:-}" ]; then
		a2=$(pubkey "$GLKVM_ADMIN_KEY2") || exit 1
		k2=$(echo "$a2" | cut -d' ' -f2)
		if [ "$k2" = "$(echo "$a" | cut -d' ' -f2)" ] || [ "$k2" = "$(echo "$pk" | cut -d' ' -f2)" ]; then
			die "the second admin key repeats another key"
		fi
		printf '%s\n' "$a2" >> "$AK"
	fi
else
	provisioned=0
fi
chmod 600 "$AK"

# --- web login
rm -f "$T/usr/share/glkvm-open/seed/htpasswd" "$T/etc/glkvm-open/WEB-LOGIN-LOCKED"
if [ "${GLKVM_HTPASSWD:-}" = locked ]; then
	# A valid entry for admin whose password nobody knows: 32 random bytes,
	# hashed and thrown away. The web login then only opens once a real
	# htpasswd is put in /userdata/glkvm-open/kvmd-user (the pivot and chroot
	# tools copy the stock firmware's current one there).
	python3 - > "$T/usr/share/glkvm-open/seed/htpasswd" <<'PY'
import base64, hashlib, os
pw, salt = os.urandom(32), os.urandom(16)
print("admin:{SSHA512}" + base64.b64encode(hashlib.sha512(pw + salt).digest() + salt).decode())
PY
	chmod 600 "$T/usr/share/glkvm-open/seed/htpasswd"
	echo "seed htpasswd is a locked placeholder" > "$T/etc/glkvm-open/WEB-LOGIN-LOCKED"
elif [ -n "${GLKVM_HTPASSWD:-}" ]; then
	[ -r "$GLKVM_HTPASSWD" ] || die "htpasswd file $GLKVM_HTPASSWD not readable"
	grep -qE '^admin:(\$(apr1|5|6)\$|\{SSHA(256|512)\})' "$GLKVM_HTPASSWD" \
		|| die "$GLKVM_HTPASSWD has no hashed entry for user admin (kvmd-htpasswd {SSHA512}, or crypt sha512/sha256/apr1; bcrypt is not supported by this image)"
	if grep -vE '^[A-Za-z0-9_.-]+:(\$(apr1|5|6)\$|\{SSHA(256|512)\})[^:]+$' "$GLKVM_HTPASSWD" | grep -q .; then
		die "$GLKVM_HTPASSWD has a line that is not user:hash"
	fi
	install -m 600 "$GLKVM_HTPASSWD" "$T/usr/share/glkvm-open/seed/htpasswd"
else
	provisioned=0
fi

rm -f "$T/etc/glkvm-open/UNPROVISIONED"
if [ "$provisioned" = 0 ]; then
	[ "${GLKVM_ALLOW_UNPROVISIONED:-0}" = 1 ] || die "missing build inputs (GLKVM_POWEROFF_KEY, GLKVM_ADMIN_KEY, GLKVM_HTPASSWD); set GLKVM_ALLOW_UNPROVISIONED=1 for a test image"
	echo "built without all of: poweroff key, admin key, htpasswd" > "$T/etc/glkvm-open/UNPROVISIONED"
fi

# --- root password: none unless a hash was supplied (SSH is key-only anyway)
hash=${GLKVM_ROOT_HASH:-*}
case "$hash" in '*'|'$'[156y]'$'*|'$2y$'*) ;; *) die "GLKVM_ROOT_HASH is not a crypt hash" ;; esac
awk -F: -v OFS=: -v h="$hash" '$1 == "root" { $2 = h } { print }' "$T/etc/shadow" > "$T/etc/shadow.new"
mv "$T/etc/shadow.new" "$T/etc/shadow"
chmod 600 "$T/etc/shadow"
