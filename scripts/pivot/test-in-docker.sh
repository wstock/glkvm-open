#!/bin/bash
# Simulation of the pivot boot in a throw-away privileged container (x86
# busybox standing in for both the vendor system and our tree). It runs the
# REAL hook, the REAL install.sh, the REAL pivot entry and glkvm-pivot-rc
# through: stage -> dry-run -> selftest -> stock boot with the hook inert ->
# arm -> pivot boot -> poweroff path -> next boot is stock -> uninstall.
#
# What it proves: the decision logic, the staging protocol, the mount and
# pivot_root choreography on a real kernel, that the vendor's rcS loop lands
# in our S10udev and nowhere else, that vendor processes are stopped.
# What it cannot prove: anything about the aarch64 binaries or the device.
#
# Needs docker and the busybox image. Touches nothing outside the container
# and one docker volume, both removed at the end.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
OV=$REPO/br-external/board/rm10/rootfs-overlay
IMG=${BUSYBOX_IMAGE:-busybox:musl}      # static: it must run inside the stand-in tree too
C=glkvm-pivot-test
V=glkvm-pivot-test-userdata
W=$(mktemp -d)
cleanup() { docker rm -f $C >/dev/null 2>&1 || true; docker volume rm -f $V >/dev/null 2>&1 || true; rm -rf "$W"; }
trap cleanup EXIT
cleanup; W=$(mktemp -d)
fail() { echo "TEST FAILED: $*" >&2; exit 1; }
step() { printf '\n##### %s\n' "$*"; }

# ---- a stand-in for our rootfs.tar ----------------------------------------
T=$W/tree
mkdir -p "$T"/{usr/bin,usr/sbin,usr/lib/modules/6.1.141,etc/init.d,etc/glkvm-open,etc/kvmd,root/.ssh,proc,sys,dev,run,tmp,userdata,vendor}
ln -s usr/bin "$T/bin"; ln -s usr/sbin "$T/sbin"; ln -s usr/lib "$T/lib"
docker create --name $C-src "$IMG" /bin/true >/dev/null
docker cp $C-src:/bin/busybox "$T/usr/bin/busybox"; docker rm $C-src >/dev/null
for a in sh ps uname du df stat cmp cp mv chmod tar mount umount mountpoint cat echo ls grep awk cut tr readlink kill sleep usleep hostname mkdir date sync touch rm sed tail wc find sha256sum logger reboot poweroff getty swapoff; do ln -s busybox "$T/usr/bin/$a"; done
for f in usr/lib/ld-linux-aarch64.so.1 usr/lib/libc.so.6 usr/sbin/dropbear usr/sbin/nginx usr/lib/modules/6.1.141/gl-hw-info.ko etc/kvmd/main.yaml etc/init.d/glkvm-functions; do echo "stand-in $f" > "$T/$f"; done
echo "ssh-ed25519 AAAATEST test" > "$T/root/.ssh/authorized_keys"
echo simulated > "$T/etc/glkvm-open/version"; echo glkvm-sim > "$T/etc/hostname"
cp "$OV/etc/init.d/pivot-entry" "$T/etc/init.d/S10udev"
cp "$OV/usr/sbin/glkvm-pivot-rc" "$OV/usr/sbin/glkvm-pivot-watch" "$T/usr/sbin/"
cp "$OV/etc/init.d/S98pivotwatch" "$T/etc/init.d/"
for s in S03glhwinfo S04userdata S41network S51dropbear; do
	printf '#!/bin/sh\necho "OURS %s $1" >> /run/glkvm-open/ran\n' $s > "$T/etc/init.d/$s"
done
printf '#!/bin/sh\necho "OURS rcK" >> /userdata/glkvm/sim-rcK-ran\n' > "$T/etc/init.d/rcK"
# S98pivotwatch needs start-stop-daemon and setsid; in the simulation just record it
printf '#!/bin/sh\necho "OURS S98pivotwatch $1 mode=$(cat /run/glkvm-open/pivot)" >> /run/glkvm-open/ran\n' > "$T/etc/init.d/S98pivotwatch"
chmod 755 "$T"/etc/init.d/* "$T"/usr/sbin/glkvm-*
mkdir -p "$W/out"; tar -C "$T" --owner=0 --group=0 --numeric-owner -cf "$W/out/rootfs.tar" .

# ---- a stand-in for the vendor system -------------------------------------
docker volume create $V >/dev/null
docker run -d --name $C --privileged --hostname vendor -v $V:/userdata "$IMG" sleep 100000 >/dev/null
export KVM_SSH="docker exec -i $C sh -c"
GLKVM_KERNEL=$(uname -r); export GLKVM_KERNEL
vendor_setup='
mkdir -p /rom/etc/init.d /etc/init.d /etc/kvmd/user /mnt /userdata/media /oem /run /var/log
cat > /rom/etc/init.d/S09re-mountall.sh
cp /rom/etc/init.d/S09re-mountall.sh /etc/init.d/S09re-mountall.sh
echo "admin:{SSHA512}vendorhash" > /etc/kvmd/user/htpasswd
for s in S10udev S10watchdog S40network S50dropbear S98kvmd; do printf "#!/bin/sh\necho VENDOR-SCRIPT-RAN \$0 >> /run/vendor-ran\n" > /etc/init.d/$s; chmod 755 /etc/init.d/$s; done
# the vendor rcS, verbatim logic
cat > /etc/init.d/rcS <<"RCS"
#!/bin/sh
for i in /etc/init.d/S??* ;do
     [ ! -f "$i" ] && continue
     case "$i" in
	*.sh) ( trap - INT QUIT TSTP; set start; . $i ) ;;
	*) $i start ;;
    esac
done
RCS
chmod 755 /etc/init.d/rcS'
# the stock S09, minus nothing: the real file if we have it, else the published logic
STOCK=${GLKVM_VENDOR_ROOTFS:+$GLKVM_VENDOR_ROOTFS/etc/init.d/S09re-mountall.sh}
if [ -n "$STOCK" ] && [ -r "$STOCK" ]; then cat "$STOCK"; else printf '#!/bin/sh\ncase "$1" in start) echo OK ;; esac\nexit $?\n'; fi | $KVM_SSH "$vendor_setup"

I="$HERE/install.sh"
step "status on a clean stock system"; "$I" --status
step "arming before staging must be refused"; if "$I" --arm 2>/dev/null; then fail "armed with nothing staged"; fi; echo "refused, good"
step "stage"; "$I" --stage "$W/out/rootfs.tar"
step "dry run (full)"; "$I" --dry-run --full
step "selftest"; "$I" --selftest
step "install hook"; "$I" --install-hook
step "boot 1: hook installed, not armed -> must be a stock boot"
$KVM_SSH 'rm -f /run/vendor-ran; /etc/init.d/rcS; cat /run/vendor-ran; [ ! -e /run/glkvm-open/pivot ] && grep -q S98kvmd /run/vendor-ran' || fail "stock boot did not run the vendor scripts"
step "tamper with the tree -> arming must be refused"
$KVM_SSH 'echo x >> /userdata/glkvm/root/usr/sbin/dropbear'
if "$I" --arm 2>&1 | tail -n 2; then :; fi
$KVM_SSH '[ ! -e /userdata/glkvm/try-once ]' || fail "armed a tampered tree"
"$I" --stage "$W/out/rootfs.tar" >/dev/null; "$I" --install-hook >/dev/null
step "arm (5 minutes)"; "$I" --arm 5
step "boot 2: armed -> pivot"
$KVM_SSH 'rm -f /run/vendor-ran; sleep 7777 & /etc/init.d/rcS; echo "rcS returned $?"'
$KVM_SSH '
set -e
echo "root version: $(cat /etc/glkvm-open/version)"; [ "$(cat /etc/glkvm-open/version)" = simulated ]
echo "marker: $(cat /run/glkvm-open/pivot)"; [ "$(cat /run/glkvm-open/pivot)" = trial ]
echo "--- our scripts that ran:"; cat /run/glkvm-open/ran
grep -q "OURS S04userdata start" /run/glkvm-open/ran; grep -q "OURS S51dropbear start" /run/glkvm-open/ran; grep -q "S98pivotwatch start mode=trial" /run/glkvm-open/ran
[ "$(grep -c "OURS S04userdata" /run/glkvm-open/ran)" = 1 ]
[ ! -e /vendor/run/vendor-ran ] && [ ! -e /run/vendor-ran ] && echo "no vendor script ran after the hook"
[ ! -e /userdata/glkvm/try-once ] && echo "try-once consumed"
[ -r /vendor/rom/etc/init.d/S09re-mountall.sh ] && echo "vendor root reachable at /vendor"
grep -q " /proc proc " /proc/mounts && [ -r /proc/uptime ] && echo "/proc moved"
grep -q " /userdata " /proc/mounts && [ -d /userdata/glkvm/root ] && echo "/userdata moved"
grep -q " /vendor/userdata " /proc/mounts && { echo "/userdata was left behind under /vendor"; exit 1; }
echo "--- mounts:"; awk "{ print \"  \" \$2 \" \" \$3 \" \" \$4 }" /proc/mounts | cut -c1-70 | grep -v -e /sys/ -e /dev/ -e /proc/
if touch /root-write-test 2>/dev/null; then echo "ROOT IS WRITABLE"; exit 1; else echo "root is read-only"; fi
if ps | grep -v grep | grep -q "sleep 7777"; then echo "vendor process survived"; exit 1; else echo "vendor leftover process stopped"; fi
echo "--- pivot-rc log:"; cat /run/glkvm-open/pivot-rc.log
echo "--- shutdown path as the vendor init would run it (by path, in our root):"
/etc/init.d/rcK; cat /userdata/glkvm/sim-rcK-ran
' || fail "pivot boot checks"
"$I" --status
"$I" --confirm
step "boot 3 (fresh container, same /userdata): flag is spent -> stock"
docker rm -f $C >/dev/null
docker run -d --name $C --privileged --hostname vendor -v $V:/userdata "$IMG" sleep 100000 >/dev/null
if [ -n "$STOCK" ] && [ -r "$STOCK" ]; then cat "$STOCK"; else printf '#!/bin/sh\ncase "$1" in start) echo OK ;; esac\nexit $?\n'; fi | $KVM_SSH "$vendor_setup"
$KVM_SSH 'cp /userdata/glkvm/hook.sh /etc/init.d/S09re-mountall.sh; /etc/init.d/rcS; [ ! -e /run/glkvm-open/pivot ] && grep -q S98kvmd /run/vendor-ran && echo "stock boot, vendor scripts ran"; tail -n 3 /userdata/glkvm/hook.log' || fail "boot after a trial was not stock"
step "persistent mode: two unhealthy boots, then stock"
"$I" --boot-ours on
$KVM_SSH 'for n in 1 2 3; do sh /etc/init.d/S09re-mountall.sh dry-run | grep -E "decide|result"; c=$(cat /userdata/glkvm/boot-count); echo $((c+1)) > /userdata/glkvm/boot-count; done'
$KVM_SSH 'sh /etc/init.d/S09re-mountall.sh dry-run | grep -q "result:  next boot is STOCK"' || fail "counter did not stop the persistent mode"
step "uninstall"; "$I" --uninstall --purge; "$I" --status
$KVM_SSH 'cmp /etc/init.d/S09re-mountall.sh /rom/etc/init.d/S09re-mountall.sh && [ ! -e /userdata/glkvm ]' || fail "uninstall left something"
printf '\nALL SIMULATION STEPS PASSED\n'
