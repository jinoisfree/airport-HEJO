"""06B cleanup must leave active profiles and unrelated files untouched."""
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from restore_fixture import cleanup, workspace


class RestoreCleanupTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="hejo-restore-")))
        self.original = self.root / "fixture"
        self.original.mkdir(mode=0o700)
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), HERMES_HOME=str(self.original)))
        self.profile = self.root / "profile"
        self.items = self.profile / "items.json"
        self.source = self.original / "items.json"
        self.source.touch(mode=0o600)
        self.source.write_bytes(b'["original"]')
        self.before = self.source.stat()

    def tearDown(self):
        self.assertEqual(self.source.read_bytes(), b'["original"]')
        self.assertEqual(self.source.stat().st_ino, self.before.st_ino)
        self.assertEqual(self.source.stat().st_mtime_ns, self.before.st_mtime_ns)

    def test_cleanup_of_interrupted_profile_is_idempotent(self):
        self.profile.mkdir(mode=0o700)
        self.items.touch(mode=0o600)
        self.items.write_bytes(b'["partial')
        for _ in range(2):
            self.assertIsNone(cleanup(self.root))
            self.assertFalse(self.profile.exists())

    def test_active_workspace_excludes_cleanup_and_another_restore(self):
        with workspace(self.root) as profile:
            self.assertEqual(profile, self.profile)
            self.assertEqual(profile.stat().st_mode & 0o777, 0o700)
            self.assertEqual(list(profile.iterdir()), [])
            self.items.touch(mode=0o600)
            self.items.write_bytes(b'["active"]')
            with self.assertRaises(BlockingIOError):
                cleanup(self.root)
            with self.assertRaises(BlockingIOError):
                with workspace(self.root):
                    self.fail("second restore acquired an active workspace")
            self.assertEqual(self.items.read_bytes(), b'["active"]')
        self.assertFalse(self.profile.exists())

    def test_profile_symlink_preserved(self):
        self.profile.symlink_to(self.original, target_is_directory=True)
        with self.assertRaises(PermissionError):
            cleanup(self.root)
        self.assertTrue(self.profile.is_symlink())

    def test_item_symlink_preserved(self):
        self.profile.mkdir(mode=0o700)
        self.items.symlink_to(self.source)
        with self.assertRaises(PermissionError):
            cleanup(self.root)
        self.assertTrue(self.items.is_symlink())

    def test_item_hard_link_to_original_preserved(self):
        self.profile.mkdir(mode=0o700)
        self.items.hardlink_to(self.source)
        with self.assertRaises(PermissionError):
            cleanup(self.root)
        self.assertTrue(self.items.samefile(self.source))

    def test_unexpected_file_blocks_even_partial_cleanup(self):
        self.profile.mkdir(mode=0o700)
        self.items.touch(mode=0o600)
        self.items.write_bytes(b'["restored"]')
        unexpected = self.profile / "other"
        unexpected.write_bytes(b"unrelated")
        with self.assertRaises(PermissionError):
            cleanup(self.root)
        self.assertEqual(self.items.read_bytes(), b'["restored"]')
        self.assertEqual(unexpected.read_bytes(), b"unrelated")


if __name__ == "__main__":
    unittest.main()
