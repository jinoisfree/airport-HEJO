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

import pytest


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


def test_operator_publish_gates(tmp_path, monkeypatch):
    """운영자 확인 취소와 승인 사이 상태 변경, 공개 후 검증을 대역으로 시험한다."""
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parent))
    import release_observation as observation
    import release_remote as remote

    archive = tmp_path / "local.zip"
    archive.write_bytes(b"original")
    info = dict(version="0.8.12", build="202601010000", commit="a" * 40,
                size=8, sha256=hashlib.sha256(archive.read_bytes()).hexdigest())
    calls = []

    def git(root, *args):
        return {"status": "", "log": "release: HEJO 0.8.12", "show": "## [0.8.12]\n- notes",
                "rev-parse": "receipt.json"}[args[0]]

    def execute(command, **options):
        if command[0] == "gh":
            assert Path(command[4]).read_bytes() == b"original"
            assert command[4].name == "HEJO-0.8.12-202601010000.zip"
            assert command[command.index("--target") + 1] == info["commit"]
            assert options["input"].strip() == "- notes"
        else:
            assert command[0] == "bash" and command[1].name == "publish-app.sh"
            assert "--force" not in command and "--allow-adhoc" not in command
        calls.append(command[0])

    monkeypatch.setattr(remote, "git", git)
    monkeypatch.setattr(remote, "github_path", lambda root: "repos/example/fixture")
    monkeypatch.setattr(remote, "tags", lambda repo: {})
    monkeypatch.setattr(remote, "run", lambda *args: json.dumps(info))
    monkeypatch.setattr(remote, "check_signature", lambda *args: None)
    monkeypatch.setattr(remote, "check_github", lambda *args: calls.append("verified"))
    monkeypatch.setattr(remote.subprocess, "run", execute)
    monkeypatch.setattr(remote.sys.stdin, "isatty", lambda: False)
    monkeypatch.setattr(observation, "observe", lambda *args: "await_release")
    receipt = tmp_path / "receipt.json"
    receipt.write_text(json.dumps(dict(info, sha256="0" * 64)))
    with pytest.raises(remote.CheckError, match="자동 준비"):
        remote.publish(tmp_path, "github", archive, None)
    receipt.write_text(json.dumps(info))
    with pytest.raises(remote.CheckError):
        remote.publish(tmp_path, "github", archive, None)
    monkeypatch.setattr(remote.sys.stdin, "isatty", lambda: True)
    monkeypatch.setattr("builtins.input", lambda prompt: "server v0.8.12")
    with pytest.raises(remote.CheckError):
        remote.publish(tmp_path, "github", archive, None)
    monkeypatch.setattr("builtins.input", lambda prompt: "github v0.8.12")
    stages = iter(["await_release", "await_server"])
    monkeypatch.setattr(observation, "observe", lambda *args: next(stages))
    with pytest.raises(remote.CheckError):
        remote.publish(tmp_path, "github", archive, None)
    assert not calls
    monkeypatch.setattr(observation, "observe", lambda *args: "await_release")
    remote.publish(tmp_path, "github", archive, None)
    assert calls == ["gh", "verified"]
    monkeypatch.setattr("builtins.input", lambda prompt: "server v0.8.12")
    monkeypatch.setattr(observation, "observe", lambda *args: "await_server")
    remote.publish(tmp_path, "server", archive, None)
    assert calls == ["gh", "verified", "bash"]
    monkeypatch.setattr(observation, "observe", lambda *args: "verified")
    with pytest.raises(remote.CheckError):
        remote.publish(tmp_path, "server", archive, None)
    assert len(calls) == 3


def test_public_release_requires_identity_signature(tmp_path, monkeypatch):
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parent))
    import release_remote as remote
    from types import SimpleNamespace

    def simulate(command, reason):
        if command[0].endswith("/ditto"):
            (command[-1] / "HEJO.app").mkdir()
        else:
            assert command[1:4] == ["--verify", "--deep", "--strict"]

    monkeypatch.setattr(remote, "run", simulate)
    for signed, details in [(False, b"Signature=adhoc"), (True, b"Authority=fixture")]:
        directory = tmp_path / str(signed)
        directory.mkdir()
        monkeypatch.setattr(remote.subprocess, "run", lambda *a, **kw: SimpleNamespace(returncode=0, stderr=details))
        if signed:
            remote.check_signature(directory / "original.zip")
        else:
            with pytest.raises(remote.CheckError):
                remote.check_signature(directory / "original.zip")


def test_auto_cli_resume_with_public_asset(tmp_path):
    """실제 명령 두 개를 연결하고 네트워크·서명·앱 빌드는 대역을 사용한다."""
    here = Path(__file__).resolve().parent
    root = tmp_path / "release copy"
    scripts = root / "scripts"
    package = scripts / "package"
    package.mkdir(parents=True)
    for source in [*here.glob("release_*.py"), here / "prepare_release.py"]:
        shutil.copyfile(source, package / source.name)
    shutil.copy(here.parent / "release.sh", scripts)
    for script in ("check-private.sh", "check-examples.py"):
        (scripts / script).write_text("exit 0\n" if script.endswith(".sh") else "pass\n")
    (root / ".gitignore").write_text("dist/\n__pycache__/\n")
    (root / "VERSION").write_text("0.8.11\n")
    (root / "CHANGELOG.md").write_text("## [Unreleased]\n- New\n## [0.8.11]\n- Old\n")
    (package / "make-zip.sh").write_text("""set -eu
python3 -I - "$2" "$4" <<'PY'
import pathlib, plistlib, subprocess, sys, zipfile
root, out = map(pathlib.Path, sys.argv[1:])
commit = subprocess.check_output(["git", "-C", root, "rev-parse", "--short", "HEAD"], text=True).strip()
info = dict(CFBundleShortVersionString="0.8.12", CFBundleVersion="202602010000", HejoBuildCommit=commit)
with zipfile.ZipFile(out / "HEJO-0.8.12-202602010000.zip", "w") as zf:
    zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(info))
print("완료:", out / "HEJO-0.8.12-202602010000.zip")
PY
""")
    gh = tmp_path / "gh"
    shutil.copyfile(here / "fake_github.py", gh)
    gh.chmod(0o700)
    env = dict(PATH=str(tmp_path) + os.pathsep + os.environ["PATH"], HOME=str(tmp_path),
               HERMES_HOME=str(tmp_path / "h"), GH_CONFIG_DIR=str(tmp_path / "config"),
               GH_FIXTURE_DIR=str(tmp_path), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
               HEJO_SIGNING_IDENTITY="fixture")

    def run(*args, ok=True):
        result = subprocess.run(args, cwd=root, env=env, capture_output=True, text=True, timeout=45)
        assert (result.returncode == 0) == ok, (result.stdout, result.stderr)
        return result.stdout.strip()

    run("git", "init", "-q")
    run("git", "config", "user.email", "user@example.com")
    run("git", "config", "user.name", "fixture")
    run("git", "remote", "add", "origin", "https://github.com/example/fixture.git")
    run("git", "add", ".")
    run("git", "commit", "-qm", "feat: example")
    head = run("git", "rev-parse", "HEAD")
    api = "repos/example/fixture/"
    releases = api + "releases?per_page=100&page=1"
    responses = tmp_path / "responses.json"
    responses.write_text(json.dumps({api + "commits/main": {"sha": head},
                                     releases: [],
                                     api + "git/matching-refs/tags/v": []}))
    cmd = ["bash", "scripts/release.sh", "auto"]
    assert "0.8.12" in run(*cmd)
    assert not run("git", "status", "--porcelain")
    assert "await_push" in run(*cmd, "--prepare")
    release = run("git", "rev-parse", "HEAD")
    assert release != head
    archive, = (root / "dist").glob("**/*.zip")
    data = json.loads(responses.read_bytes())
    data[api + "commits/main"]["sha"] = release
    responses.write_text(json.dumps(data))
    assert "await_release" in run(*cmd, "--resume")
    run(sys.executable, "-I", here / "fake_github.py", "seed", tmp_path, root, archive)
    data = json.loads(responses.read_bytes())
    data[releases] = [data[api + "releases/latest"]]
    responses.write_text(json.dumps(data))
    assert "await_server" in run(*cmd, "--resume")
    server = tmp_path / "response.json"
    server.write_text(json.dumps(dict(version="0.8.12", commit=release[:9], build="202602010000",
                                      size=archive.stat().st_size, sha256=hashlib.sha256(archive.read_bytes()).hexdigest())))
    assert "verified" in run(*cmd, "--resume", "--server", server)
    assert run("git", "rev-parse", "HEAD") == release
    assert list((root / "dist").glob("**/*.zip")) == [archive]
