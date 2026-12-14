import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from verify_source import verify


class SourceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.name = "sample-arm64.img"
        self.signer = "A" * 40
        self.image = self.root / self.name
        self.image.write_bytes(b"abc")
        self.digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        self.sums = self.root / "SHA256SUMS"
        self.sums.write_text(f"{self.digest} *{self.name}\n")
        (self.root / "release.gpg").write_bytes(b"invalid")
        (self.root / "SHA256SUMS.gpg").write_bytes(b"invalid")
        self.valid = f"[GNUPG:] VALIDSIG {self.signer} 2026-01-01 1 0 4 0 1 8 00\n".encode()

    def check(self):
        pin = hashlib.sha256(self.sums.read_bytes()).hexdigest()
        return verify(self.root, self.name, pin, self.signer)

    def test_real_gpgv_rejects_garbage(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.check()

    @patch("verify_source.subprocess.run")
    def test_signed_source_and_tampering(self, run):
        run.return_value.stdout = self.valid
        self.assertEqual(self.check(), self.digest)
        self.assertEqual(run.call_args.kwargs["input"], self.sums.read_bytes())
        self.image.write_bytes(b"abd")
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            self.check()

    @patch("verify_source.subprocess.run")
    def test_bad_signature_status(self, run):
        for status in (b"", self.valid * 2, self.valid.replace(b"A" * 40, b"B" * 40),
                       self.valid.replace(b" 8 ", b" 2 "), b"[GNUPG:] EXPKEYSIG\n" + self.valid):
            run.return_value.stdout = status
            with self.subTest(status=status), self.assertRaises(ValueError):
                self.check()

    @patch("verify_source.subprocess.run")
    def test_duplicate_checksum(self, run):
        run.return_value.stdout = self.valid
        self.sums.write_bytes(self.sums.read_bytes() * 2)
        with self.assertRaisesRegex(ValueError, "duplicate"):
            self.check()

    def test_wrong_release_architecture_or_link(self):
        with self.assertRaisesRegex(ValueError, "release"):
            verify(self.root, self.name, "0" * 64, self.signer)
        for name in ("sample-amd64.img", "../sample-arm64.img", "linked-arm64.img"):
            if name.startswith("linked"):
                (self.root / name).symlink_to(self.image)
            with self.subTest(name=name), self.assertRaises(ValueError):
                verify(self.root, name, "0" * 64, self.signer)
