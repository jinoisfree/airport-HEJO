"""06C synthetic local recovery cannot take over an external manager's recovery."""
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parent))
from restore_fixture import local_binding, restore
from test_copy import AUTH_FAILED, EMPLOYEE, encrypt_fixture


class ExternalRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="hejo-restore-")))
        original = self.root / "fixture"
        original.mkdir(mode=0o700)
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), HERMES_HOME=str(original)))
        self.markers = {}
        for manager in ("onepassword", "bitwarden"):
            marker = self.root / manager
            marker.write_bytes(manager.encode())
            self.markers[marker] = (marker.read_bytes(), marker.stat().st_ino, marker.stat().st_mtime_ns)
        self.key = AESGCM.generate_key(bit_length=256)
        self.archive = encrypt_fixture(self.key, local_binding(EMPLOYEE), b'["local-item"]')
        self.blocked = [
            self.enterContext(patch(name, side_effect=AssertionError("external call during restore")))
            for name in ("subprocess.Popen", "os.system", "os.posix_spawn", "os.posix_spawnp",
                         "socket.getaddrinfo", "socket.socket", "socket.create_connection")
        ]

    def tearDown(self):
        for call in self.blocked:
            call.assert_not_called()
        for marker, before in self.markers.items():
            self.assertEqual((marker.read_bytes(), marker.stat().st_ino, marker.stat().st_mtime_ns), before)
        self.assertFalse((self.root / "profile").exists())

    def test_nonlocal_source_rejected_before_opening_valid_local_archive(self):
        with patch("restore_fixture.read_items") as read, patch("restore_fixture.workspace") as workspace:
            with self.assertRaises(PermissionError):
                restore(self.root, self.archive, self.key, EMPLOYEE, ["local-item"])
            for source in ("onepassword", "bitwarden", "unknown", "", None):
                with self.subTest(source=source), self.assertRaises(PermissionError):
                    restore(self.root, self.archive, self.key, EMPLOYEE, ["local-item"], source=source)
            read.assert_not_called()
            workspace.assert_not_called()

    def test_relabelled_external_copy_fails_even_with_same_employee_and_key(self):
        with patch("restore_fixture.workspace") as workspace:
            for origin in (b"onepassword", b"bitwarden"):
                archive = encrypt_fixture(self.key, origin + b"\0" + EMPLOYEE, b'["local-item"]')
                with self.assertRaises(SystemExit) as error:
                    restore(self.root, archive, self.key, EMPLOYEE, ["local-item"], source="local")
                self.assertEqual(error.exception.code, AUTH_FAILED)
            workspace.assert_not_called()

    def test_local_success_never_invokes_external_recovery(self):
        stages = []
        restore(self.root, self.archive, self.key, EMPLOYEE, ["local-item"], stages.append, source="local")
        self.assertEqual(stages[-1], "verified")

    def test_local_failure_never_falls_back_to_external_recovery(self):
        with self.assertRaises(SystemExit) as error:
            restore(self.root, self.archive[:-1], self.key, EMPLOYEE, ["local-item"], source="local")
        self.assertEqual(error.exception.code, AUTH_FAILED)
        with self.assertRaisesRegex(ValueError, "item mismatch"):
            restore(self.root, self.archive, self.key, EMPLOYEE, ["different"], source="local")


if __name__ == "__main__":
    unittest.main()
