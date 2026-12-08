#!/bin/sh
# import-test.sh <rootfs.squashfs | unpacked-rootfs-dir>
#
# Off-device smoke test: run the image's own aarch64 Python under qemu-user
# and (1) import every kvmd module, (2) let kvmd validate and dump its
# configuration (kvmd -m), (3) load the janus binary far enough to print its
# version. Needs docker on an x86-64 host; no binfmt registration, no root.
# It proves the Python dependency set and the configuration schema, nothing
# about hardware.
set -eu
sq=${1:?usage: import-test.sh <rootfs.squashfs>}
QEMU_IMAGE=${QEMU_IMAGE:-multiarch/qemu-user-static:x86_64-aarch64}
tmp=$(mktemp -d)
trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"; docker rm -f glkvm-qemu-src >/dev/null 2>&1 || true; docker rmi -f glkvm-open-importtest >/dev/null 2>&1 || true' EXIT
if [ -d "$sq" ]; then
	cp -a "$sq" "$tmp/r"
else
	unsquashfs -q -n -no-xattrs -d "$tmp/r" "$sq" >/dev/null 2>&1 || [ -d "$tmp/r/usr" ]
fi
chmod -R u+rwX "$tmp/r"
docker create --name glkvm-qemu-src "$QEMU_IMAGE" /bin/true >/dev/null
docker cp glkvm-qemu-src:/usr/bin/qemu-aarch64-static "$tmp/r/qemu"
mkdir -p "$tmp/r/run/kvmd" "$tmp/r/tmp/kvmd-nginx" "$tmp/r/etc/kvmd/user/ssl" "$tmp/r/var/log/nginx"
# what S04userdata and glkvm-mkcert provide at boot
: > "$tmp/r/etc/kvmd/user/htpasswd"; : > "$tmp/r/etc/kvmd/user/totp.secret"; : > "$tmp/r/etc/kvmd/user/boot.yaml"
echo '{}' > "$tmp/r/etc/kvmd/user/override.yaml"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=test \
	-keyout "$tmp/r/etc/kvmd/user/ssl/server.key" -out "$tmp/r/etc/kvmd/user/ssl/server.crt" 2>/dev/null
cat > "$tmp/r/import_all.py" <<'PY'
import importlib, pkgutil, sys, traceback
import kvmd
# Not used by this image's configuration and their third-party modules are
# deliberately not installed: other auth back ends, Bluetooth/SPI HID, USB
# relay and PWM GPIO drivers, the local-HID and switch CLI tools, the nginx
# config generator (ours is a static file).
UNUSED = {"kvmd.apps.localhid", "kvmd.apps.ngxmkconf", "kvmd.apps.swctl",
          "kvmd.plugins.auth.ldap", "kvmd.plugins.auth.pam", "kvmd.plugins.auth.radius",
          "kvmd.plugins.hid.bt", "kvmd.plugins.hid.spi", "kvmd.plugins.ugpio.hidrelay",
          "kvmd.plugins.ugpio.noyito", "kvmd.plugins.ugpio.pwm", "kvmd.plugins.ugpio.servo"}
bad = []
skipped = []
n = 0
for m in pkgutil.walk_packages(kvmd.__path__, "kvmd."):
    if m.name.endswith(".__main__"):
        continue
    n += 1
    try:
        importlib.import_module(m.name)
    except BaseException as e:  # noqa
        if m.name in UNUSED and isinstance(e, ModuleNotFoundError):
            skipped.append(m.name)
            continue
        bad.append((m.name, "%s: %s" % (type(e).__name__, e)))
print("python %s: imported %d kvmd modules, %d failed, %d unused plugins skipped (missing optional dependency)"
      % (sys.version.split()[0], n - len(bad) - len(skipped), len(bad), len(skipped)))
for name, err in bad:
    print("  FAIL %s -> %s" % (name, err[:200]))
import ustreamer
print("ustreamer python module: ok")
sys.exit(1 if bad else 0)
PY
tar -C "$tmp/r" -cf - . | docker import - glkvm-open-importtest >/dev/null
run() { docker run --rm --network none glkvm-open-importtest /qemu "$@"; }
rc=0
echo "== imports"
run /usr/bin/python3 /import_all.py || rc=1
echo "== kvmd -m (configuration validates against the scheme)"
if run /usr/bin/python3 /usr/bin/kvmd -m > "$tmp/conf.txt" 2> "$tmp/conf.err"; then
	echo "ok: $(wc -l < "$tmp/conf.txt") lines of merged config"
	grep -ciE 'stun\.l\.google|gl-inet' "$tmp/conf.txt" | sed 's/^/third-party host names in the merged config: /'
	[ -n "${IMPORT_TEST_KEEP_CONFIG:-}" ] && cp "$tmp/conf.txt" "$IMPORT_TEST_KEEP_CONFIG"
else
	rc=1; tail -n 15 "$tmp/conf.err"
fi
echo "== janus --version"
run /usr/bin/janus --version 2>&1 | head -n 3 || rc=1
# Janus must get as far as its unix-socket WebSocket transport with each
# plugin. (libwebsockets used to set SO_REUSEPORT on that socket, which
# kernels with "restrict SO_REUSEPORT to inet sockets" refuse: this host's
# and the KVM's. board/rm10/patches/libwebsockets fixes it.)
for pl in janus janus-open; do
	echo "== janus starts with /usr/lib/ustreamer/$pl"
	timeout 40 docker run --rm --network none glkvm-open-importtest /qemu /usr/bin/janus --disable-colors \
		--plugins-folder=/usr/lib/ustreamer/$pl --configs-folder=/etc/kvmd/janus --interface=127.0.0.1 \
		> "$tmp/janus-$pl.txt" 2>&1 &
	jp=$!
	i=0; while [ $i -lt 30 ] && ! grep -qE 'UNIX socket|FATAL' "$tmp/janus-$pl.txt" 2>/dev/null; do sleep 1; i=$((i + 1)); done
	docker ps -q --filter ancestor=glkvm-open-importtest | xargs -r docker kill >/dev/null 2>&1 || true
	wait $jp 2>/dev/null || true
	if grep -q 'server started (UNIX socket' "$tmp/janus-$pl.txt" && ! grep -q FATAL "$tmp/janus-$pl.txt"; then
		grep -E 'Loading plugin|uStreamer plugin|UNIX socket' "$tmp/janus-$pl.txt" | cut -c1-160
	else
		rc=1; echo "FAILED:"; grep -vE '^$' "$tmp/janus-$pl.txt" | tail -n 8 | cut -c1-200
	fi
done
echo "== nginx -t"
run /usr/sbin/nginx -t -c /etc/kvmd/nginx/nginx.conf > "$tmp/nginx.txt" 2>&1 || rc=1
grep -v 'could not open error log' "$tmp/nginx.txt" | tail -n 4 | cut -c1-300
exit $rc
