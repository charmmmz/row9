"""Only local fixtures. No login or rating requests go to Douban."""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from app import douban_browser as browser, douban_connection as connection, douban_sandbox as sandbox
from app.movie_tickets import TicketError


class LocalBrowserTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.parent = Path(tmp.name).resolve()
        self.profiles = self.parent / "profiles"
        for replacement in (
            patch.object(sandbox, "PROFILES", self.profiles),
            patch.object(connection, "_browser", None),
            patch.dict(os.environ, ROW9_DOUBAN_ENABLED="true"),
        ):
            replacement.start()
            self.addCleanup(replacement.stop)

    def test_disabled_and_unsupported_hosts_never_launch(self):
        with patch.object(browser.webdriver, "Chrome") as chrome:
            with patch.dict(os.environ, ROW9_DOUBAN_ENABLED="false"):
                self.assertEqual(connection.call("viewer", "status"), {"state": "disabled"})
                with self.assertRaises(TicketError):
                    connection.call("viewer", "start")
            with patch.object(sandbox, "abi", return_value=3):
                with self.assertRaisesRegex(TicketError, "Landlock"):
                    connection.call("viewer", "start")
            with patch.object(sandbox, "abi", return_value=7):
                self.assertEqual(connection.call("viewer", "status"), {"state": "disconnected"})
            chrome.assert_not_called()

    def test_restart_keeps_only_completed_sessions_and_no_symlinks_are_followed(self):
        self.profiles.mkdir(mode=0o700)
        ready = self.profiles / ("a" * 64)
        partial = self.profiles / ("b" * 64)
        foreign = self.parent / "not-a-profile"
        for path in (ready, partial, foreign):
            path.mkdir(mode=0o700)
        marker = ready / ".connected"
        marker.write_text("f"*32)
        marker.chmod(0o600)
        (partial / "temporary").touch()
        (self.profiles / ("c"*64)).symlink_to(foreign)
        with patch.object(sandbox, "abi", return_value=7):
            worker = browser.Browser.local()
        self.assertEqual(worker.handle(dict(owner=ready.name, action="status"))["state"], "connected")
        self.assertFalse(partial.exists())
        with self.assertRaises(browser.Unavailable):
            worker.handle(dict(owner="c"*64, action="start"))
        self.assertTrue(foreign.is_dir())
        marker.unlink()
        marker.symlink_to(foreign)
        with self.assertRaises(browser.Unavailable):
            worker.handle(dict(owner=ready.name, action="status"))

    def test_failed_launch_never_falls_back_or_inherits_application_environment(self):
        root = self.parent / ("a" * 64)
        root.mkdir(mode=0o700)
        with patch.dict(os.environ, API_KEY="test-only", DISPLAY=":99", HTTPS_PROXY="example.invalid"), \
                patch.object(browser.webdriver, "Chrome", side_effect=OSError) as chrome, \
                patch.object(browser.RestrictedDriver, "stop"):
            with self.assertRaises(browser.Unavailable):
                with browser.chromium(root):
                    self.fail("unrestricted browser")
            chrome.assert_called_once()
            service = chrome.call_args.kwargs["service"]
            self.assertIsInstance(service, browser.RestrictedDriver)
            self.assertEqual(service.command_line_args()[:3], ["-ISB", sandbox.__file__, root.name])
            self.assertFalse({"API_KEY", "DISPLAY", "HTTPS_PROXY", "NASTOOL_CONFIG"} & service.env.keys())
            self.assertFalse(Path(service.env["HOME"]).exists())
            options = chrome.call_args.kwargs["options"]
            self.assertIn("--remote-debugging-pipe", options.arguments)
            self.assertFalse(options.accept_insecure_certs)

    @unittest.skipUnless(sandbox.abi() >= 4 and Path(sandbox.CHROME).exists(),
                         "requires the Linux Row 9 image and kernel Landlock ABI 4")
    def test_kernel_policy_in_a_child_process(self):
        # The test never locks down the unittest process or accesses real profiles.
        result = subprocess.run([sys.executable, "-B", "-c", """
import errno
import socket
import sys
from pathlib import Path
from app.douban_sandbox import restrict

root = Path(sys.argv[1])
profile, scratch = root / "profile", root / "scratch"
profile.mkdir()
scratch.mkdir()
others = [root / name for name in ("config", "media", "other-account")]
for path in others:
    path.write_text("fixture")
    path.chmod(0o666)
link = profile / "link"
link.symlink_to(others[0])
restrict(profile, scratch, 57731)
for allowed in (profile, scratch):
    (allowed / "ok").write_text("ok")
    assert (allowed / "ok").read_text() == "ok"
for path in [*others, link]:
    for mode in ("r", "a"):
        try:
            path.open(mode).close()
        except PermissionError:
            continue
        raise AssertionError("unexpected access")
with socket.socket() as client:
    assert client.connect_ex(("127.0.0.1", 3000)) == errno.EACCES
""", str(self.parent)], capture_output=True, timeout=10, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
