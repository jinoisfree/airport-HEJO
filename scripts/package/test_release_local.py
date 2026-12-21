"""격리된 소스 사본에서 실제 릴리스 검사 CLI를 호출한다."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile


CHECK = Path(__file__).resolve().with_name("release_check.py")
NOTES = "## [Unreleased]\n\n## [1.2.3]\n\n- 배포 시험\n"


class LocalReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.env = {"PATH": os.environ["PATH"], "HOME": str(root),
                    "HERMES_HOME": str(root / "hermes"), "GIT_CONFIG_NOSYSTEM": "1"}
        self.source = root / "source copy"
        self.source.mkdir()
        self.version = self.source / "VERSION"
        self.version.write_text("1.2.3\n", encoding="utf-8")
        self.notes = self.source / "CHANGELOG.md"
        self.notes.write_text(NOTES, encoding="utf-8")
        self.app = root / "HEJO.app"
        self.plist = self.app / "Contents/Info.plist"
        self.plist.parent.mkdir(parents=True)
        self.zip = root / "renamed.zip"
        self.info = {"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "202402290000",
                     "HejoBuildCommit": ""}

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "user.email=user@example.com",
                                        "-c", "user.name=fixture", *args],
                                       cwd=self.source, env=self.env, text=True).strip()

    def repository(self):
        self.git("init", "-q")
        self.git("add", "VERSION", "CHANGELOG.md")
        self.git("commit", "-qm", "fixture")
        head = self.git("rev-parse", "HEAD")
        self.info["HejoBuildCommit"] = head[:10]
        return head

    def archive(self, copies=1):
        with zipfile.ZipFile(self.zip, "w") as archive:
            for _ in range(copies):
                archive.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(self.info))

    def check(self, *args, ok=True):
        proc = subprocess.run([sys.executable, "-I", "-B", CHECK, "check", "--source", self.source,
                               *args], env=self.env, text=True, capture_output=True)
        if ok:
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(proc.stderr, "")
            self.assertEqual(len(proc.stdout.splitlines()), 1)
            if "--json" not in args:
                self.assertEqual(proc.stdout, "1.2.3\n")
        else:
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(proc.stdout, "")
            self.assertTrue(proc.stderr)
            self.assertNotIn(str(self.source.parent), proc.stderr)
            self.assertNotIn("Traceback", proc.stderr)
        return proc

    def test_version_and_environment(self):
        self.check()
        self.env["HEJO_VERSION"] = "1.2.3"
        self.check()
        self.env["HEJO_VERSION"] = "sensitive-value"
        self.assertNotIn("sensitive-value", self.check(ok=False).stderr)
        del self.env["HEJO_VERSION"]
        for text in ("1.2.3\n\n", " 1.2.3", "01.2.3", "1.2", "1.2.3-rc", "１.2.3"):
            with self.subTest(text=text):
                self.version.write_text(text, encoding="utf-8")
                self.check(ok=False)
        self.version.unlink()
        self.check(ok=False)

    def test_changelog(self):
        for text in (NOTES * 2, NOTES.replace("1.2.3", "1.2.4"),
                     "## [1.2.3]\n- \n## [1.2.2]\n- 이전\n",
                     "## [1.2.3]\n<!-- 준비 중 -->\n### 제목\n"):
            with self.subTest(text=text):
                self.notes.write_text(text, encoding="utf-8")
                self.check(ok=False)
        self.notes.unlink()
        self.check(ok=False)

    def test_development_copy_only(self):
        self.info["CFBundleVersion"] = "0"
        self.plist.write_bytes(plistlib.dumps(self.info))
        self.check("--app", self.app)
        self.info["CFBundleVersion"] = "202401010000"
        self.archive()
        self.check("--zip", self.zip, ok=False)
        self.repository()
        self.check("--app", self.app, ok=False)

    def test_git_artifacts_and_json(self):
        head = self.repository()
        self.plist.write_bytes(plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY))
        self.check("--app", self.app)
        self.archive()
        self.check("--zip", self.zip)
        result = json.loads(self.check("--zip", self.zip, "--json").stdout)
        data = self.zip.read_bytes()
        self.assertEqual(result, {"version": "1.2.3", "build": "202402290000", "commit": head,
                                  "size": len(data), "sha256": hashlib.sha256(data).hexdigest()})
        self.git("commit", "--allow-empty", "-qm", "newer")
        self.check("--app", self.app, ok=False)
        self.check("--zip", self.zip, "--json", ok=False)

    def test_invalid_metadata(self):
        self.repository()
        for key, value in (("CFBundleShortVersionString", "1.2.2"), ("CFBundleVersion", "0"),
                           ("CFBundleVersion", "202502290000"), ("CFBundleVersion", 202401010000),
                           ("HejoBuildCommit", "HEAD"), ("HejoBuildCommit", ""),
                           ("HejoBuildCommit", self.git("rev-parse", "HEAD:VERSION"))):
            with self.subTest(key=key, value=value):
                old = self.info[key]
                self.info[key] = value
                self.archive()
                self.check("--zip", self.zip, ok=False)
                self.info[key] = old

    def test_ambiguous_prefix_includes_head(self):
        head = self.repository()
        self.archive()
        # 같은 접두사의 두 객체 중 첫째가 HEAD여도 선택하면 안 된다.
        other = head[:-1] + ("0" if head[-1] != "0" else "1")
        stub = self.source.parent / "git"
        stub.write_text('#!/bin/sh\ncase "$4" in\n'
                        f'--disambiguate=*) echo {head}; echo {other} ;;\n'
                        f'--verify) echo {head} ;;\n'
                        '-t) echo commit ;;\n*) exit 1 ;;\nesac\n', encoding="utf-8")
        stub.chmod(0o700)
        self.env["PATH"] = str(stub.parent) + os.pathsep + self.env["PATH"]
        self.assertIn("하나로", self.check("--zip", self.zip, ok=False).stderr)

    def test_missing_duplicate_or_damaged_plist(self):
        self.repository()
        self.archive(copies=0)
        self.check("--zip", self.zip, ok=False)
        with self.assertWarns(UserWarning):
            self.archive(copies=2)
        self.check("--zip", self.zip, ok=False)
        self.zip.write_bytes(b"invalid")
        self.check("--zip", self.zip, ok=False)
        self.plist.write_bytes(b"<plist>")
        self.check("--app", self.app, ok=False)


if __name__ == "__main__":
    unittest.main()
