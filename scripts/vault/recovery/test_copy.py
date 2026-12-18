"""임시 키와 고정 가상 자료만 쓰는 복원 시험. Hermes 금고 형식과 무관하다."""
import os
from pathlib import Path
import tempfile
import unittest

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


class SyntheticRecoveryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.original = root / "source"
        self.backup = root / "backup"
        self.copy = root / "restored"
        self.content = b"synthetic vault fixture"
        self.original.write_bytes(self.content)
        self.key = AESGCM.generate_key(bit_length=256)
        nonce = os.urandom(12)
        encrypted = AESGCM(self.key).encrypt(nonce, self.original.read_bytes(), None)
        self.backup.write_bytes(nonce + encrypted)
        self.assertNotIn(self.content, self.backup.read_bytes())

    def restore_copy(self, key):
        archive = self.backup.read_bytes()
        data = AESGCM(key).decrypt(archive[:12], archive[12:], None)
        with self.copy.open("xb") as output:
            output.write(data)

    def tearDown(self):
        self.assertEqual(self.original.read_bytes(), self.content)

    def test_restore_to_distinct_copy_only(self):
        self.restore_copy(self.key)
        self.assertFalse(self.copy.samefile(self.original))
        self.assertEqual(self.copy.read_bytes(), self.content)
        with self.assertRaises(FileExistsError):
            self.restore_copy(self.key)

    def test_reject_wrong_key_before_creating_copy(self):
        with self.assertRaises(InvalidTag):
            self.restore_copy(AESGCM.generate_key(bit_length=256))
        self.assertFalse(self.copy.exists())

    def test_reject_damaged_archive_before_creating_copy(self):
        damaged = bytearray(self.backup.read_bytes())
        damaged[12] ^= 1
        self.backup.write_bytes(damaged)
        with self.assertRaises(InvalidTag):
            self.restore_copy(self.key)
        self.assertFalse(self.copy.exists())


if __name__ == "__main__":
    unittest.main()
