"""Exercise host scripts on disposable trees without running Buildroot."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Fixture(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.env = {"PATH": os.environ["PATH"], "TMPDIR": tmp.name}


class PostBuild(Fixture):
    def setUp(self):
        super().setUp()
        self.target = self.base / "tree"
        for folder in ("etc/init.d", "var/lib"):
            (self.target / folder).mkdir(parents=True)
        (self.target / "etc/shadow").write_text("root:*:::::::\n")
        (self.target / "etc/init.d/S10udev").touch(mode=0o755)
        hook = Path("br-external/board/rm10/post-build.sh")
        self.script = self.base / hook
        self.script.parent.mkdir(parents=True)
        shutil.copy(ROOT / hook, self.script)
        self.env["GLKVM_ALLOW_UNPROVISIONED"] = "1"
        for var, subdir in (("GLKVM_KMODS", "kernel"), ("GLKVM_KMODS_OPEN", "kernel/open")):
            cache = self.base / subdir
            cache.mkdir()
            self.env[var] = str(cache)
            (cache / "fixture.ko").write_bytes(b"module")
            digest = hashlib.sha256(b"module").hexdigest()
            (cache / "kmods.sha256").write_text(f"{digest}  fixture.ko\n")
        self.release = cache / "RELEASE"
        self.release.write_text("6.1.172\n")
        (cache / "firmware").mkdir()
        (cache / "firmware/fmacfw_8800d80_u02.bin").write_bytes(b"firmware")

    def hook(self, **settings):
        (self.target / "etc/init.d/pivot-entry").write_text("# GLKVM-PIVOT-ENTRY\n")
        return subprocess.run(["sh", self.script, self.target], env={**self.env, **settings},
                              capture_output=True, text=True)

    def test_incremental_skip(self):
        first = self.hook(GLKVM_HTPASSWD="locked")
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual(len(list(self.target.rglob("fixture.ko"))), 2)
        marker = self.target / "etc/glkvm-open/WEB-LOGIN-LOCKED"
        self.assertTrue(marker.exists())
        second = self.hook(GLKVM_ALLOW_NO_KMODS="1")
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertFalse(list(self.target.rglob("fixture.ko")))
        self.assertFalse((self.target / "usr/lib/firmware/aic8800D80").exists())
        self.assertFalse(marker.exists())

    def test_wrong_release_preserves_unrelated_files(self):
        keep = self.target / "usr/lib/modules/other"
        keep.mkdir(parents=True)
        self.release.write_text("other\n")
        result = self.hook()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expected release", result.stderr)
        self.assertTrue(keep.exists())

    def test_bad_module(self):
        (self.release.parent / "fixture.ko").write_bytes(b"changed")
        result = self.hook()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("differs", result.stderr)


class VerifyImage(Fixture):
    def setUp(self):
        super().setUp()
        self.script = self.base / "verify-image.sh"
        shutil.copy(ROOT / "scripts/verify-image.sh", self.script)
        self.tree = self.base / "tree"
        (self.tree / "dev").mkdir(parents=True)
        (self.tree / "dev/node").touch()
        (self.tree / "payload").touch()
        self.tmp = self.base / "tmp"
        self.tmp.mkdir()
        self.env["TMPDIR"] = str(self.tmp)
        # Stand in for the image checks. Distinguish extraction errors
        # from verifier failures and check that the wrapper passes status on.
        (self.base / "verify_image.py").write_text("""
import sys
from pathlib import Path
root = Path(sys.argv[1])
assert (root / "payload").exists()
assert (root / "dev").is_dir()
assert not (root / "dev/node").exists()
sys.exit(17)
""")

    def verify(self, archive):
        result = subprocess.run(["sh", self.script, archive], env=self.env, capture_output=True)
        self.assertEqual(list(self.tmp.iterdir()), [])
        return result

    def test_tar(self):
        archive = self.base / "sample.tar"
        subprocess.run(["tar", "-cf", archive, "-C", self.tree, "."], check=True)
        result = self.verify(archive)
        self.assertEqual(result.returncode, 17, result.stderr)

    @unittest.skipUnless(shutil.which("mksquashfs") and shutil.which("unsquashfs"), "needs squashfs-tools")
    def test_squashfs(self):
        archive = self.base / "sample.squashfs"
        subprocess.run(["mksquashfs", self.tree, archive, "-processors", "1", "-quiet", "-no-progress"],
                       check=True, env=self.env)
        result = self.verify(archive)
        self.assertEqual(result.returncode, 17, result.stderr)

    def test_broken_tar_stops_before_verification(self):
        archive = self.base / "broken.tar"
        archive.write_bytes(b"broken")
        (self.base / "verify_image.py").write_text("raise SystemExit(0)")
        self.assertNotEqual(self.verify(archive).returncode, 0)


class Pivot(Fixture):
    def test_hook_selftest(self):
        # Exercise the hook's decision branches only. No mounts or boot actions.
        hook = ROOT / "scripts/pivot/S09re-mountall.sh"
        files = hook.read_text().split('GLKVM_KEYFILES="', 1)[1].split('"', 1)[0].split()
        tree = self.base / "root"
        for folder in "vendor proc sys dev run tmp userdata".split():
            (tree / folder).mkdir(parents=True)
        manifest = []
        for name in files:
            dest = tree / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text("GLKVM-PIVOT-ENTRY" if name.endswith("S10udev") else "fixture")
            manifest.append(f"{hashlib.sha256(dest.read_bytes()).hexdigest()}  ./{name}\n")
        data = "".join(manifest).encode()
        (self.base / "manifest.sha256").write_bytes(data)
        (self.base / "tree.id").write_text(hashlib.sha256(data).hexdigest())
        (self.base / "tree.count").write_text(str(1 + len(list(tree.rglob("*")))))
        (self.base / "kernel").write_text(os.uname().release)
        (self.base / "sync").symlink_to(shutil.which("true"))
        self.env.update(GLKVM_BASE=str(self.base), PATH=f"{self.base}:{self.env['PATH']}")
        result = subprocess.run(["sh", hook, "selftest"], env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("selftest: all branches", result.stdout)


class Dhcp(Fixture):
    hooks = ROOT / "br-external/board/rm10/rootfs-overlay/usr/share/udhcpc/default.script.d"

    def test_independent_time_sources(self):
        script = (self.hooks / "50-chrony").read_text().replace("/run/chrony-dhcp", '"$TMPDIR"')
        (self.base / "chronyc").symlink_to(shutil.which("true"))
        self.env.update(PATH=f"{self.base}:{self.env['PATH']}")

        def lease(interface, event, sources=""):
            env = dict(self.env, interface=interface, ntpsrv=sources)
            subprocess.run(["sh", "-c", script, "hook", event], env=env, check=True)

        lease("eth0", "bound", self.base.name)
        lease("wlan0", "renew")
        self.assertEqual((self.base / "eth0.sources").read_text(), f"server {self.base.name} iburst\n")
        lease("eth0", "deconfig")
        self.assertFalse((self.base / "eth0.sources").exists())
        self.assertTrue((self.base / "wlan0.sources").exists())

    def test_dns_first_per_link(self):
        script = (self.hooks / "60-dns-pin").read_text()
        for prefix in ("/etc/glkvm-open/site", "/userdata/glkvm-open"):
            script = script.replace(prefix, '"$TMPDIR"')
        script = script.replace("/etc/resolv.conf", '"$TMPDIR/resolv.conf"')
        (self.base / "dns.conf").write_text("servers=first\n")
        path = self.base / "resolv.conf"
        lines = [f"nameserver {i} # {link}\n" for i, link in enumerate(("eth0", "wlan0", "eth0"))]
        path.write_text("".join(lines))
        subprocess.run(["sh", "-c", script, "hook", "renew"], env=dict(self.env, interface="eth0"), check=True)
        self.assertEqual(path.read_text(), "".join(lines[:2]))
