"""임시 키와 고정 가상 자료만 쓰는 복원 시험. Hermes 금고 형식과 무관하다."""
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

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
        self.employee = b"employee-a"
        self.archive = self.encrypt_copy(self.employee, self.original.read_bytes())
        self.backup.write_bytes(self.archive)
        self.assertNotIn(self.content, self.backup.read_bytes())

    def encrypt_copy(self, employee, content):
        nonce = os.urandom(12)
        return nonce + AESGCM(self.key).encrypt(nonce, content, employee)

    def restore_copy(self, key):
        archive = self.backup.read_bytes()
        # 복원 대상 직원은 사본이 제공한 값과 무관하게 결정한다.
        data = AESGCM(key).decrypt(archive[:12], archive[12:], self.employee)
        # 쓰기가 끝난 뒤에만 공개하고 경합 중 생긴 대상도 덮어쓰지 않는다.
        with tempfile.NamedTemporaryFile(dir=self.copy.parent) as output:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
            os.link(output.name, self.copy)

    def tearDown(self):
        self.assertEqual(self.original.read_bytes(), self.content)
        self.assertEqual(self.backup.read_bytes(), self.archive)
        self.assertFalse(set(self.original.parent.iterdir()) - {self.original, self.backup, self.copy})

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

    def test_reject_swapped_employee_archive_even_with_matching_key(self):
        # 동일한 임시 키를 사용해 직원 결속만 독립적으로 검증한다.
        self.archive = self.encrypt_copy(b"employee-b", b"other synthetic fixture")
        self.backup.write_bytes(self.archive)
        with self.assertRaises(InvalidTag):
            self.restore_copy(self.key)
        self.assertFalse(self.copy.exists())

    def test_existing_destination_is_never_replaced(self):
        self.copy.write_bytes(b"existing synthetic copy")
        with self.assertRaises(FileExistsError):
            self.restore_copy(self.key)
        self.assertEqual(self.copy.read_bytes(), b"existing synthetic copy")

    def test_failed_sync_leaves_no_partial_copy(self):
        with patch.object(os, "fsync", side_effect=OSError("sync failed")):
            with self.assertRaises(OSError):
                self.restore_copy(self.key)
        self.assertFalse(self.copy.exists())

    def test_competing_restores_publish_once(self):
        def attempt():
            try:
                self.restore_copy(self.key)
            except FileExistsError:
                return False
            return True

        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = [pool.submit(attempt) for _ in range(2)]
            self.assertEqual(sum(job.result() for job in jobs), 1)
        self.assertEqual(self.copy.read_bytes(), self.content)
        self.assertFalse(self.copy.samefile(self.original))

    def test_destination_link_to_changed_original_is_rejected(self):
        self.content = b"newer synthetic fixture"
        self.original.write_bytes(self.content)
        self.copy.symlink_to(self.original)
        with self.assertRaises(FileExistsError):
            self.restore_copy(self.key)
        self.assertTrue(self.copy.is_symlink())

    def test_reject_damaged_archive_before_creating_copy(self):
        damaged = bytearray(self.backup.read_bytes())
        damaged[12] ^= 1
        self.archive = bytes(damaged)
        self.backup.write_bytes(self.archive)
        with self.assertRaises(InvalidTag):
            self.restore_copy(self.key)
        self.assertFalse(self.copy.exists())


if __name__ == "__main__":
    unittest.main()
