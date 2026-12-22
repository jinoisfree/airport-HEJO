"""임시 저장소에서 실패한 준비를 재개하고 기존 커밋과 ZIP을 보호한다."""
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_auto as auto


class AutoTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        env = patch.dict(os.environ, HOME=str(home), HERMES_HOME=str(home / "h"),
                         GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                         HEJO_SIGNING_IDENTITY="fixture")
        env.start()
        self.addCleanup(env.stop)
        self.root = root = home / "source"
        scripts = root / "scripts"
        scripts.mkdir(parents=True)
        (root / ".gitignore").write_text("dist/\n")
        (root / "VERSION").write_text("1.0.0\n")
        (root / "CHANGELOG.md").write_text("## [Unreleased]\n- change\n")
        (scripts / "check-private.sh").write_text('test ! -f "$HOME/fail-$1"\n')
        (scripts / "check-examples.py").write_text("pass\n")
        (scripts / "release.sh").write_text("""set -eu
test "$1" = package
test ! -f "$HOME/fail-package"
mkdir -p dist
mkdir dist/release-1.0.1.sample
zip="$PWD/dist/release-1.0.1.sample/HEJO-1.0.1-202602010000.zip"
echo original > "$zip"
echo "완료: $zip"
""")
        for args in [("init", "-q"), ("config", "user.email", "user@example.com"),
                     ("config", "user.name", "fixture"), ("add", "."), ("commit", "-qm", "feat: example")]:
            auto.git(root, *args)

        def prepare(source, version, server):
            (source / "VERSION").write_text(version + "\n")
            (source / "CHANGELOG.md").write_text(f"## [{version}]\n- change\n")

        def record(source, archive):
            return {"sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}

        for name, func in dict(candidate=lambda *args: "1.0.1", prepare_candidate=prepare,
                               local_record=record, observe=lambda *args: "await_push").items():
            mock = patch.object(auto, name, func)
            mock.start()
            self.addCleanup(mock.stop)

    def test_preconditions_preserve_worktree(self):
        root = self.root
        with patch.dict(os.environ, HEJO_SIGNING_IDENTITY=""):
            with self.assertRaises(auto.CheckError):
                auto.main(root, ["--prepare"])
        (root / "untracked").touch()
        with self.assertRaises(auto.CheckError):
            auto.main(root, ["--prepare"])
        self.assertEqual(auto.git(root, "status", "--porcelain"), "?? untracked")

    def test_retry_checks_then_reject_changed_notes(self):
        root = self.root
        fault = root.parent / "fail---self-test"
        fault.touch()
        with self.assertRaises(subprocess.CalledProcessError):
            auto.main(root, ["--prepare"])
        fault.unlink()
        notes = root / "CHANGELOG.md"
        original = notes.read_bytes()
        notes.write_text("other work")
        with self.assertRaises(auto.CheckError):
            auto.main(root, ["--resume"])
        notes.write_bytes(original)
        auto.main(root, ["--resume"])
        self.assertEqual(auto.git(root, "rev-list", "--count", "HEAD"), "2")

    def test_package_and_history_failures_do_not_repeat_successful_steps(self):
        root = self.root
        fault = root.parent / "fail-package"
        fault.touch()
        with self.assertRaises(subprocess.CalledProcessError):
            auto.main(root, ["--prepare"])
        fault.unlink()
        commit = auto.git(root, "rev-parse", "HEAD")
        with patch("sys.stdout", new_callable=io.StringIO) as output:
            auto.main(root, [])
        self.assertIn("--resume", output.getvalue())
        fault = root.parent / "fail---history"
        fault.touch()
        with self.assertRaises(subprocess.CalledProcessError):
            auto.main(root, ["--resume"])
        fault.unlink()
        auto.main(root, ["--resume"])
        with self.assertRaises(auto.CheckError):
            auto.main(root, ["--prepare"])
        self.assertEqual(auto.git(root, "rev-parse", "HEAD"), commit)
        archive, = (root / "dist").glob("**/*.zip")
        archive.write_bytes(b"changed")
        with self.assertRaisesRegex(auto.CheckError, "SHA256"):
            auto.main(root, ["--resume"])
        auto.git(root, "commit", "--allow-empty", "-qm", "release: HEJO 1.0.1")
        with self.assertRaisesRegex(auto.CheckError, "HEAD"):
            auto.main(root, ["--resume"])


if __name__ == "__main__":
    unittest.main()
