"""격리된 Git 사본에서 사용자 명령과 공개 자산, 서버 응답을 끝까지 대조한다."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import zipfile


def test_release_round_trip(tmp_path):
    root = tmp_path / "source copy"
    scripts = root / "scripts"
    package = scripts / "package"
    package.mkdir(parents=True)
    here = Path(__file__).resolve().parent
    for name in ("prepare_release.py", "release_check.py", "release_local.py",
                 "release_remote.py", "release_rules.py"):
        shutil.copy(here / name, package)
    shutil.copy(here.parent / "release.sh", scripts)
    (root / "VERSION").write_text("0.8.0\n")
    (root / "CHANGELOG.md").write_text("## [Unreleased]\n\n- New feature\n\n## [0.8.0]\n\n- First\n")
    gh = tmp_path / "gh"
    shutil.copy(here / "fake_github.py", gh)
    gh.chmod(0o700)
    env = dict(PATH=str(tmp_path) + os.pathsep + os.environ["PATH"], HOME=str(tmp_path),
               HERMES_HOME=str(tmp_path / "h"), GH_CONFIG_DIR=str(tmp_path / "config"),
               GH_FIXTURE_DIR=str(tmp_path), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)

    def run(*args, success=True):
        result = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True, timeout=30)
        assert (result.returncode == 0) == success, (result.stdout, result.stderr)
        return result.stdout.strip()

    def git(*args):
        return run("git", "-c", "user.name=test", "-c", "user.email=user@example.com", *args)

    def cli(*args, **kwargs):
        return run("bash", "scripts/release.sh", *args, **kwargs)

    archive = tmp_path / "original.zip"
    server = tmp_path / "response.json"

    def record(version):
        commit = git("rev-parse", "--short", "HEAD")
        build = "202601010000"
        info = {"CFBundleShortVersionString": version, "CFBundleVersion": build, "HejoBuildCommit": commit}
        with zipfile.ZipFile(archive, "w") as zf:
            zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(info))
        run(sys.executable, "-I", here / "fake_github.py", "seed", tmp_path, root, archive)
        data = archive.read_bytes()
        return dict(version=version, build=build, commit=commit, size=len(data),
                    sha256=hashlib.sha256(data).hexdigest())

    git("init", "-q")
    git("remote", "add", "origin", "https://github.com/example/fixture.git")
    git("add", ".")
    git("commit", "-qm", "release: HEJO 0.8.3 existing title")
    record("0.8.0")
    assert cli("check") == "0.8.0"
    cli("prepare", "0.8.3", success=False)
    cli("prepare", "0.8.4")
    assert cli("check") == "0.8.4"
    assert "## [0.8.4]\n\n- New feature" in (root / "CHANGELOG.md").read_text()
    cli("package", success=False)
    git("commit", "-qam", "release: HEJO 0.8.4")
    expected = record("0.8.4")
    server.write_text(json.dumps(expected))
    assert "0.8.4" in cli("status", "--server", server)
    verify = ("verify", "--zip", archive, "--server", server)
    cli(*verify)
    server.write_text(json.dumps(dict(expected, sha256="0" * 64)))
    cli(*verify, success=False)
    server.write_text(json.dumps(expected))
    with zipfile.ZipFile(archive, "a") as zf:
        zf.writestr("extra", "changed")
    cli(*verify, success=False)
