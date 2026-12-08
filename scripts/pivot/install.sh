#!/bin/bash
# Stage, arm and remove the glkvm-open pivot boot on a KVM running the stock
# firmware. Runs on the media server; every action on the KVM goes through
#
#   KVM_SSH="<command prefix>"     e.g. KVM_SSH="ssh root@192.168.1.50"
#
# used only as:  $KVM_SSH '<sh script>'  (files travel on stdin; no scp/sftp,
# busybox on the far side). Read docs/PIVOT.md first.
#
#   install.sh --status         what is staged, installed and armed (read-only)
#   install.sh --stage [TAR]    upload the tree (default output/rootfs.tar), verify
#                               every file against the manifest, refresh the web
#                               login from the stock firmware, leave a copy of the
#                               hook in /userdata/glkvm/hook.sh. Arms nothing and
#                               changes nothing the stock firmware reads.
#   install.sh --dry-run [--full]   run the staged hook's dry run on the KVM
#   install.sh --selftest       run the staged hook's branch self-test on the KVM
#   install.sh --install-hook   put the hook in place of /etc/init.d/S09re-mountall.sh
#                               (inert until armed)
#   install.sh --arm [MINUTES]  one-shot: the NEXT boot is ours; it returns to
#                               stock by itself after MINUTES (default 20) unless
#                               confirmed. Does not reboot.
#   install.sh --confirm        during a trial boot: keep this session up
#   install.sh --boot-ours on|off   persistent mode (boot counter guarded)
#   install.sh --disarm         clear try-once and boot-ours
#   install.sh --uninstall [--purge]   disarm, put the stock S09 back; --purge
#                               also deletes /userdata/glkvm (the staged tree)
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
HOOK=$HERE/S09re-mountall.sh
BASE=/userdata/glkvm
KERNEL=${GLKVM_KERNEL:-6.1.141}      # override only for test-in-docker.sh
: "${KVM_SSH:?set KVM_SSH to the command prefix that runs a shell command on the KVM as root}"

die() { echo "install.sh: $*" >&2; exit 1; }
say() { echo "== $*"; }
# shellcheck disable=SC2086
remote() { $KVM_SSH "$1"; }

# Shell fragments shared by the remote scripts.
R_COMMON='
BASE=/userdata/glkvm
S09=/etc/init.d/S09re-mountall.sh
STOCK=/rom/etc/init.d/S09re-mountall.sh
is_stock_system() { [ -r "$STOCK" ] && grep -q " / overlay " /proc/mounts && [ ! -e /run/glkvm-open/pivot ]; }
hook_installed() { grep -q "^# GLKVM-PIVOT-HOOK" "$S09" 2>/dev/null; }
'

need_stock() {
	remote "$R_COMMON"'
if [ -e /run/glkvm-open/pivot ]; then echo "the KVM is running OUR system (pivot boot): do this from the stock firmware" >&2; exit 1; fi
is_stock_system || { echo "this does not look like the stock firmware (no /rom, or root is not the overlay)" >&2; exit 1; }
' || die "refusing"
}

cmd_status() {
	remote "$R_COMMON"'
echo "kernel:        $(uname -r)"
if [ -e /run/glkvm-open/pivot ]; then
	echo "running:       OUR system, pivot boot ($(cat /run/glkvm-open/pivot)), image $(cat /etc/glkvm-open/version 2>/dev/null)"
	echo "confirmed:     $([ -e $BASE/confirmed ] && echo yes || echo no)"
else
	echo "running:       stock firmware"
	if hook_installed; then echo "hook:          INSTALLED ($(sed -n "2p" $S09))";
	elif cmp -s "$S09" "$STOCK"; then echo "hook:          not installed (S09 is the stock file)";
	else echo "hook:          S09 is neither the stock file nor our hook (!)"; fi
fi
if [ -d $BASE/root ]; then
	echo "staged tree:   $(cat $BASE/root/etc/glkvm-open/version 2>/dev/null), $(cat $BASE/tree.count 2>/dev/null) entries, id $(cut -c1-16 $BASE/tree.id 2>/dev/null), $(du -sm $BASE/root 2>/dev/null | cut -f1) MiB"
else
	echo "staged tree:   none"
fi
echo "try-once:      $([ -e $BASE/try-once ] && echo ARMED || echo no)   (trial minutes: $(cat $BASE/trial-minutes 2>/dev/null || echo 20))"
echo "boot-ours:     $([ -e $BASE/boot-ours ] && echo ON || echo off)   (boot counter: $(cat $BASE/boot-count 2>/dev/null || echo 0))"
echo "web login:     $([ -s /userdata/glkvm-open/kvmd-user/htpasswd ] && echo "present in /userdata/glkvm-open/kvmd-user" || echo "none staged")"
echo "userdata free: $(df -Pm /userdata | tail -n 1 | awk "{ print \$4 }") MiB"
for f in hook.log pivot.log; do [ -s $BASE/$f ] && { echo "--- last lines of $f"; tail -n 6 $BASE/$f; }; done
exit 0
'
}

make_manifest() { # tar -> manifest on stdout: "sha256  ./path" for every regular file
	python3 -I - "$1" <<'PY'
import hashlib, sys, tarfile
t = tarfile.open(sys.argv[1])
members = {m.name: m for m in t.getmembers()}
out = []
for m in t.getmembers():
    src = m
    if m.islnk():                      # hard link: same content as its target
        src = members.get(m.linkname) or members.get("./" + m.linkname.lstrip("./"))
        if src is None:
            sys.exit("hard link target missing for " + m.name)
    elif not m.isreg():
        continue
    h = hashlib.sha256()
    f = t.extractfile(src)
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
    name = "./" + m.name.lstrip("./")
    if "\n" in name or name.endswith(" "):
        sys.exit("unsupported file name in the tar: %r" % name)
    out.append("%s  %s" % (h.hexdigest(), name))
print("\n".join(sorted(out, key=lambda l: l.split("  ", 1)[1])))
PY
}

cmd_stage() {
	tar=${1:-$REPO/output/rootfs.tar}
	[ -s "$tar" ] || die "$tar not found (build first, or give the tar)"
	need_stock
	tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
	say "building the manifest from $tar"
	make_manifest "$tar" > "$tmp/manifest.sha256"
	n=$(wc -l < "$tmp/manifest.sha256")
	id=$(sha256sum < "$tmp/manifest.sha256" | cut -d' ' -f1)
	# every file the hook insists on must be in this image
	for f in $(sed -n '/^GLKVM_KEYFILES="/,/"$/p' "$HOOK" | tr -d '"' | sed 's/^GLKVM_KEYFILES=//'); do
		grep -q "  \./$f\$" "$tmp/manifest.sha256" || die "the image has no $f (the hook checks it at boot): wrong or unprovisioned image?"
	done
	tar -tf "$tar" | grep -qx './etc/glkvm-open/UNPROVISIONED' && die "this is an UNPROVISIONED image (no SSH keys): it could not be reached after the pivot"
	say "$n files, tree id ${id:0:16}"

	remote "$R_COMMON"'
free=$(df -Pm /userdata | tail -n 1 | awk "{ print \$4 }")
[ "$(uname -r)" = "'"$KERNEL"'" ] || { echo "kernel is $(uname -r), the image is for '"$KERNEL"'" >&2; exit 1; }
[ "$free" -ge 450 ] || { echo "only $free MiB free on /userdata (need 450)" >&2; exit 1; }
mkdir -p $BASE && rm -rf $BASE/root.new && mkdir $BASE/root.new
' || die "preflight failed"

	say "uploading and unpacking the tree ($(du -m "$tar" | cut -f1) MiB)"
	remote 'cd /userdata/glkvm/root.new && tar -xf - 2>/tmp/glkvm-untar.err; rc=$?; grep -v "Removing leading" /tmp/glkvm-untar.err | head -5 >&2; exit $rc' < "$tar" \
		|| die "unpacking failed (the partial tree is in $BASE/root.new)"
	remote 'cat > /userdata/glkvm/manifest.sha256.new' < "$tmp/manifest.sha256"
	remote 'cat > /userdata/glkvm/hook.sh.new' < "$HOOK"

	say "verifying every file on the KVM"
	remote "$R_COMMON"'
cd $BASE/root.new || exit 1
[ "$(sha256sum < $BASE/manifest.sha256.new | cut -d" " -f1)" = "'"$id"'" ] || { echo "manifest was damaged in transit" >&2; exit 1; }
[ "$(sha256sum < $BASE/hook.sh.new | cut -d" " -f1)" = "'"$(sha256sum < "$HOOK" | cut -d' ' -f1)"'" ] || { echo "hook was damaged in transit" >&2; exit 1; }
bad=$(sha256sum -c $BASE/manifest.sha256.new 2>/dev/null | grep -vc ": OK$")
[ "$bad" = 0 ] || { echo "$bad file(s) do not match the manifest" >&2; exit 1; }
sh -n $BASE/hook.sh.new || { echo "the hook does not parse with this shell" >&2; exit 1; }
[ "$(stat -c %u:%g usr/bin/busybox)" = 0:0 ] || { echo "files are not owned by root after unpacking" >&2; exit 1; }
# swap the trees; the old one goes only after the new one is in place
rm -rf $BASE/root.old
[ -d $BASE/root ] && mv $BASE/root $BASE/root.old
mv $BASE/root.new $BASE/root
mv -f $BASE/manifest.sha256.new $BASE/manifest.sha256
mv -f $BASE/hook.sh.new $BASE/hook.sh; chmod 755 $BASE/hook.sh
echo "'"$id"'" > $BASE/tree.id
echo "'"$KERNEL"'" > $BASE/kernel
find $BASE/root -xdev | wc -l > $BASE/tree.count
rm -rf $BASE/root.old
# web login: the stock firmware'"'"'s current one (the image carries a locked placeholder)
mkdir -p /userdata/glkvm-open/kvmd-user
if [ -s /etc/kvmd/user/htpasswd ]; then
	cp /etc/kvmd/user/htpasswd /userdata/glkvm-open/kvmd-user/htpasswd.tmp && chmod 600 /userdata/glkvm-open/kvmd-user/htpasswd.tmp \
		&& mv -f /userdata/glkvm-open/kvmd-user/htpasswd.tmp /userdata/glkvm-open/kvmd-user/htpasswd && echo "web login: copied from the stock firmware"
else
	echo "web login: the stock firmware has no /etc/kvmd/user/htpasswd; NOT copied" >&2
fi
sync
echo "staged: $(cat $BASE/root/etc/glkvm-open/version), $(cat $BASE/tree.count) entries"
if hook_installed && ! cmp -s $S09 $BASE/hook.sh; then echo "NOTE: the installed hook differs from the staged one: run --install-hook"; fi
' || die "staging failed; nothing was armed"
	say "staged. Next: --dry-run, --selftest, then --install-hook and --arm"
}

need_staged() { remote '[ -x /userdata/glkvm/hook.sh ] && [ -d /userdata/glkvm/root ]' || die "nothing staged: run --stage first"; }

cmd_dry_run() { need_staged; remote "sh $BASE/hook.sh dry-run ${1:-}"; }
cmd_selftest() { need_staged; remote "sh $BASE/hook.sh selftest"; }

cmd_install_hook() {
	need_stock; need_staged
	remote "$R_COMMON"'
[ "$(sha256sum < $BASE/hook.sh | cut -d" " -f1)" = "'"$(sha256sum < "$HOOK" | cut -d' ' -f1)"'" ] || { echo "staged hook is not this checkout'"'"'s hook: run --stage again" >&2; exit 1; }
if ! hook_installed && ! cmp -s $S09 $STOCK; then echo "$S09 is neither the stock file nor our hook: not touching it" >&2; exit 1; fi
sh -n $BASE/hook.sh || exit 1
sh $BASE/hook.sh check || { echo "the staged tree does not pass the hook'"'"'s own check" >&2; exit 1; }
# through the mounted overlay; dot-name so a boot in between cannot pick up a half-written S??* file
cp $BASE/hook.sh /etc/init.d/.glkvm-S09.new && chmod 755 /etc/init.d/.glkvm-S09.new && mv -f /etc/init.d/.glkvm-S09.new $S09 && sync
cmp -s $S09 $BASE/hook.sh && echo "hook installed (inert until armed)"
'
}

cmd_arm() {
	min=${1:-20}
	case "$min" in ''|*[!0-9]*) die "minutes must be a number" ;; esac
	need_stock; need_staged
	remote "$R_COMMON"'
hook_installed || { echo "hook not installed: run --install-hook" >&2; exit 1; }
cmp -s $S09 $BASE/hook.sh || { echo "installed hook differs from the staged one: run --install-hook" >&2; exit 1; }
sh $S09 check || { echo "tree check failed: not arming" >&2; exit 1; }
[ -s $BASE/root/root/.ssh/authorized_keys ] || exit 1
rm -f $BASE/confirmed
echo '"$min"' > $BASE/trial-minutes
: > $BASE/try-once && sync
sh $S09 dry-run
echo
echo "ARMED: the next boot runs our system once. It reboots back to stock after '"$min"' minutes"
echo "unless you run: install.sh --confirm   (or: touch /userdata/glkvm/confirmed on the KVM)"
'
}

cmd_confirm() {
	remote '[ -e /run/glkvm-open/pivot ] || { echo "not in a pivot boot" >&2; exit 1; }; : > /userdata/glkvm/confirmed && sync && echo "confirmed: this session stays up; the next boot is stock unless armed again"'
}

cmd_boot_ours() {
	case "${1:-}" in
	on)  need_staged; remote "$R_COMMON"'hook_installed || [ -e /run/glkvm-open/pivot ] || { echo "hook not installed" >&2; exit 1; }
echo 0 > $BASE/boot-count && : > $BASE/boot-ours && sync && echo "boot-ours ON: every boot is ours until two in a row fail to report healthy"' ;;
	off) remote 'rm -f /userdata/glkvm/boot-ours /userdata/glkvm/boot-count; sync; echo "boot-ours off"' ;;
	*) die "--boot-ours on|off" ;;
	esac
}

cmd_disarm() { remote 'rm -f /userdata/glkvm/try-once /userdata/glkvm/boot-ours /userdata/glkvm/boot-count; sync; echo "disarmed: the next boot is stock"'; }

cmd_uninstall() {
	need_stock
	remote "$R_COMMON"'
rm -f $BASE/try-once $BASE/boot-ours $BASE/boot-count; sync
if hook_installed; then
	# Not "rm": deleting through the overlay leaves a whiteout and the stock
	# script would be gone too. Put the stock content back instead.
	cp -p $STOCK /etc/init.d/.glkvm-S09.new && mv -f /etc/init.d/.glkvm-S09.new $S09 && sync
fi
cmp -s $S09 $STOCK && echo "S09re-mountall.sh is the stock file again" || { echo "S09 still differs from stock (!)" >&2; exit 1; }
'
	if [ "${1:-}" = --purge ]; then
		remote 'rm -rf /userdata/glkvm; sync; echo "removed /userdata/glkvm (kept /userdata/glkvm-open: our config and host keys)"'
	fi
}

case "${1:-}" in
--status) cmd_status ;;
--stage) cmd_stage "${2:-}" ;;
--dry-run) cmd_dry_run "${2:-}" ;;
--selftest) cmd_selftest ;;
--install-hook) cmd_install_hook ;;
--arm) cmd_arm "${2:-}" ;;
--confirm) cmd_confirm ;;
--boot-ours) cmd_boot_ours "${2:-}" ;;
--disarm) cmd_disarm ;;
--uninstall) cmd_uninstall "${2:-}" ;;
*) sed -n '2,/^set -euo/p' "$0" | sed 's/^# \{0,1\}//; /^set -euo/d'; exit 2 ;;
esac
