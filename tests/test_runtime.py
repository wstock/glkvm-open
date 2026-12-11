"""Local tests of the on-box helpers. No network, daemons or hardware."""
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import call, patch

ROOT = Path(__file__).resolve().parents[1]
USR = ROOT / "br-external/board/rm10/rootfs-overlay/usr"
sys.path.insert(0, str(USR / "lib/glkvm-open"))
import glkvmlib

loader = SourceFileLoader("wifi", str(USR / "sbin/glkvm-wifi"))
wifi = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(wifi)


class Sessions(unittest.TestCase):
    def test_incomplete_replies_hold_timer(self):
        for reply in (None, [], {"result": None}, {"success": True},
                      {"success": True, "clients": [None]},
                      {"success": True, "clients": [], "total_connections": 1},
                      {"ok": False, "result": {"success": True, "clients": []}}):
            with self.subTest(reply=reply), patch.object(glkvmlib, "kvmd_get", return_value=reply):
                self.assertIsNone(glkvmlib.web_in_use(60))
                self.assertIsNone(glkvmlib.web_sessions())

    def test_empty_list_is_idle(self):
        with patch.object(glkvmlib, "kvmd_get", return_value={"success": True, "clients": []}):
            self.assertEqual(glkvmlib.web_in_use(60), (0, 0))

    def test_quiet_threshold_and_legacy_clients(self):
        clients = [{}, {"quiet_s": 59}, {"quiet_s": 60}, {"quiet_s": float("inf")}]
        reply = {"ok": True, "result": {"success": True, "clients": clients, "total_connections": 4}}
        with patch.object(glkvmlib, "kvmd_get", return_value=reply):
            self.assertEqual(glkvmlib.web_sessions(), 4)
            self.assertEqual(glkvmlib.web_in_use(60), (3, 1))
            self.assertEqual(glkvmlib.web_in_use(0), (4, 0))


class Wifi(unittest.TestCase):
    def replace(self, obj, attr, **kwargs):
        p = patch.object(obj, attr, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.old = self.base / "saved"
        self.new = self.base / "trial"
        self.replace(glkvmlib, "RUN", new=tmp.name)
        self.addr = self.replace(glkvmlib, "iface_addr", return_value="")
        for attr, value in (("DIR", tmp.name), ("CONF", str(self.old)), ("NEW", str(self.new)),
                            ("LOCK", str(self.base / "lock"))):
            self.replace(wifi, attr, new=value)
        self.init = self.replace(wifi, "init", return_value=0)
        self.replace(wifi, "log")
        self.replace(wifi, "results", return_value=[])
        self.replace(os, "sync")
        self.replace(wifi.time, "sleep")
        self.name = self.base.name
        self.link = self.replace(wifi, "link", return_value=dict(associated=True, ssid=self.name, address=True))
        self.old.write_bytes(b"original")
        self.new.write_bytes(b"candidate")
        glkvmlib.write_state(wifi.STATE, {"state": "trying", "ssid": self.name})

    def check_rollback(self):
        self.assertEqual(self.old.read_bytes(), b"original")
        self.assertFalse(self.new.exists())
        self.assertEqual(self.init.call_args_list[-2:], [call("stop"), call("start")])
        self.assertEqual(glkvmlib.read_state(wifi.STATE)["state"], "failed")

    def test_success(self):
        wifi.apply()
        self.assertEqual(self.old.read_bytes(), b"candidate")
        self.assertFalse(self.new.exists())
        self.assertEqual(glkvmlib.read_state(wifi.STATE)["state"], "ok")

    def test_stale_address(self):
        self.addr.return_value = True
        wifi.apply()
        self.link.assert_not_called()
        self.check_rollback()

    def test_timeout(self):
        with patch.object(wifi, "TRY_SECONDS", 0):
            wifi.apply()
        self.check_rollback()

    def test_save_failure(self):
        replace = os.replace

        def fail_commit(src, dst):
            if dst == wifi.CONF:
                raise OSError
            replace(src, dst)

        with patch.object(os, "replace", fail_commit):
            wifi.apply()
        self.check_rollback()

    def test_worker_launch_failure(self):
        request = json.dumps(dict(ssid=self.name, country="GB"))
        with patch.object(subprocess, "Popen", side_effect=OSError), \
                patch.object(sys, "stdin", io.StringIO(request)), \
                patch.object(sys, "stdout", io.StringIO()), self.assertRaises(SystemExit) as result:
            wifi.set_network()
        self.assertEqual(result.exception.code, 1)
        self.init.assert_not_called()
        self.assertFalse(self.new.exists())
        self.assertEqual(self.old.read_bytes(), b"original")
        self.assertEqual(glkvmlib.read_state(wifi.STATE)["state"], "failed")
        os.close(wifi.lock())

    def test_off_with_read_only_settings(self):
        fd = wifi.lock()
        self.addCleanup(os.close, fd)
        with patch.object(wifi, "lock", return_value=fd), patch.object(os, "unlink", side_effect=PermissionError), \
                patch.object(sys, "stdout", io.StringIO()), self.assertRaises(SystemExit) as result:
            wifi.off()
        self.assertEqual(result.exception.code, 1)
        self.init.assert_not_called()
        self.assertTrue(self.old.exists())

    def test_lock_handoff(self):
        # A real subprocess keeps the passed descriptor open until stdin closes.
        popen = subprocess.Popen
        workers = []

        def spawn(args, **kwargs):
            fd = int(args[-1])
            self.assertEqual(kwargs["pass_fds"], (fd,))
            self.assertIsNone(wifi.lock())
            workers.append(popen([sys.executable, "-c", "input()"], stdin=subprocess.PIPE, pass_fds=(fd,)))
            return workers[-1]

        request = json.dumps(dict(ssid=self.name, country="GB"))
        with patch.object(subprocess, "Popen", spawn), patch.object(sys, "stdin", io.StringIO(request)), \
                patch.object(sys, "stdout", io.StringIO()), self.assertRaises(SystemExit) as result:
            wifi.set_network()
        with workers[0] as worker:
            self.assertEqual(result.exception.code, 0)
            self.assertIsNone(wifi.lock())
            worker.communicate(b"done\n", timeout=5)
        self.assertEqual(worker.returncode, 0)
        os.close(wifi.lock())
