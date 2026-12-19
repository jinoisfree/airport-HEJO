"""임시 키와 고정 가상 자료만 쓰는 복원 시험. Hermes 금고 형식과 무관하다."""
import json
import multiprocessing
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


EMPLOYEE = b"employee-a"
AUTH_FAILED = 20
NONCE_SIZE = 12
TAG_SIZE = 16


def encrypt_fixture(key, employee, data):
    nonce = os.urandom(NONCE_SIZE)
    return nonce + AESGCM(key).encrypt(nonce, data, employee)


def backup_fixture(key, employee):
    root = Path(os.environ["HERMES_HOME"])
    archive = encrypt_fixture(key, employee, (root / "source").read_bytes())
    publish_copy(root / "backup", archive)


def authenticate(archive, key, employee):
    if len(archive) < NONCE_SIZE + TAG_SIZE:
        raise SystemExit(AUTH_FAILED)
    # 복원 대상 직원은 사본이 제공한 값과 무관하게 결정한다.
    try:
        return AESGCM(key).decrypt(archive[:NONCE_SIZE], archive[NONCE_SIZE:], employee)
    except InvalidTag:
        raise SystemExit(AUTH_FAILED) from None


def restore_copy(key):
    root = Path(os.environ["HERMES_HOME"])
    publish_copy(root / "restored", authenticate((root / "backup").read_bytes(), key, EMPLOYEE))


def read_items(archive, key, employee):
    items = json.loads(authenticate(archive, key, employee))
    if type(items) is not list or not all(type(item) is str and item for item in items):
        raise ValueError("invalid fixture")
    return items


def preview(archive, key, employee):
    # 시험 형식만 읽는다. 미리보기에는 항목 내용과 키를 반환하지 않는다.
    return len(read_items(archive, key, employee))


def verify_profile(archive, key, employee, expected):
    # 미리보기 이후 사본이 바뀔 수 있으므로 복원할 바이트 자체를 재검증한다.
    items = read_items(archive, key, employee)
    with tempfile.TemporaryDirectory(dir=os.environ["HOME"]) as directory:
        verify_items(Path(directory), items, expected, publish_copy)


def verify_items(profile, items, expected, publish):
    if any(profile.iterdir()) or profile.stat().st_mode & 0o077:
        raise PermissionError("unsafe profile")
    with patch.dict(os.environ, HERMES_HOME=str(profile)):
        target = Path(os.environ["HERMES_HOME"]) / "items.json"
        publish(target, json.dumps(items).encode())
        if json.loads(target.read_bytes()) != expected:
            raise ValueError("item mismatch")


def publish_copy(target, data):
    # 쓰기가 끝난 뒤에만 공개하고 경합 중 생긴 대상도 덮어쓰지 않는다.
    with tempfile.NamedTemporaryFile(dir=target.parent) as output:
        output.write(data)
        output.flush()
        os.fsync(output.fileno())
        os.link(output.name, target)


class SyntheticRecoveryTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name) / "fixture"
        root.mkdir()
        environment = patch.dict(os.environ, HOME=temporary.name, HERMES_HOME=str(root))
        environment.start()
        self.addCleanup(environment.stop)
        self.original = root / "source"
        self.registry = root / "revoked-devices"
        self.registry.write_bytes(b"")
        self.backup = root / "backup"
        self.copy = root / "restored"
        self.content = b"synthetic vault fixture"
        self.original.write_bytes(self.content)
        self.key = AESGCM.generate_key(bit_length=256)
        self.source_stat = self.original.stat()
        self.run_worker(backup_fixture, self.key, EMPLOYEE)
        # 백업 이후 폐기한 기기의 이력도 복원 전 상태로 남아야 한다.
        self.registry.write_bytes(b"synthetic revoked device")
        self.registry_stat = self.registry.stat()
        self.archive = self.backup.read_bytes()
        self.assertEqual(self.backup.stat().st_mode & 0o777, 0o600)
        self.assertNotIn(self.content, self.archive)
        self.assertNotIn(self.key, self.archive)

    def run_worker(self, operation, *args, expected=0):
        # spawn은 이전 프로세스의 메모리를 상속하지 않고 임시 키를 파이프로 받는다.
        process = multiprocessing.get_context("spawn").Process(target=operation, args=args)
        process.start()
        try:
            process.join(timeout=10)
            self.assertEqual(process.exitcode, expected)
        finally:
            if process.is_alive():
                process.kill()
                process.join()
            process.close()

    def tearDown(self):
        for path, data, before in ((self.original, self.content, self.source_stat),
                                   (self.registry, b"synthetic revoked device", self.registry_stat)):
            self.assertEqual(path.read_bytes(), data)
            current = path.lstat()
            self.assertEqual(current.st_ino, before.st_ino)
            self.assertEqual(current.st_mtime_ns, before.st_mtime_ns)
            self.assertEqual(current.st_mode, before.st_mode)
        self.assertEqual(self.backup.read_bytes(), self.archive)
        self.assertFalse(set(self.original.parent.iterdir()) -
                         {self.original, self.backup, self.copy, self.registry})

    def test_preview_and_verify_isolated_profiles(self):
        home = Path(os.environ["HOME"])
        root = os.environ["HERMES_HOME"]
        before = set(home.iterdir())
        for employee, items in ((EMPLOYEE, ["alpha"]), (b"employee-b", ["beta", "gamma"])):
            with self.subTest(employee=employee):
                archive = encrypt_fixture(self.key, employee, json.dumps(items).encode())
                self.assertEqual(preview(archive, self.key, employee), len(items))
                self.assertEqual(set(home.iterdir()), before)
                self.run_worker(verify_profile, archive, self.key, employee, items)
                with self.assertRaisesRegex(ValueError, "item mismatch"):
                    verify_profile(archive, self.key, employee, [])
                with patch.object(Path, "read_bytes", side_effect=InterruptedError):
                    with self.assertRaises(InterruptedError):
                        verify_profile(archive, self.key, employee, items)
                self.assertEqual(os.environ["HERMES_HOME"], root)
                self.assertEqual(set(home.iterdir()), before)
                for blob, key, owner in ((archive[:-1], self.key, employee),
                                         (archive, AESGCM.generate_key(bit_length=256), employee),
                                         (archive, self.key, b"other")):
                    with patch.object(tempfile, "TemporaryDirectory") as create:
                        for action, args in ((preview, ()), (verify_profile, (items,))):
                            with self.assertRaises(SystemExit) as error:
                                action(blob, key, owner, *args)
                            self.assertEqual(error.exception.code, AUTH_FAILED)
                        create.assert_not_called()

    def test_authenticated_but_invalid_items_never_reach_profile(self):
        for data in (b"{}", b"[null]", b'[""]', b"invalid"):
            archive = encrypt_fixture(self.key, EMPLOYEE, data)
            with patch.object(tempfile, "TemporaryDirectory") as create:
                with self.assertRaises(ValueError):
                    preview(archive, self.key, EMPLOYEE)
                with self.assertRaises(ValueError):
                    verify_profile(archive, self.key, EMPLOYEE, [])
                create.assert_not_called()

    def test_restore_to_distinct_copy_only(self):
        archived_content = self.content
        self.content = b"newer synthetic fixture"
        self.original.write_bytes(self.content)
        self.source_stat = self.original.stat()
        self.run_worker(restore_copy, self.key)
        self.assertFalse(self.copy.samefile(self.original))
        self.assertEqual(self.copy.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.copy.read_bytes(), archived_content)
        with self.assertRaises(FileExistsError):
            restore_copy(self.key)

    def test_reject_wrong_key_before_creating_copy(self):
        self.run_worker(restore_copy, AESGCM.generate_key(bit_length=256), expected=AUTH_FAILED)
        self.assertFalse(self.copy.exists())

    def test_reject_swapped_employee_archive_even_with_matching_key(self):
        # 동일한 임시 키를 사용해 직원 결속만 독립적으로 검증한다.
        self.backup.unlink()
        self.run_worker(backup_fixture, self.key, b"employee-b")
        self.archive = self.backup.read_bytes()
        self.run_worker(restore_copy, self.key, expected=AUTH_FAILED)
        self.assertFalse(self.copy.exists())

    def test_existing_destination_is_never_replaced(self):
        self.copy.write_bytes(b"existing synthetic copy")
        with self.assertRaises(FileExistsError):
            restore_copy(self.key)
        self.assertEqual(self.copy.read_bytes(), b"existing synthetic copy")

    def test_failed_sync_leaves_no_partial_copy(self):
        with patch.object(os, "fsync", side_effect=OSError("sync failed")):
            with self.assertRaises(OSError):
                restore_copy(self.key)
        self.assertFalse(self.copy.exists())

    def test_failed_backup_sync_keeps_previous_archive(self):
        with patch.object(os, "fsync", side_effect=OSError("sync failed")):
            with self.assertRaisesRegex(OSError, "sync failed"):
                backup_fixture(self.key, EMPLOYEE)
        self.run_worker(restore_copy, self.key)
        self.assertEqual(self.copy.read_bytes(), self.content)

    def test_competing_restores_publish_once(self):
        def attempt():
            try:
                restore_copy(self.key)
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
        self.source_stat = self.original.stat()
        self.copy.symlink_to(self.original)
        with self.assertRaises(FileExistsError):
            restore_copy(self.key)
        self.assertTrue(self.copy.is_symlink())

    def test_reject_damaged_archive_before_creating_copy(self):
        valid = self.archive
        cases = {"empty": b"", "short nonce": valid[:7], "nonce only": valid[:12],
                 "short tag": valid[:-1], "trailing data": valid + b"x"}
        for name, index in (("nonce", 0), ("ciphertext", 12), ("tag", -1)):
            damaged = bytearray(valid)
            damaged[index] ^= 1
            cases[name] = bytes(damaged)
        for name, archive in cases.items():
            with self.subTest(damage=name):
                self.archive = archive
                self.backup.write_bytes(archive)
                self.run_worker(restore_copy, self.key, expected=AUTH_FAILED)
                self.assertFalse(os.path.lexists(self.copy))
                self.assertEqual(self.backup.read_bytes(), archive)


if __name__ == "__main__":
    unittest.main()
