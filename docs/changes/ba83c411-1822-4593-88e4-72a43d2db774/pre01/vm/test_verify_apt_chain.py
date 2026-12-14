import hashlib
import json
import lzma
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent / "verify_apt_chain.py"
TOOLS = "/usr/bin:/usr/local/bin:/opt/homebrew/bin"
PACKAGES_PATH = "main/binary-arm64/Packages.xz"


def digest(data):
    return hashlib.sha256(data).hexdigest()


class AptChainTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not (shutil.which("gpg", path=TOOLS) and shutil.which("gpgv", path=TOOLS)):
            raise unittest.SkipTest("gpg and gpgv are required for the apt chain tests")
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.home = Path(temp.name)
        cls.sign_home = cls.home / "sign"
        cls.pin_home = cls.home / "pin"
        for path in (cls.sign_home, cls.pin_home):
            path.mkdir(mode=0o700)
            cls.addClassCleanup(subprocess.run, ["gpgconf", "--kill", "all"], env=cls.env(path),
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cls.keys = {}
        for name, expiry, faked in (("good", "never", None), ("other", "never", None),
                                    ("expired", "1d", "20200101T000000!"), ("revoked", "never", None)):
            cls.gpg(["--passphrase", "", "--quick-generate-key", f"Test {name} <{name}@example.com>",
                     "ed25519", "sign", expiry], faked=faked)
            listing = cls.gpg(["--with-colons", "--list-keys", f"<{name}@example.com>"]).decode()
            cls.keys[name] = next(line.split(":")[9] for line in listing.splitlines() if line.startswith("fpr:"))
        public = cls.gpg(["--export"] + list(cls.keys.values()))
        cls.gpg(["--import"], home=cls.pin_home, data=public)
        revocation = (cls.sign_home / "openpgp-revocs.d" / f"{cls.keys['revoked']}.rev").read_text()
        cls.gpg(["--import"], home=cls.pin_home, data=revocation.replace(":-----BEGIN", "-----BEGIN").encode())
        cls.pin = cls.gpg(["--export"], home=cls.pin_home)

    @classmethod
    def env(cls, home):
        return {"PATH": TOOLS, "HOME": str(cls.home), "GNUPGHOME": str(home), "LC_ALL": "C"}

    @classmethod
    def gpg(cls, arguments, home=None, data=None, faked=None):
        extra = ["--faked-system-time", faked] if faked else []
        return subprocess.run(["gpg", "--batch", "--quiet", "--yes"] + extra + arguments, input=data,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True,
                              env=cls.env(home or cls.sign_home), timeout=60).stdout

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "repo"
        self.root.mkdir()
        self.baseline_path = Path(temp.name) / "baseline.json"
        (self.root / "pin.gpg").write_bytes(self.pin)
        self.debs = {}
        for name in ("alpha", "beta"):
            data = b"!<arch>\n" + f"debian-binary {name} payload\n".encode() * 8
            filename = f"{name}_1.0-1_arm64.deb"
            (self.root / filename).write_bytes(data)
            self.debs[name] = (filename, digest(data), len(data))
        self.baseline = {
            "fingerprints": [self.keys["good"], self.keys["expired"], self.keys["revoked"]],
            "packages_path": PACKAGES_PATH, "architecture": "arm64",
            "packages": [{"name": name, "version": "1.0-1", "filename": filename, "sha256": sha}
                         for name, (filename, sha, _) in self.debs.items()],
        }
        self.write_packages()
        self.write_release()

    def write_packages(self, arch="arm64"):
        stanzas = [f"Package: {name}\nVersion: 1.0-1\nArchitecture: {arch if name == 'beta' else 'arm64'}\n"
                   f"Filename: pool/main/{name[0]}/{name}/{filename}\nSize: {size}\nSHA256: {sha}\n"
                   f"Description: test package\n multi-line body\n .\n end\n"
                   for name, (filename, sha, size) in self.debs.items()]
        (self.root / "Packages.xz").write_bytes(lzma.compress("\n".join(stanzas).encode(), format=lzma.FORMAT_XZ))

    def write_release(self, signer="good", valid_until="Thu, 01 Jan 2099 00:00:00 UTC"):
        packages = (self.root / "Packages.xz").read_bytes()
        release = ("Origin: Test\nSuite: testing\nCodename: test\nDate: Mon, 14 Dec 2026 00:00:00 UTC\n"
                   f"Valid-Until: {valid_until}\nArchitectures: arm64 all\nComponents: main\n"
                   f"SHA256:\n {'0' * 64} 10 main/binary-amd64/Packages.xz\n"
                   f" {digest(packages)} {len(packages)} {PACKAGES_PATH}\n")
        faked = "20200101T120000!" if signer == "expired" else None
        signed = self.gpg(["--digest-algo", "SHA512", "--local-user", self.keys[signer] + "!", "--clearsign"],
                          data=release.encode(), faked=faked)
        (self.root / "InRelease").write_bytes(signed)

    def verify(self):
        self.baseline_path.write_text(json.dumps(self.baseline))
        return subprocess.run([sys.executable, "-IB", str(SCRIPT), str(self.root), str(self.baseline_path)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=120,
                              env={"PATH": TOOLS, "HOME": str(self.home)})

    def assert_ok(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        sha = digest((self.root / "InRelease").read_bytes())
        expected = [f"{name} 1.0-1 {s}" for name, (_, s, _) in self.debs.items()] + [f"APT_CHAIN_OK {sha}"]
        self.assertEqual(result.stdout.splitlines(), expected)
        return sha

    def assert_rejected(self, code):
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr.strip(), f"APT_CHAIN_REJECTED {code}")

    def test_happy_path_with_pinned_inrelease(self):
        self.baseline["inrelease_sha256"] = self.assert_ok()
        self.assert_ok()
        self.write_release(valid_until="Fri, 01 Jan 2100 00:00:00 UTC")
        self.assert_rejected("inrelease_unexpected")

    def test_inrelease_body_tampered(self):
        self.assert_ok()
        path = self.root / "InRelease"
        path.write_bytes(path.read_bytes().replace(b"Suite: testing", b"Suite: testinx"))
        self.assert_rejected("signature_gpgv_failed")

    def test_packages_index_tampered(self):
        self.assert_ok()
        self.write_packages(arch="all")
        self.assert_rejected("packages_checksum_mismatch")

    def test_deb_byte_flipped(self):
        self.assert_ok()
        path = self.root / self.debs["beta"][0]
        data = bytearray(path.read_bytes())
        data[-1] ^= 1
        path.write_bytes(bytes(data))
        self.assert_rejected("deb_checksum_mismatch")

    def test_deb_symlink_rejected(self):
        self.assert_ok()
        path = self.root / self.debs["beta"][0]
        target = self.root.parent / "outside.deb"
        path.rename(target)
        path.symlink_to(target)
        self.assert_rejected("missing_or_linked_input")

    def test_signature_by_unpinned_key(self):
        self.assert_ok()
        self.write_release(signer="other")
        self.assert_rejected("signature_unpinned")

    def test_signature_by_expired_key(self):
        self.assert_ok()
        self.write_release(signer="expired")
        self.assert_rejected("signature_expired_revoked_or_bad")

    def test_signature_by_revoked_key(self):
        self.assert_ok()
        self.write_release(signer="revoked")
        self.assert_rejected("signature_expired_revoked_or_bad")

    def test_valid_until_in_past(self):
        self.assert_ok()
        self.baseline["now"] = "2098-12-31T23:59:59+00:00"
        self.assert_ok()
        self.baseline["now"] = "2099-01-01T00:00:01Z"
        self.assert_rejected("release_expired")
        del self.baseline["now"]
        self.write_release(valid_until="Wed, 01 Jan 2020 00:00:00 UTC")
        self.assert_rejected("release_expired")

    def test_package_stanza_amd64(self):
        self.assert_ok()
        self.write_packages(arch="amd64")
        self.write_release()
        self.assert_rejected("packages_entry_missing")

    def test_unlisted_extra_deb(self):
        self.assert_ok()
        (self.root / "gamma_1.0-1_arm64.deb").write_bytes(b"!<arch>\nextra")
        self.assert_rejected("deb_unlisted")

    def test_content_outside_signed_block(self):
        self.assert_ok()
        path = self.root / "InRelease"
        original = path.read_bytes()
        path.write_bytes(original + b"Suite: unsigned\n")
        self.assert_rejected("inrelease_content_outside_signature")
        path.write_bytes(b"Suite: unsigned\n\n" + original)
        self.assert_rejected("inrelease_not_clearsigned")


if __name__ == "__main__":
    unittest.main()
