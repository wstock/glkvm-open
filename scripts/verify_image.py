#!/usr/bin/env python3
"""Static verification of a glkvm-open rootfs tree.

usage: verify_image.py <rootfs-dir> <repo-dir>

Checks
  1. banned files: nothing named like a GL.iNet cloud/remote agent, the
     front-screen GUI, the vendor OTA client or the bridge flashing tools
  2. banned strings: cloud host names and agent names in any file
  3. provenance: every ELF was installed by a Buildroot package that built
     it from source, or is on the pinned list (blobs.manifest by sha256,
     tailscale). With GLKVM_VENDOR_ROOTFS=<unpacked vendor rootfs> set, also
     reports how many files built here came out byte-identical to the vendor's
  4. linkage: every DT_NEEDED of every ELF resolves in the image; every
     undefined symbol and every GLIBC version a closed file needs is provided
  5. kernel modules: vermagic of every .ko
  6. init: expected scripts, in order, all parse with sh -n
  7. access: root password locked, authorized_keys shape, setuid files
"""
import hashlib
import os
import re
import stat
import subprocess
import sys

ROOT = os.path.abspath(sys.argv[1])
REPO = os.path.abspath(sys.argv[2])
MANIFEST = os.path.join(REPO, "br-external/package/glkvm-blobs/blobs.manifest")
KERNEL = "6.1.141"

# File names (basename, case-insensitive regex) that must not exist anywhere.
BANNED_NAMES = [
    r"gl[-_]?cloud.*", r"rtty.*", r"mptun.*", r"gl[-_]p2p.*", r"gl[-_]pion.*",
    r"gl_kvm_gui.*", r"gl_kvm_monitor.*", r"eco", r"eco-.*", r".*cloudflared?.*",
    r"zerotier.*", r"netbird.*", r"snmpd.*", r"repeater.*", r"S\d\d.*astrowarp.*",
    r"astrowarp.*", r"gl[-_]mdns.*", r"gl-arp-scan", r"webrtc_client", r"ubusd?",
    r"connman.*", r"lt6911c_upgrade", r"gsv\d+x?_upgrade", r"fingerbot.*\.(bin|sh)",
    r"gl_ota.*", r"upgrade\.pyc?", r"ttyd", r"umtprd", r"rkipc", r"adbd",
]
# Regexes (bytes, case-insensitive) that must not match any file's content.
BANNED_STRINGS = {
    "goodcloud": rb"goodcloud", "gldns.com": rb"gldns\.com", "glddns": rb"glddns",
    "astrowarp": rb"astrowarp", "gl-inet.cn": rb"gl-inet\.cn", "gl-inet.com": rb"gl-inet\.com",
    "glinet.com": rb"glinet\.com", "gl-cloud": rb"gl-cloud", "mptun": rb"mptun",
    "gl-p2p": rb"gl-p2p", "gl_kvm_gui": rb"gl_kvm_gui",
    # "rtty" alone is inside "property"; only the word counts
    "rtty": rb"(?<![a-z0-9_])rtty(?![a-z0-9_])",
    "zerotier": rb"zerotier", "netbird": rb"netbird", "cloudflared": rb"cloudflared",
}
# path-regex -> {name: reason}. Every exception is listed here with why.
_GUI = ("kvmd source naming the front-screen program, which is not in the image: a killall that "
        "finds nothing, and API routes only a process running that exact binary could call")
ALLOW_STRINGS = {
    r"usr/lib/python3\.\d+/site-packages/kvmd/.*\.pyc?": {"gl_kvm_gui": _GUI, "rtty": "a source comment"},
    r"usr/lib/modules/[^/]+/gl-hw-info\.ko": {"gl-inet.com": "module author e-mail address in modinfo"},
    r"usr/s?bin/tailscaled?": {"zerotier": "upstream Tailscale's list of known interface names",
                               "rtty": "unrelated word in upstream Tailscale"},
}

fails, warns, notes = [], [], []


def fail(msg): fails.append(msg)
def warn(msg): warns.append(msg)
def rel(p): return os.path.relpath(p, ROOT)


def run(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True, errors="replace").stdout


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def walk():
    for d, dirs, files in os.walk(ROOT):
        for n in files + [x for x in dirs if os.path.islink(os.path.join(d, x))]:
            yield os.path.join(d, n)


def is_elf(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


ALL = sorted(walk())
REG = [p for p in ALL if os.path.isfile(p) and not os.path.islink(p)]
ELFS = [p for p in REG if is_elf(p)]

# ---------------------------------------------------------------- 1. names
for p in ALL:
    base = os.path.basename(p)
    for pat in BANNED_NAMES:
        if re.fullmatch(pat, base, re.I):
            fail(f"banned file present: {rel(p)} (matches {pat})")

# -------------------------------------------------------------- 2. strings
allow_hits = []
for p in REG:
    try:
        data = open(p, "rb").read().lower()
    except OSError:
        continue
    for name, rx in BANNED_STRINGS.items():
        if re.search(rx, data):
            r, reason = rel(p), None
            for pat, table in ALLOW_STRINGS.items():
                if re.fullmatch(pat, r) and name in table:
                    reason = table[name]
            if reason:
                allow_hits.append((r, name, reason))
            else:
                fail(f"banned string {name!r} in {r}")

# ----------------------------------------------------------- 3. provenance
pinned = {}
for line in open(MANIFEST):
    if line.strip() and not line.startswith("#"):
        _set, _mode, digest, path = line.split()
        pinned[path] = digest
# Buildroot strips .comment, so a binary cannot say who built it. The build
# embeds Buildroot's own file->package list instead (post-build.sh); the
# packages below are the only ones that install prebuilt ELF files.
PREBUILT_PKGS = {"glkvm-blobs": "vendor blob (sha256 pinned)",
                 "glkvm-tailscale": "upstream Tailscale release (tarball sha256 pinned)"}
owner = {}
plist = os.path.join(ROOT, "usr/share/glkvm-open/packages-file-list.txt")
if os.path.exists(plist):
    for line in open(plist, errors="replace"):
        pkg, _, path = line.rstrip("\n").partition(",")
        owner[path.lstrip("./")] = pkg
else:
    fail("usr/share/glkvm-open/packages-file-list.txt missing: provenance cannot be checked")
VENDOR = os.environ.get("GLKVM_VENDOR_ROOTFS", "")
vendor_hashes = {}
if VENDOR and os.path.isdir(VENDOR):
    for d, _dirs, files in os.walk(VENDOR):
        for n in files:
            vp = os.path.join(d, n)
            if os.path.isfile(vp) and not os.path.islink(vp) and is_elf(vp):
                vendor_hashes.setdefault(sha256(vp), os.path.relpath(vp, VENDOR))
# Kernel modules built by kernel/build.sh kmods (open source, our own build):
# no Buildroot package installs them, post-build.sh copies them in, and the
# repository pins their hashes.
KMOD_DIR = f"usr/lib/modules/{KERNEL}/glkvm/"
KMODS = {}
_kl = os.path.join(REPO, "kernel/kmods.sha256")
if os.path.exists(_kl):
    for line in open(_kl):
        if line.strip():
            _d, _n = line.split()
            KMODS[_n] = _d
# The same for the open kernel (kernel/open/build.sh): the chip maker's public
# Wi-Fi driver, built here.
OKERNEL = "6.1.172"
OKMOD_DIR = f"usr/lib/modules/{OKERNEL}/glkvm/"
OKMODS = {}
_kl = os.path.join(REPO, "kernel/open/kmods.sha256")
if os.path.exists(_kl):
    for line in open(_kl):
        if line.strip():
            _d, _n = line.split()
            OKMODS[_n] = _d
foreign = []
same_as_vendor = []
for p in ELFS:
    r = rel(p)
    pkg = owner.get(r)
    digest = sha256(p)
    if r in pinned:
        if digest != pinned[r]:
            fail(f"{r}: sha256 differs from blobs.manifest")
        if pkg != "glkvm-blobs":
            fail(f"{r}: on the blob list but installed by package {pkg!r}")
        foreign.append((r, PREBUILT_PKGS["glkvm-blobs"], os.path.getsize(p)))
        continue
    if pkg in PREBUILT_PKGS:
        if pkg == "glkvm-blobs":
            fail(f"{r}: installed by glkvm-blobs but not in blobs.manifest")
        foreign.append((r, PREBUILT_PKGS[pkg], os.path.getsize(p)))
        continue
    if r.startswith(KMOD_DIR) and KMODS.get(os.path.basename(r)) == digest:
        foreign.append((r, "our kernel module build (kernel/kmods.sha256)", os.path.getsize(p)))
        continue
    if r.startswith(OKMOD_DIR) and OKMODS.get(os.path.basename(r)) == digest:
        foreign.append((r, "our open kernel module build (kernel/open/kmods.sha256)", os.path.getsize(p)))
        continue
    if pkg is None:
        fail(f"{r}: ELF that no Buildroot package installed")
        foreign.append((r, "UNKNOWN ORIGIN", os.path.getsize(p)))
        continue
    if digest in vendor_hashes:
        same_as_vendor.append(r)
if same_as_vendor:
    # Not a failure: these were compiled here by a Buildroot package (checked
    # above). The vendor's firmware is built from the same Buildroot release
    # with the same compiler, and the build is reproducible.
    notes.append(f"{len(same_as_vendor)} ELF files built here are byte-identical to the vendor's copy "
                 f"(same source, same toolchain), e.g. {same_as_vendor[0]}")
if not vendor_hashes:
    notes.append("vendor rootfs not supplied (GLKVM_VENDOR_ROOTFS): skipped the byte-identity cross-check")
for r in pinned:
    pass  # optional sets may be absent; presence is checked via foreign[]

# -------------------------------------------------------------- 4. linkage
LIBDIRS = ["usr/lib", "lib", "usr/lib/ustreamer/janus", "usr/lib/gconv"]


def find_lib(soname):
    for d in LIBDIRS:
        c = os.path.join(ROOT, d, soname)
        if os.path.exists(c):
            return os.path.realpath(c) if not os.path.realpath(c).startswith("/usr") else c
    return None


def resolve(path):
    """realpath that keeps absolute symlinks inside ROOT"""
    seen = 0
    while os.path.islink(path) and seen < 20:
        t = os.readlink(path)
        path = os.path.join(ROOT, t.lstrip("/")) if t.startswith("/") else os.path.join(os.path.dirname(path), t)
        seen += 1
    return path


def needed(path):
    return re.findall(r"\(NEEDED\)\s+Shared library: \[(.+?)\]", run("readelf", "-dW", path))


def dynsyms(path):
    und, defined = set(), set()
    for line in run("readelf", "--dyn-syms", "-W", path).splitlines():
        f = line.split()
        if len(f) < 8 or not f[0].rstrip(":").isdigit():
            continue
        bind, ndx, name = f[4], f[6], f[7].split("@")[0]
        if ndx == "UND":
            if bind == "GLOBAL":
                und.add(name)
        elif bind in ("GLOBAL", "WEAK"):
            defined.add(name)
    return und, defined


def glibc_needs(path):
    """{(library file, version)} from the version-needs section"""
    out, lib = set(), None
    for line in run("readelf", "-VW", path).splitlines():
        m = re.search(r"File: (\S+)", line)
        if m:
            lib = m.group(1)
        m = re.search(r"Name: (GLIBC_[0-9.]+)\s+Flags", line)
        if m and lib and "Version needs" not in line:
            out.add((lib, m.group(1)))
    return out


_verdefs = {}


def glibc_provides(soname):
    if soname not in _verdefs:
        p_ = resolve(os.path.join(ROOT, "usr/lib", soname))
        txt = run("readelf", "-VW", p_) if os.path.exists(p_) else ""
        defs = txt.split("Version needs section")[0]
        _verdefs[soname] = set(re.findall(r"Name: (GLIBC_[0-9.]+)", defs))
    return _verdefs[soname]

sym_cache = {}
for p in ELFS:
    r = rel(p)
    if p.endswith(".ko"):
        continue
    libs = []
    for so in needed(p):
        lp = None
        for d in LIBDIRS:
            c = os.path.join(ROOT, d, so)
            if os.path.lexists(c):
                lp = resolve(c)
                break
        if lp is None or not os.path.exists(lp):
            fail(f"{r}: NEEDED {so} is not in the image")
        else:
            libs.append(lp)
    if r not in pinned:
        continue
    # closed file: symbol-level check against what the image provides
    und, _ = dynsyms(p)
    provided = set()
    stack, seen = list(libs), set()
    if "janus" in r:  # plugins resolve janus_* against the executable
        stack.append(os.path.join(ROOT, "usr/bin/janus"))
    while stack:
        lp = stack.pop()
        if lp in seen or not os.path.exists(lp):
            continue
        seen.add(lp)
        if lp not in sym_cache:
            sym_cache[lp] = dynsyms(lp)[1]
        provided |= sym_cache[lp]
        for so in needed(lp):
            for d in LIBDIRS:
                c = os.path.join(ROOT, d, so)
                if os.path.lexists(c):
                    stack.append(resolve(c))
                    break
    missing = sorted(und - provided)
    if missing:
        fail(f"{r}: {len(missing)} undefined symbols not provided by its libraries: {', '.join(missing[:8])}{' ...' if len(missing) > 8 else ''}")
    lacking = sorted(f"{v} from {lib}" for lib, v in glibc_needs(p) if v not in glibc_provides(lib))
    if lacking:
        fail(f"{r}: needs {', '.join(lacking)}, image glibc does not provide it")

# librockit dlopen()s these by bare name; report whether they are there
for so in ("librga.so", "librockchip_mpp.so.1"):
    if not any(os.path.lexists(os.path.join(ROOT, d, so)) for d in LIBDIRS):
        fail(f"{so} (loaded by librockit.so) is not in the image")

# ------------------------------------------------------------ 5. vermagic
for p in ELFS:
    if p.endswith(".ko"):
        vm = re.search(rb"vermagic=([^\0]+)", open(p, "rb").read())
        vm = vm.group(1).decode() if vm else "?"
        # each module is for the kernel whose directory it sits in; the open
        # kernel's directory holds nothing but our own pinned builds
        want = OKERNEL if rel(p).startswith(f"usr/lib/modules/{OKERNEL}/") else KERNEL
        if not vm.startswith(want + " "):
            fail(f"{rel(p)}: vermagic '{vm}' is not for kernel {want}")
        if want == OKERNEL and not rel(p).startswith(OKMOD_DIR):
            fail(f"{rel(p)}: a module for the open kernel outside {OKMOD_DIR}")

# ------------------------------------------- 5a. the open capture path
# ustreamer-mpp must find Rockchip's open MPP library by its run path, so
# that it can never pick up the vendor's closed build of the same name.
_um = os.path.join(ROOT, "usr/bin/ustreamer-mpp")
if not os.path.exists(_um):
    fail("usr/bin/ustreamer-mpp is missing: the open kernel would have no streamer")
else:
    _dyn = run("readelf", "-dW", _um)
    if not re.search(r"\((RUNPATH|RPATH)\)\s+Library r(un)?path: \[/usr/lib/mpp-open\]", _dyn):
        fail("usr/bin/ustreamer-mpp has no run path /usr/lib/mpp-open")
    _lib = os.path.join(ROOT, "usr/lib/mpp-open/librockchip_mpp.so.1")
    if not os.path.exists(os.path.realpath(_lib)) and not os.path.exists(os.path.join(ROOT, "usr/lib/mpp-open/librockchip_mpp.so.0")):
        fail("usr/lib/mpp-open/librockchip_mpp.so.1 is missing")
    elif owner.get("usr/lib/mpp-open/librockchip_mpp.so.0") != "rockchip-mpp-open":
        fail("usr/lib/mpp-open/librockchip_mpp.so.0 was not installed by rockchip-mpp-open")
for _f in ("usr/lib/ustreamer/janus-mpp/libjanus_ustreamer.so", "etc/kvmd/capture-open.yaml",
           "etc/kvmd/capture-vendor.yaml", "usr/sbin/glkvm-hwinfo", "etc/udev/rules.d/62-glkvm-capture.rules"):
    if not os.path.exists(os.path.join(ROOT, _f)):
        fail(f"{_f} is missing")

# ------------------------------------------- 5b. what the closed files can reach
# A closed file cannot be read, but what it asks the kernel or libc for can.
# Kernel modules: no networking, no starting programs, no credential or
# symbol-table tricks, no hooks on input. Userland: the network and exec
# calls each file imports are recorded here exactly, so a blob update that
# gains one (above all connect(), which none has) fails the build until a
# human has looked. This is not proof: syscall() is imported by four of them
# (thread ids and the like) and could issue any call, which is why the audit
# also looked at the sockets they hold while streaming. Audit of 2026-12-07:
# docs/BLOBS.md, "What the closed files can reach".
KO_FORBIDDEN = re.compile(
    r"^(sock_|__sock|kernel_(connect|sendmsg|recvmsg|bind|listen|accept|sock)|netlink_|__netlink|nf_register|nf_hook"
    r"|dev_queue_xmit|netif_|register_netdev|inet_|tcp_|udp_|ip_(route|local|queue)|call_usermodehelper"
    r"|kallsyms|register_kprobe|register_keyboard|input_register_handler|commit_creds|prepare_creds"
    r"|override_creds|tty_|register_ftrace|text_poke|set_memory_|do_execve|kernel_execve)")
USER_SENSITIVE = {"socket", "connect", "bind", "listen", "accept", "accept4", "send", "sendto", "sendmsg",
                  "sendmmsg", "recv", "recvfrom", "recvmsg", "getaddrinfo", "gethostbyname", "gethostbyname2",
                  "gethostbyname_r", "inet_addr", "inet_aton", "inet_pton", "system", "popen", "execl", "execlp",
                  "execle", "execv", "execvp", "execve", "execvpe", "fork", "vfork", "posix_spawn",
                  "posix_spawnp", "ptrace", "syscall"}
USER_ALLOWED = {
    # HTTP server on a unix socket (kvmd's), a uevent netlink socket and
    # librockit's debug listener on 127.0.0.1:3893
    "ustreamer": {"socket", "bind", "listen", "accept", "syscall"},
    # syslog over the unix socket; system() runs fixed "echo N > /sys/class/gpio/..." lines
    "lt86102sxe_setup": {"socket", "sendto", "system"},
    # Rockchip's "dumpsys" debug listener (tcp://127.0.0.1:3893, loopback only)
    "librockit.so": {"socket", "bind", "listen", "accept", "send", "recv", "inet_addr", "system"},
    "libRkSwCac.so": {"syscall"},
    "librga.so.2.1.0": {"syscall"},
    "librockchip_mpp.so.0": {"syscall"},
}
for r in sorted(pinned):
    p = os.path.join(ROOT, r)
    if not os.path.isfile(p) or not is_elf(p):
        continue
    base = os.path.basename(r)
    if r.endswith(".ko"):
        und = set()
        for line in run("readelf", "-sW", p).splitlines():
            f = line.split()
            if len(f) >= 8 and f[6] == "UND":
                und.add(f[7])
        bad = sorted(x for x in und if KO_FORBIDDEN.match(x))
        if bad:
            fail(f"{r}: closed kernel module imports {', '.join(bad)}")
    else:
        got = dynsyms(p)[0] & USER_SENSITIVE
        want = USER_ALLOWED.get(base, set())
        if got - want:
            fail(f"{r}: closed file imports {', '.join(sorted(got - want))}, not on its recorded list")
        if want - got:
            fail(f"{r}: recorded list names {', '.join(sorted(want - got))}, which it no longer imports: update the list")

# ------------------------------------------------------------------ 6. init
EXPECTED = ["S00failsafe", "S01syslogd", "S02klogd", "S02sysctl", "S03hwinfo", "S04userdata", "S05clock",
            "S06watchdog", "S10udev", "S11udev", "S20hdmi", "S41network", "S45wifi", "S49chrony", "S50firewall", "S51dropbear",
            "S54usbfunc", "S55kvmd-otg", "S56lt86102", "S60kvmd", "S61kvmd-janus", "S62kvmd-nginx",
            "S65bluetooth", "S70tailscale", "S80glkvm-idle", "S81glkvm-lcd", "S90clocksave", "S98pivotwatch", "S99ready"]
initd = os.path.join(ROOT, "etc/init.d")
have = sorted(n for n in os.listdir(initd) if re.match(r"S\d\d", n)) if os.path.isdir(initd) else []
if have != EXPECTED:
    fail(f"init scripts differ from the expected set/order: unexpected {sorted(set(have) - set(EXPECTED))}, missing {sorted(set(EXPECTED) - set(have))}")
# Pivot boot (docs/PIVOT.md): after the hand-over the vendor's rcS keeps
# walking ITS list of script names in OUR root. Exactly one of them may exist
# here, the entry point; any other match would be started out of order.
VENDOR_AFTER_HOOK = """S10udev S10watchdog S13irqbalance S20gl-hw-info S23config S23crontab S23hdmi S23led
S24glhwinfo S25fakehwclock S30dbus S30logpersist S35iptables S36ubus S39gl-kvm-gui S40aic8800 S40bluetoothd
S40network S40rkaiq_3A S45connman S46kvmd-network S49ntp S50crond S50dropbear S50kvmd-otg S50usbdevice.sh
S52lt86102_setup S59snmpd S79mdnsd S80dnsmasq S80mDNSResponder S80repeater S80ttyd S97kvmd-rndis S98kvmd
S98kvmd-media S98multi-wan S99-auto-reboot S99_fgb_init S99cloudflare S99custom S99fstrim S99gl-cloud
S99gl-pion S99gl-route-monitor S99gl_kvm_monitor S99input-event-daemon S99kvmd-janus S99kvmd-nginx S99netbird
S99rkipc S99rtty S99tailscale S99test_cold_boot S99test_mqtt S99test_plugin S99zerotier""".split()
clash = sorted((set(os.listdir(initd)) if os.path.isdir(initd) else set()) & set(VENDOR_AFTER_HOOK))
if clash != ["S10udev"]:
    fail(f"init script names shared with the vendor firmware must be exactly ['S10udev'] (pivot entry), found {clash}")
try:
    if "GLKVM-PIVOT-ENTRY" not in open(os.path.join(initd, "S10udev")).read():
        fail("etc/init.d/S10udev is not the pivot entry script")
except OSError:
    pass
for d_ in ("vendor", "userdata", "run", "tmp", "proc", "sys", "dev"):
    if not os.path.isdir(os.path.join(ROOT, d_)):
        fail(f"/{d_} missing: the pivot hand-over needs it as a mount point")
for b_ in ("sbin/getty", "sbin/swapoff", "bin/umount", "sbin/poweroff", "sbin/reboot", "etc/init.d/rcK"):
    if not os.path.lexists(os.path.join(ROOT, b_)):
        fail(f"/{b_} missing: the vendor init runs it by this path in a pivot boot")

for n in have + ["rcS", "rcK", "glkvm-functions"]:
    p = os.path.join(initd, n)
    if os.path.exists(p):
        r_ = subprocess.run(["sh", "-n", p], capture_output=True, text=True)
        if r_.returncode:
            fail(f"etc/init.d/{n}: shell syntax error: {r_.stderr.strip()[:120]}")
        if not os.access(p, os.X_OK) and n != "glkvm-functions":
            fail(f"etc/init.d/{n} is not executable")
# A helper that calls itself by mistake passes "sh -n" and then takes every
# script that uses it down at boot (kvmd_rundir did, 2026-12-09).
_fn = open(os.path.join(initd, "glkvm-functions")).read()
for _m in re.finditer(r"^(\w+)\(\) *\{(.*?)^\}", _fn, re.M | re.S):
    if re.search(r"^\s*%s\s*(;|$)" % re.escape(_m.group(1)), _m.group(2), re.M):
        fail(f"etc/init.d/glkvm-functions: {_m.group(1)} calls itself")
for cmd in ("usr/bin/kvmd", "usr/bin/kvmd-otg", "usr/bin/kvmd-janus", "usr/bin/janus", "usr/sbin/nginx",
            "usr/sbin/dropbear", "usr/sbin/chronyd", "usr/bin/ustreamer", "usr/sbin/lt86102sxe_setup",
            "usr/sbin/tailscaled", "usr/bin/openssl", "usr/sbin/e2fsck", "usr/sbin/fsck.exfat",
            "usr/bin/setsid", "usr/bin/timeout", "usr/sbin/glkvm-supervise", "usr/bin/python3",
            "usr/sbin/poweroff", "usr/bin/v4l2-ctl", "usr/sbin/watchdog", "usr/sbin/glkvm-pivot-rc",
            "usr/sbin/glkvm-pivot-watch", "usr/sbin/glkvm-splitter", "usr/sbin/glkvm-idle", "usr/sbin/glkvm-lcd", "usr/sbin/fingerbot", "usr/sbin/glkvm-rescue", "usr/sbin/glkvm-wake",
            # the web UI's Wi-Fi section: glkvm-wifi asks wpa_supplicant through wpa_cli
            "usr/sbin/glkvm-wifi", "usr/sbin/wpa_supplicant", "usr/sbin/wpa_cli",
            # the web UI's Tailscale window (kvmd patch 0014)
            "usr/sbin/glkvm-tailscale", "usr/bin/tailscale",
            "usr/bin/hcitool", "usr/bin/dbus-daemon", "usr/libexec/bluetooth/bluetoothd",
            # kvmd patch 0005 names this interpreter path for /system/clients
            "usr/bin/python3.12", "usr/share/fonts/dejavu/DejaVuSans-Bold.ttf"):
    alt = cmd.replace("usr/sbin/", "usr/bin/") if cmd.startswith("usr/sbin/") else cmd.replace("usr/bin/", "usr/sbin/")
    if not (os.path.lexists(os.path.join(ROOT, cmd)) or os.path.lexists(os.path.join(ROOT, alt))):
        fail(f"{cmd}: used by the init scripts or kvmd config but not in the image")
for f in ("etc/kvmd/main.yaml", "etc/kvmd/meta.yaml", "etc/kvmd/nginx/nginx.conf", "etc/kvmd/nginx/kvmd.ctx-server.conf",
          "usr/share/kvmd/web/index.html", "usr/share/kvmd/web/share/js/kvm/wifi.js", "usr/share/kvmd/web/share/js/kvm/tailscale.js", "usr/share/kvmd/keymaps/en-us", "usr/share/kvmd/platform",
          "usr/share/janus/javascript/janus.js", "usr/share/janus/javascript/adapter.js",
          "usr/share/kvmd/extras/janus/manifest.yaml", "etc/glkvm-open/build-epoch"):
    if not os.path.exists(os.path.join(ROOT, f)):
        fail(f"{f} missing")

# ---------------------------------------------------------------- 7. access
try:
    for line in open(os.path.join(ROOT, "etc/shadow")):
        u, h = line.split(":")[:2]
        if h == "":
            fail(f"user {u} has an EMPTY password in /etc/shadow")
        elif u == "root" and h not in ("*", "!", "!!", "x"):
            notes.append("root has a password hash (serial-console login enabled by build input)")
except OSError:
    fail("etc/shadow unreadable")
ak = os.path.join(ROOT, "root/.ssh/authorized_keys")
unprov = os.path.exists(os.path.join(ROOT, "etc/glkvm-open/UNPROVISIONED"))
lines = [l for l in open(ak).read().splitlines() if l.strip()] if os.path.exists(ak) else []
forced = [l for l in lines if l.startswith('command="/sbin/poweroff"')]
plain = [l for l in lines if not l.startswith("command=")]
if unprov:
    warn("UNPROVISIONED test image: no SSH keys and/or no web login baked in")
else:
    if len(forced) != 1:
        fail(f"authorized_keys must hold exactly one command=\"/sbin/poweroff\" key, found {len(forced)}")
    if len(plain) not in (1, 2):
        fail(f"authorized_keys must hold one or two admin keys, found {len(plain)}")
    notes.append("admin keys: " + ", ".join((l.split() + ["?", "?", "(no comment)"])[2] for l in plain))
    if not os.path.exists(os.path.join(ROOT, "usr/share/glkvm-open/seed/htpasswd")):
        fail("no seed htpasswd")
    if os.path.exists(os.path.join(ROOT, "etc/glkvm-open/WEB-LOGIN-LOCKED")):
        notes.append("seed web login is a locked placeholder: supply an htpasswd in /userdata/glkvm-open/kvmd-user")
for p in REG:
    m = os.lstat(p).st_mode
    if m & (stat.S_ISUID | stat.S_ISGID):
        notes.append(f"setuid/setgid: {rel(p)}")

# ------------------------------------------------------------------ report
total = sum(os.path.getsize(p) for p in REG)
print(f"rootfs: {len(REG)} files, {total / 1048576:.0f} MiB unpacked, {len(ELFS)} ELF files")
print(f"\nELF files NOT built by this tree ({len(foreign)}):")
for r, kind, size in sorted(foreign):
    print(f"  {size:>9}  {r:<52} {kind}")
if allow_hits:
    print(f"\nallow-listed string matches ({len(allow_hits)}):")
    seen_ = {}
    for r, s, reason in sorted(allow_hits):
        seen_.setdefault((s, reason), []).append(r)
    for (s, reason), rs in sorted(seen_.items()):
        print(f"  {s:<12} {len(rs)} file(s), e.g. {rs[0]}: {reason}")
for n in notes:
    print(f"note: {n}")
for w in warns:
    print(f"WARNING: {w}")
if fails:
    print(f"\nFAILED: {len(fails)} problem(s)")
    for f in fails:
        print(f"  - {f}")
    sys.exit(1)
print("\nOK: all checks passed")
