"""Kill only an isolated worker. Reopen temporary device state after each crash."""
import hashlib
import json
import multiprocessing
import os
import signal
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parent))
from restore_fixture import cleanup, local_binding, restore
from test_copy import AUTH_FAILED, EMPLOYEE, encrypt_fixture, preview
from hejo_app.vault_devices import VaultDevices

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin/tests"))
from test_vault_devices import _key


def worker(root, key, stop, pipe):
    def checkpoint(stage):
        if stage == stop:
            pipe.send(stage)
            pipe.recv()

    # Startup cleanup must not depend on a usable archive or recovery key.
    cleanup(root)
    if stop == "cleanup":
        return
    archive = (root / "fixture" / "backup").read_bytes()
    restore(root, archive, key, EMPLOYEE, ["alpha", "beta"], checkpoint, source="local")


def fingerprint(path):
    info = path.stat()
    return (hashlib.sha256(path.read_bytes()).digest(), info.st_ino, info.st_mtime_ns, info.st_mode)


class RestoreRestartTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="hejo-restore-")))
        original = self.root / "fixture"
        original.mkdir(mode=0o700)
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), HERMES_HOME=str(original)))
        self.profile = self.root / "profile"
        self.directory = original / "hejo_app"
        devices = VaultDevices(self.directory)
        _, public, self.retired = _key()
        devices.register(public, self.retired)
        source = original / "source"
        source.write_bytes(json.dumps(["alpha", "beta"]).encode())
        self.key = AESGCM.generate_key(bit_length=256)
        backup = original / "backup"
        backup.write_bytes(encrypt_fixture(self.key, local_binding(EMPLOYEE), source.read_bytes()))
        self.assertEqual(preview(backup.read_bytes(), self.key, local_binding(EMPLOYEE)), 2)
        # The source and registry have both advanced since the backup.
        source.write_bytes(b'["newer"]')
        _, public, self.active = _key()
        devices.replace(self.retired, public, self.active)
        self.before = {p: fingerprint(p) for p in
                       (source, backup, self.directory / "vault-devices.json")}

    def assert_preserved(self):
        for path, before in self.before.items():
            self.assertTrue(fingerprint(path) == before, path.name)
        devices = VaultDevices(self.directory)
        self.assertEqual(devices.status(self.retired), "revoked")
        self.assertEqual(devices.status(self.active), "active")

    def launch(self, stop=None):
        ctx = multiprocessing.get_context("spawn")
        parent, child = ctx.Pipe()
        key = None if stop == "cleanup" else self.key
        proc = ctx.Process(target=worker, args=(self.root, key, stop, child))
        proc.start()
        child.close()
        try:
            interrupt = stop not in (None, "cleanup", "wrong-key")
            if interrupt:
                self.assertTrue(parent.poll(10))
                self.assertEqual(parent.recv(), stop)
                with self.assertRaises(BlockingIOError):
                    cleanup(self.root)
                proc.kill()
            proc.join(timeout=10)
            expected = AUTH_FAILED if stop == "wrong-key" else 0
            self.assertEqual(proc.exitcode, -signal.SIGKILL if interrupt else expected)
        finally:
            parent.close()
            if proc.is_alive():
                proc.kill()
                proc.join(timeout=5)
            proc.close()
        self.assert_preserved()

    def test_crash_cleanup_and_explicit_retry(self):
        for stage, names in (("empty", set()), ("partial", {"items.pending"}),
                             ("synced", {"items.pending"}), ("linked", {"items.pending", "items.json"}),
                             ("written", {"items.json"}), ("verified", {"items.json"})):
            with self.subTest(stage=stage):
                self.launch(stage)
                self.assertEqual({p.name for p in self.profile.iterdir()}, names)
                self.launch("cleanup")
                self.assertFalse(self.profile.exists())
                self.launch()
                self.assertEqual(set(self.root.iterdir()), {self.root / "fixture"})

    def test_restart_replaces_abandoned_partial_profile_with_empty_one(self):
        self.launch("partial")
        self.launch("empty")
        self.assertEqual(list(self.profile.iterdir()), [])
        self.launch("cleanup")
        self.assertFalse(self.profile.exists())

    def test_restart_cleans_before_rejecting_wrong_key(self):
        self.launch("written")
        self.assertTrue((self.profile / "items.json").is_file())
        self.key = AESGCM.generate_key(bit_length=256)
        self.launch("wrong-key")
        self.assertFalse(self.profile.exists())
