"""Offline checks for the HEJO no-agent job and installer."""

import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest

SOURCE = Path(__file__).resolve().parent / "recall-cron"
FAKE = """
import pathlib, sys
args = sys.argv[1:]
job = pathlib.Path("fake-job")
if args == ["cron", "list", "--all"]:
    print(job.read_text() if job.exists() else "No scheduled jobs in profile 'default'.")
elif args == ["cron", "create", "every 10m", "--no-agent", "--script",
              "hejo-recall.py", "--deliver", "local", "--name", "hejo-recall"]:
    assert not job.exists()
    job.write_text('''  aabbcc112233 [active]
    Name:      hejo-recall
    Schedule:  every 10m
    Deliver:   local
    Script:    hejo-recall.py
    Mode:      no-agent (script stdout delivered directly)''')
elif args == ["cron", "remove", "aabbcc112233"]:
    job.unlink()
else:
    sys.exit(1)
"""


class RecallCron(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.env = dict(HOME=tmp.name, HERMES_HOME=tmp.name, PATH=tmp.name)
        fake = self.home / "hermes"
        fake.write_text(f"#!{sys.executable}\n" + FAKE)
        fake.chmod(0o700)
        self.root = self.home / "hejo_app" / "recall"
        self.request = self.root / "cron-request.json"
        self.tick = self.root / "cron-tick.json"
        self.installed = self.home / "scripts" / "hejo-recall.py"
        self.job = self.home / "fake-job"
        self.valid = {"nonce": "ab" * 16, "expires": int(time.time()) + 600}

    def invoke(self, *args, ok=True):
        result = subprocess.run([sys.executable, "-I", *args], cwd=self.home,
                                env=self.env, capture_output=True, timeout=10)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(result.returncode, 0 if ok else 1, result.stderr)

    def prepare(self):
        self.root.mkdir(parents=True, mode=0o700)
        self.request.write_text(json.dumps(self.valid))
        self.request.chmod(0o600)

    def test_install_run_and_uninstall_twice(self):
        for _ in range(2):
            self.invoke(SOURCE / "manage.py", "install")
        self.invoke(self.installed)
        self.assertFalse(self.root.parent.exists())
        self.prepare()
        self.tick.write_text("old")
        self.tick.chmod(0o600)
        start = int(time.time())
        with self.tick.open() as previous:
            self.invoke(self.installed)
            self.assertEqual(previous.read(), "old")
        value = json.loads(self.tick.read_text())
        self.assertEqual(value, {"nonce": self.valid["nonce"], "at": value["at"]})
        self.assertTrue(start <= value["at"] <= time.time())
        self.assertEqual(stat.S_IMODE(self.tick.stat().st_mode), 0o600)
        for _ in range(2):
            self.invoke(SOURCE / "manage.py", "uninstall")
        self.assertFalse(self.job.exists())
        self.assertFalse(self.installed.exists())
        self.assertTrue(self.request.exists())

    def test_conflicts_are_preserved(self):
        self.invoke(SOURCE / "manage.py", "install")
        for contents in ("unrecognized", self.job.read_text().replace("no-agent", "agent")):
            self.job.write_text(contents)
            for action in ("install", "uninstall"):
                self.invoke(SOURCE / "manage.py", action, ok=False)
                self.assertEqual(self.job.read_text(), contents)
                self.assertTrue(self.installed.exists())

    def test_request_validation(self):
        self.prepare()
        self.request.write_text(json.dumps(dict(self.valid, expires=int(time.time()) + 172800)))
        self.invoke(SOURCE / "hejo-recall.py")
        self.assertFalse(self.tick.exists())
        for change in ({"expires": 0}, {"expires": True}, {"nonce": "A" * 32},
                       {"nonce": "a" * 31}, {"extra": 1}):
            self.request.write_text(json.dumps(dict(self.valid, **change)))
            self.invoke(SOURCE / "hejo-recall.py", ok=change == {"expires": 0})
            self.assertFalse(self.tick.exists())

    def test_permissions_and_links(self):
        self.prepare()
        for path in (self.root, self.request):
            mode = path.stat().st_mode
            path.chmod(mode | 0o004)
            self.invoke(SOURCE / "hejo-recall.py", ok=False)
            self.assertFalse(self.tick.exists())
            path.chmod(mode)
        for path in (self.request, self.root, self.root.parent):
            other = path.with_suffix(".saved")
            path.rename(other)
            path.symlink_to(other)
            self.invoke(SOURCE / "hejo-recall.py", ok=False)
            self.assertFalse(self.tick.exists())
            path.unlink()
            other.rename(path)
        self.tick.symlink_to(self.request)
        self.invoke(SOURCE / "hejo-recall.py", ok=False)
        self.assertTrue(self.tick.is_symlink())
        self.assertEqual(json.loads(self.request.read_text()), self.valid)


if __name__ == "__main__":
    unittest.main()
