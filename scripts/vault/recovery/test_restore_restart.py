"""Kill only an isolated worker. Reopen temporary device state after each crash.

Every pause and every SIGKILL is followed by a scan of the whole temporary root:
no file may hold the synthetic plaintext markers, alive or dead.
"""
import hashlib
import json
import multiprocessing
import os
import signal
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parent))
from restore_fixture import cleanup, local_binding, restore
from test_copy import AUTH_FAILED, EMPLOYEE, STAGING_NAME, encrypt_fixture, preview
from hejo_app.vault_devices import VaultDevices

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin/tests"))
from test_vault_devices import _key

# Synthetic plaintext only. Long enough that ciphertext or key material cannot match by chance.
MARKERS = ["hejo-06b-plain-marker-alpha-5d1c9e", "hejo-06b-plain-marker-beta-5d1c9e"]
STAGES = ("empty", "created", "unlinked", "partial", "written", "verified")
# A worker that is not paused at a checkpoint runs to its normal exit code.
UNPAUSED = {None: 0, "cleanup": 0, "wrong-key": AUTH_FAILED, "damaged": AUTH_FAILED}


def worker(root, key, stop, pipe):
    def checkpoint(stage):
        if stage == stop:
            pipe.send(stage)
            pipe.recv()

    # Startup cleanup must not depend on a usable archive or recovery key.
    cleanup(root)
    if stop == "cleanup":
        return
    archive = bytearray((root / "fixture" / "backup").read_bytes())
    if stop == "damaged":
        archive[len(archive) // 2] ^= 1
    restore(root, bytes(archive), key, EMPLOYEE, MARKERS, checkpoint, source="local")


def fingerprint(path):
    info = path.stat()
    return (hashlib.sha256(path.read_bytes()).digest(), info.st_ino, info.st_mtime_ns, info.st_mode)


def plaintext_files(root):
    """Every path under root whose name or bytes carry a marker. Never follows links."""
    found = []
    needles = [marker.encode() for marker in MARKERS]
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory, name)
            if any(marker in name for marker in MARKERS):
                found.append(path)
                continue
            info = path.lstat()
            if stat.S_ISREG(info.st_mode) and any(n in path.read_bytes() for n in needles):
                found.append(path)
    return found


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
        source.write_bytes(json.dumps(MARKERS).encode())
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
        self.assertEqual(plaintext_files(self.root), [])

    def assert_preserved(self):
        for path, before in self.before.items():
            self.assertTrue(fingerprint(path) == before, path.name)
        devices = VaultDevices(self.directory)
        self.assertEqual(devices.status(self.retired), "revoked")
        self.assertEqual(devices.status(self.active), "active")

    def assert_no_plaintext(self):
        self.assertEqual(plaintext_files(self.root), [])

    def launch(self, stop=None):
        ctx = multiprocessing.get_context("spawn")
        parent, child = ctx.Pipe()
        key = None if stop == "cleanup" else self.key
        proc = ctx.Process(target=worker, args=(self.root, key, stop, child))
        proc.start()
        child.close()
        try:
            interrupt = stop not in UNPAUSED
            if interrupt:
                self.assertTrue(parent.poll(10))
                self.assertEqual(parent.recv(), stop)
                # The paused worker holds decrypted items in memory only.
                self.assert_no_plaintext()
                with self.assertRaises(BlockingIOError):
                    cleanup(self.root)
                proc.kill()
            proc.join(timeout=10)
            self.assertEqual(proc.exitcode, -signal.SIGKILL if interrupt else UNPAUSED[stop])
        finally:
            parent.close()
            if proc.is_alive():
                proc.kill()
                proc.join(timeout=5)
            proc.close()
        self.assert_no_plaintext()
        self.assert_preserved()

    def test_scan_detects_planted_marker(self):
        # Guard against a vacuous scanner.
        planted = self.root / "planted"
        planted.write_bytes(b"x" + MARKERS[1].encode())
        self.assertEqual(plaintext_files(self.root), [planted])
        planted.unlink()

    def test_crash_cleanup_and_explicit_retry(self):
        for stage in STAGES:
            with self.subTest(stage=stage):
                self.launch(stage)
                # Only the pre-write window can leave a name, and it is always empty.
                names = {STAGING_NAME} if stage == "created" else set()
                self.assertEqual({p.name for p in self.profile.iterdir()}, names)
                for leftover in self.profile.iterdir():
                    info = leftover.lstat()
                    self.assertTrue(stat.S_ISREG(info.st_mode))
                    self.assertEqual((info.st_size, info.st_mode & 0o777, info.st_nlink), (0, 0o600, 1))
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
        self.assertEqual(list(self.profile.iterdir()), [])
        self.key = AESGCM.generate_key(bit_length=256)
        self.launch("wrong-key")
        self.assertFalse(self.profile.exists())

    def test_restart_cleans_before_rejecting_damaged_archive(self):
        self.launch("created")
        self.assertEqual({p.name for p in self.profile.iterdir()}, {STAGING_NAME})
        self.launch("damaged")
        self.assertFalse(self.profile.exists())

    def test_rejected_restores_never_create_profile(self):
        for stop in ("wrong-key", "damaged"):
            with self.subTest(stop=stop):
                if stop == "wrong-key":
                    self.key = AESGCM.generate_key(bit_length=256)
                self.launch(stop)
                self.assertFalse(self.profile.exists())


if __name__ == "__main__":
    unittest.main()
