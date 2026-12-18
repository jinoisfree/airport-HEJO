"""Offline checks for the HEJO no-agent job and installer."""

import json
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import time
import unittest

SOURCE = Path(__file__).resolve().parent / "recall-cron"
VOLUME_UUID = "12345678-1234-5678-9012-123456789abc"
FAKE_DISK = """
import json, os, plistlib, runpy, subprocess, sys
mount = os.environ["HEJO_RECALL_MOUNT"]
responses = iter(json.loads(sys.argv[2]))
def diskutil(args, **kwargs):
    assert args == ["/usr/sbin/diskutil", "info", "-plist", mount]
    data = next(responses)
    if data == "timeout":
        raise subprocess.TimeoutExpired(args, 5)
    return subprocess.CompletedProcess(args, 0, b"bad" if data == "bad" else plistlib.dumps(data))
subprocess.run = diskutil
runpy.run_path(sys.argv[1], run_name="__main__")
"""
FAKE = """
import os, pathlib, sys
args = sys.argv[1:]
job = pathlib.Path("fake-job")
failure = os.environ.get("FAIL")
if args == ["cron", "list", "--all"]:
    print(job.read_text() if job.exists() else "No scheduled jobs in profile 'default'.")
elif args == ["cron", "create", "every 10m", "--no-agent", "--script",
              "hejo-recall.py", "--deliver", "local", "--name", "hejo-recall"]:
    assert not job.exists()
    if failure == "before-create":
        sys.exit(1)
    job.write_text('''  aabbcc112233 [active]
    Name:      hejo-recall
    Schedule:  every 10m
    Deliver:   local
    Script:    hejo-recall.py
    Mode:      no-agent (script stdout delivered directly)''')
    if failure == "after-create":
        sys.exit(1)
elif args == ["cron", "remove", "aabbcc112233"]:
    if failure == "before-remove":
        sys.exit(1)
    job.unlink()
    if failure == "after-remove":
        sys.exit(1)
    if failure == "replace-script":
        pathlib.Path("scripts/hejo-recall.py").write_text("different")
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
        if FAKE_DISK in args:
            self.assertEqual(result.stderr, b"")

    def prepare(self):
        self.root.mkdir(parents=True, mode=0o700)
        self.request.write_text(json.dumps(self.valid))
        self.request.chmod(0o600)

    def prepare_volume(self):
        self.prepare()
        self.mount = self.home.resolve() / "volume"
        self.mount.mkdir()
        self.mount.chmod(0o775)
        self.external = self.mount / "hejo_app" / "recall"
        self.external.parent.mkdir(mode=0o700)
        self.external.mkdir(mode=0o700)
        request = self.external / self.request.name
        request.write_bytes(self.request.read_bytes())
        request.chmod(0o600)
        self.env.update(HEJO_RECALL_MOUNT=str(self.mount), HEJO_RECALL_VOLUME_UUID=VOLUME_UUID)
        self.volume = dict(MountPoint=str(self.mount), VolumeUUID=VOLUME_UUID.upper(),
                           FileVault=True, SolidState=True, Internal=False,
                           GlobalPermissionsEnabled=True)

    def run_volume(self, *responses, ok=False):
        self.invoke("-c", FAKE_DISK, SOURCE / "hejo-recall.py", json.dumps(responses), ok=ok)
        self.assertFalse(self.tick.exists())
        self.assertFalse(list(self.external.glob(".tick-*")))
        signal = self.external / self.tick.name
        if ok:
            self.assertEqual(json.loads(signal.read_text())["nonce"], self.valid["nonce"])
        else:
            self.assertFalse(signal.exists())

    def test_dedicated_volume_without_hermes_home(self):
        self.prepare_volume()
        del self.env["HERMES_HOME"]
        self.run_volume(self.volume, self.volume, ok=True)

    def test_dedicated_volume_failure_never_uses_home(self):
        self.prepare_volume()
        replaced = dict(self.volume, VolumeUUID="0" * 32)
        for response in ("timeout", "bad", replaced, dict(self.volume, MountPoint="/"),
                         dict(self.volume, FileVault=False), dict(self.volume, SolidState=False),
                         dict(self.volume, Internal=True), dict(self.volume, GlobalPermissionsEnabled=1),
                         dict(self.volume, Locked=True), dict(self.volume, Writable=False),
                         dict(self.volume, Encryption=False),
                         {k: v for k, v in self.volume.items() if k != "Internal"}):
            with self.subTest(response=response):
                self.run_volume(response, response)
        self.run_volume(self.volume, replaced)
        del self.env["HEJO_RECALL_VOLUME_UUID"]
        self.run_volume(self.volume, self.volume)

    def test_dedicated_volume_requires_canonical_private_directories(self):
        self.prepare_volume()
        for path in (self.external, self.external.parent):
            path.chmod(0o750)
            self.run_volume(self.volume, self.volume)
            path.chmod(0o700)
        alias = self.mount.with_name("alias")
        alias.symlink_to(self.mount)
        for mount in ("", "volume", str(alias), f"{self.mount}/../volume", f"{self.mount}/"):
            self.env["HEJO_RECALL_MOUNT"] = mount
            response = dict(self.volume, MountPoint=mount)
            self.run_volume(response, response)
        self.mount.rename(self.mount.with_name("detached"))
        self.env["HEJO_RECALL_MOUNT"] = str(self.mount)
        self.invoke("-c", FAKE_DISK, SOURCE / "hejo-recall.py", "[]")
        self.assertFalse(self.mount.exists())
        self.assertFalse(self.tick.exists())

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
        original = self.job.read_text()
        for contents in ("unrecognized", original.replace("no-agent", "agent"),
                         original.replace("no-agent", "no-agent-fallback"),
                         original + "\n    Mode: no-agent",
                         original + "\n" + original,
                         "No scheduled jobs.\n" + original):
            self.job.write_text(contents)
            for action in ("install", "uninstall"):
                self.invoke(SOURCE / "manage.py", action, ok=False)
                self.assertEqual(self.job.read_text(), contents)
                self.assertTrue(self.installed.exists())

    def test_missing_scripts_directory(self):
        self.invoke(SOURCE / "manage.py", "uninstall")
        self.assertFalse(self.installed.parent.exists())
        self.invoke(SOURCE / "manage.py", "install")
        self.installed.unlink()
        self.installed.parent.rmdir()
        self.invoke(SOURCE / "manage.py", "uninstall")
        self.assertFalse(self.job.exists())

    def test_retry_partial_install_and_uninstall(self):
        for action, failure, script_exists, job_exists in (
            ("install", "before-create", False, False),
            ("install", "after-create", True, True),
            ("uninstall", "before-remove", True, True),
            ("uninstall", "after-remove", True, False),
        ):
            with self.subTest(failure=failure):
                self.invoke(SOURCE / "manage.py", "uninstall" if action == "install" else "install")
                self.env["FAIL"] = failure
                self.invoke(SOURCE / "manage.py", action, ok=False)
                self.assertEqual(self.installed.exists(), script_exists)
                self.assertEqual(self.job.exists(), job_exists)
                del self.env["FAIL"]
                self.invoke(SOURCE / "manage.py", action)
                self.assertEqual(self.installed.exists(), action == "install")
                self.assertEqual(self.job.exists(), action == "install")

    def test_replaced_script_survives_remove(self):
        self.invoke(SOURCE / "manage.py", "install")
        self.env["FAIL"] = "replace-script"
        self.invoke(SOURCE / "manage.py", "uninstall", ok=False)
        self.assertEqual(self.installed.read_text(), "different")

    def test_existing_file_survives_create_failure(self):
        self.invoke(SOURCE / "manage.py", "install")
        self.job.unlink()
        self.env["FAIL"] = "before-create"
        self.invoke(SOURCE / "manage.py", "install", ok=False)
        self.assertEqual(self.installed.read_bytes(), (SOURCE / self.installed.name).read_bytes())

    def test_no_agent_job_uses_no_network_or_child_process(self):
        self.invoke(SOURCE / "manage.py", "install")
        self.prepare()
        self.invoke("-c", """
import runpy, sys
def audit(event, args):
    if event.startswith(("socket.", "subprocess.", "os.exec", "os.spawn", "os.system")):
        raise AssertionError(event)
sys.addaudithook(audit)
runpy.run_path(sys.argv[1], run_name="__main__")
""", self.installed)
        self.assertEqual(json.loads(self.tick.read_text())["nonce"], self.valid["nonce"])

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
