"""실제 CLI와 임시 Git 이력, GET 전용 대역으로 배포 대조를 검사한다."""
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


HERE = Path(__file__).resolve().parent
API = "repos/example/fixture/"
REFS = API + "git/matching-refs/tags/v"
RELEASE = API + "releases/tags/v0.8.0"
MAIN = API + "commits/main"


class RemoteTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        tools = self.root / "bin"
        tools.mkdir()
        gh = tools / "gh"
        shutil.copyfile(HERE / "fake_github.py", gh)
        gh.chmod(0o700)
        self.env = dict(HOME=str(self.root), HERMES_HOME=str(self.root / "hermes"),
                        GH_CONFIG_DIR=str(self.root / "gh"), GH_FIXTURE_DIR=str(self.root),
                        PATH=str(tools) + os.pathsep + os.environ["PATH"], GIT_CONFIG_NOSYSTEM="1")
        self.repo = self.root / "source"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "user@example.com")
        self.git("remote", "add", "origin", "https://github.com/example/fixture.git")
        (self.repo / "VERSION").write_text("0.8.0\n")
        (self.repo / "CHANGELOG.md").write_text("## [Unreleased]\n- next\n## [0.8.0]\n- first\n")
        self.git("add", "VERSION", "CHANGELOG.md")
        self.git("commit", "-qm", "first")
        self.first = self.git("rev-parse", "HEAD")
        self.git("commit", "--allow-empty", "-qm", "release: HEJO 0.8.3 candidate")
        self.head = self.git("rev-parse", "HEAD")
        self.archive = self.root / "renamed.zip"
        info = dict(CFBundleShortVersionString="0.8.0", CFBundleVersion="202501010000",
                    HejoBuildCommit=self.head[:9])
        with zipfile.ZipFile(self.archive, "w") as zf:
            zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(info))
        subprocess.run([sys.executable, "-I", HERE / "fake_github.py", "seed", self.root,
                        self.repo, self.archive], check=True, env=self.env)
        self.responses = self.root / "responses.json"
        self.data = json.loads(self.responses.read_bytes())
        self.server = self.root / "server.json"
        raw = self.archive.read_bytes()
        self.record = dict(version="0.8.0", build="202501010000", commit=self.head[:8],
                           size=len(raw), sha256=hashlib.sha256(raw).hexdigest())
        self.server.write_text(json.dumps(self.record))

    def git(self, *args):
        return subprocess.check_output(["git", "-C", self.repo, *args], env=self.env, text=True).strip()

    def cli(self, action, *extra, ok=True):
        self.responses.write_text(json.dumps(self.data))
        args = [sys.executable, "-I", HERE / "release_check.py", action, "--source", self.repo]
        if action in ("github", "verify"):
            args.extend(["--zip", self.archive])
        if action == "verify":
            args.extend(["--server", self.server])
        result = subprocess.run([*args, *extra], capture_output=True, env=self.env, text=True)
        self.assertEqual(result.returncode, 0 if ok else 1, result.stderr)
        if not ok:
            self.assertEqual(result.stdout, "")
            self.assertNotIn(str(self.root), result.stderr)
            self.assertNotIn("hidden", result.stderr)
        return result.stdout.strip()

    def test_lightweight_and_nested_tags(self):
        expected = dict(self.record, commit=self.head)
        self.assertEqual(json.loads(self.cli("github")), expected)
        self.git("remote", "set-url", "origin", "git@github.com:example/fixture.git")
        obj = self.data[REFS][0]["object"]
        for digit in ("a", "b"):
            obj.update(type="tag", sha=digit * 40)
            obj = {}
            self.data[API + "git/tags/" + digit * 40] = {"object": obj}
        obj.update(type="commit", sha=self.head)
        self.assertEqual(json.loads(self.cli("verify")), expected)
        obj.update(type="tag", sha="a" * 40)
        self.cli("github", ok=False)
        obj.update(type="tree")
        self.cli("github", ok=False)

    def test_release_mismatches(self):
        baseline = deepcopy(self.data)
        for field, value in (("tag_name", "v0.8.1"), ("draft", True), ("prerelease", True),
                             ("assets", baseline[RELEASE]["assets"] * 2)):
            with self.subTest(field=field):
                self.data = deepcopy(baseline)
                self.data[RELEASE][field] = value
                self.cli("github", ok=False)
        for field, value in (("name", "renamed.zip"), ("size", self.record["size"] + 1),
                             ("state", "starter"), ("digest", "sha256:" + "a" * 64), ("digest", None)):
            with self.subTest(field=field, value=value):
                self.data = deepcopy(baseline)
                asset = self.data[RELEASE]["assets"][0]
                if value is None:
                    del asset[field]
                else:
                    asset[field] = value
                self.cli("github", ok=False)

    def test_unknown_tag_and_different_head(self):
        self.data[REFS][0]["object"]["sha"] = self.first
        self.cli("github", ok=False)
        self.data[REFS][0]["ref"] += "1"
        self.data[REFS][0]["object"]["sha"] = self.head
        self.cli("github", ok=False)

    def test_missing_response_and_invalid_origins(self):
        self.data[RELEASE]["invalid"] = float("nan")
        self.cli("github", ok=False)
        del self.data[RELEASE]
        self.cli("github", ok=False)
        del self.data[REFS]
        self.cli("floor", ok=False)
        origin_with_user = self.git("remote", "get-url", "origin").replace("://", "://hidden@")
        for origin in (origin_with_user, "https://example.com/example/fixture"):
            self.git("remote", "set-url", "origin", origin)
            self.assertIn("원격 main  미확인", self.cli("status"))

    def test_server_mismatches(self):
        for field, value in (("commit", self.first[:8]), ("commit", ""), ("version", "0.8.1"),
                             ("build", "202501010001"), ("sha256", "b" * 64),
                             ("size", self.record["size"] + 1), ("size", float(self.record["size"])),
                             ("file", "hidden")):
            with self.subTest(field=field, value=value):
                self.server.write_text(json.dumps({**self.record, field: value}))
                self.cli("verify", ok=False)
        self.server.write_text("hidden")
        self.cli("verify", ok=False)

    def test_status_keeps_observations_separate(self):
        self.data[MAIN]["sha"] = self.first
        report = self.cli("status")
        self.assertIn("release 제목 최고 번호 (게시 여부 별도)  0.8.3", report)
        for value in ("소스 VERSION  0.8.0", "HEAD  " + self.head, "원격 main  " + self.first,
                      "태그  v0.8.0 " + self.head, "릴리스  v0.8.0", "서버 AppRelease  미확인"):
            self.assertIn(value, report)
        del self.data[MAIN]
        report = self.cli("status", "--server", self.server)
        self.assertIn("원격 main  미확인", report)
        self.assertIn("서버 AppRelease  0.8.0 build 202501010000", report)
        self.assertIn("릴리스  v0.8.0", report)

    def test_floor_uses_numeric_order_and_rejects_incomplete_history(self):
        self.assertEqual(self.cli("floor"), "0.8.3")
        self.git("tag", "v0.8.9")
        self.assertEqual(self.cli("floor"), "0.8.9")
        self.data[REFS][0]["ref"] = "refs/tags/v0.8.10"
        self.assertEqual(self.cli("floor"), "0.8.10")
        self.git("checkout", "-q", "--detach", self.first)
        self.cli("floor", ok=False)
        self.git("checkout", "-q", "--detach", self.head)
        (self.repo / ".git" / "shallow").write_text(self.head + "\n")
        self.cli("floor", ok=False)


if __name__ == "__main__":
    unittest.main()
