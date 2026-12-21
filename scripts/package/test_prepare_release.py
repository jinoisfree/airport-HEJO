"""임시 Git 저장소와 읽기 전용 gh 대역에서 릴리스 준비를 검증한다."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

PACKAGE = Path(__file__).resolve().parent
sys.path.insert(0, str(PACKAGE))
from prepare_release import replace_pair

NOTES = "# 변경 기록\n\n예시 ## [Unreleased]\n\n## [Unreleased]\n\n- 새 기능\n\n## [0.8.0]\n\n- 기존 기능\n"


class PrepareTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.repo = home / "working tree"
        self.version = self.repo / "VERSION"
        self.notes = self.repo / "CHANGELOG.md"
        self.responses = home / "responses.json"
        binary = home / "bin"
        binary.mkdir()
        shutil.copyfile(PACKAGE / "fake_github.py", binary / "gh")
        (binary / "gh").chmod(0o700)
        self.env = dict(HOME=str(home), HERMES_HOME=str(home / "hermes"),
                        GH_CONFIG_DIR=str(home / "gh"), GH_FIXTURE_DIR=str(home),
                        PATH=str(binary) + os.pathsep + os.environ["PATH"], GIT_CONFIG_NOSYSTEM="1")
        scripts = self.repo / "scripts"
        (scripts / "package").mkdir(parents=True)
        shutil.copy(PACKAGE.parent / "release.sh", scripts)
        for name in ("prepare_release", "release_check", "release_local", "release_rules", "release_remote"):
            shutil.copy(PACKAGE / (name + ".py"), scripts / "package")
        (self.repo / ".gitignore").write_text("__pycache__/\ndist/\n")
        self.version.write_text("0.8.0\n")
        self.notes.write_text(NOTES, encoding="utf-8")
        self.git("init", "-q")
        self.git("config", "user.name", "fixture")
        self.git("config", "user.email", "user@example.com")
        self.git("remote", "add", "origin", "https://github.com/example/fixture.git")
        self.git("add", ".")
        self.git("commit", "-qm", "release: HEJO 0.8.2 이전 기록")
        self.git("commit", "--allow-empty", "-qm", "release: HEJO 0.8.3 추가 기록")
        self.remote("0.8.0")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, env=self.env)

    def remote(self, version):
        head = self.git("rev-parse", "HEAD").decode().strip()
        tag = {"ref": f"refs/tags/v{version}", "object": {"type": "commit", "sha": head}}
        self.responses.write_text(json.dumps({
            "repos/example/fixture/commits/main": {"sha": head},
            "repos/example/fixture/git/matching-refs/tags/v": [tag],
        }))

    def state(self):
        return tuple(path.read_bytes() if path.exists() else None for path in
                     (self.version, self.notes, self.repo / ".git/index"))

    def release(self, *args):
        return subprocess.run(["bash", self.repo / "scripts/release.sh", *args],
                              cwd=self.repo.parent, env=self.env, capture_output=True)

    def reject(self, version):
        before = self.state()
        self.assertNotEqual(self.release("prepare", version).returncode, 0)
        self.assertEqual(before, self.state())

    def test_floor_and_retry(self):
        for version in ("0.8", "0.8.04", "0.8.0", "0.8.2", "0.8.3"):
            self.reject(version)
        self.remote("0.8.9")
        self.reject("0.8.9")
        index = self.state()[2]
        result = self.release("prepare", "0.8.10")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.version.read_bytes(), b"0.8.10\n")
        self.assertEqual(self.notes.read_text(encoding="utf-8"),
                         NOTES.replace("- 새 기능", "## [0.8.10]\n\n- 새 기능"))
        self.assertEqual(index, self.state()[2])
        self.reject("0.8.11")
        self.git("commit", "-qam", "release: HEJO 0.8.10")
        self.reject("0.8.11")  # 미출시 항목이 비었다.

    def test_staged_and_unstaged_changes(self):
        for path, text in ((self.version, "0.8.0"), (self.notes, NOTES + "\n")):
            original = path.read_bytes()
            path.write_text(text, encoding="utf-8")
            self.reject("0.8.4")
            self.git("add", path.name)
            self.reject("0.8.4")
            path.write_bytes(original)
            self.reject("0.8.4")  # 작업 트리는 HEAD와 같고 인덱스만 다르다.
            self.git("add", path.name)

    def test_missing_or_untracked(self):
        for path in (self.version, self.notes):
            original = path.read_bytes()
            path.unlink()
            self.reject("0.8.4")
            path.write_bytes(original)
            self.git("rm", "--cached", "-q", path.name)
            self.reject("0.8.4")
            self.git("add", path.name)

    def test_missing_history_and_duplicate_heading(self):
        self.responses.unlink()
        self.reject("0.8.4")
        self.remote("0.8.0")
        self.notes.write_text(NOTES + "\n## [0.8.0]\n\n- 중복\n", encoding="utf-8")
        self.git("commit", "-qam", "duplicate")
        self.reject("0.8.4")

    def test_package_requires_clean_release_and_fresh_output(self):
        packer = self.repo / "scripts/package/make-zip.sh"
        packer.write_text('set -eu\n[ "$1" = --source ] && [ "$3" = --out ] || exit 2\n'
                          'cd "$4"\nmkdir HEJO.app\n')
        self.git("add", ".")
        self.git("commit", "-qm", "release: HEJO 0.8.01")
        self.assertNotEqual(self.release("package").returncode, 0)
        self.assertFalse((self.repo / "dist").exists())
        self.git("commit", "--allow-empty", "-qm", "release: HEJO 0.8.0 기록")
        for _ in range(2):
            result = self.release("package")
            self.assertEqual(result.returncode, 0, result.stderr)
        (self.repo / "pending").touch()
        self.assertNotEqual(self.release("package").returncode, 0)
        self.assertEqual(len(list((self.repo / "dist").glob("*/HEJO.app"))), 2)

    def test_rollback_after_second_write_failure(self):
        before = self.state()
        replace = os.replace

        def fail_notes(source, target):
            if target == self.notes:
                raise OSError("write failure")
            replace(source, target)

        with patch("os.replace", side_effect=fail_notes), self.assertRaises(OSError):
            replace_pair(self.repo, "0.8.4", "new notes")
        self.assertEqual(before, self.state())


if __name__ == "__main__":
    unittest.main()
