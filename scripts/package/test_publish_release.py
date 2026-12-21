"""공개 ZIP과 서버 게시 간의 대조. 임시 저장소와 gh 대역만 쓴다."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import zipfile

import pytest


HERE = Path(__file__).resolve().parent
PUBLISH = HERE / "publish-app.sh"
FAKE = HERE / "fake_github.py"


@pytest.fixture
def env(tmp_path):
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    home = tmp_path / "server"
    home.mkdir()
    fake = bin_dir / "gh"
    shutil.copyfile(FAKE, fake)
    fake.chmod(0o700)
    return dict(PATH=str(bin_dir) + os.pathsep + os.environ["PATH"], HOME=str(tmp_path),
                HERMES_HOME=str(home), GH_CONFIG_DIR=str(tmp_path / "config"),
                GH_FIXTURE_DIR=str(tmp_path), TMPDIR=str(tmp_path),
                GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")


def run(env, *args):
    return subprocess.run(args, env=env, text=True, capture_output=True, timeout=30)


def test_only_explicit_zip_can_start_publish(tmp_path, env):
    # 복사한 명령 옆의 빌드 도구와 조회 도구가 한 번이라도 실행되면 흔적을 남긴다.
    package = tmp_path / "scripts" / "package"
    package.mkdir(parents=True)
    script = package / PUBLISH.name
    shutil.copyfile(PUBLISH, script)
    for spy in (package / "make-zip.sh", tmp_path / "bin" / "gh", tmp_path / "bin" / "swift"):
        spy.write_text('#!/bin/bash\ntouch "$HOME/called"\nexit 1\n')
        spy.chmod(0o700)
    for args in ([], ["--zip"], ["--zip", ""], ["--zip", "--force"], ["--out", tmp_path],
                 ["--zip", "input.zip", "--out", tmp_path]):
        result = run(env, "bash", script, *args)
        assert result.returncode == 2, result.stderr
        assert not (tmp_path / "called").exists()
        assert not list(Path(env["HERMES_HOME"]).iterdir())
        assert not list(tmp_path.glob("hejo-publish-*"))


@pytest.fixture
def publication(tmp_path, env):
    repo = tmp_path / "repo"
    repo.mkdir()

    def git(*args):
        result = run(env, "git", "-C", repo, "-c", "user.name=test", "-c", "user.email=user@example.com", *args)
        result.check_returncode()
        return result.stdout.strip()

    git("init", "-q", "--template=")
    git("remote", "add", "origin", "https://github.com/example/fixture.git")
    (repo / "VERSION").write_text("0.1.0\n")
    (repo / "CHANGELOG.md").write_text("## [Unreleased]\n\n## [0.1.0]\n\n- 최초 게시\n")
    git("add", ".")
    git("commit", "-qm", "release: HEJO 0.1.0")
    head = git("rev-parse", "HEAD")
    home = Path(env["HERMES_HOME"])
    installed = home / "plugins" / "hejo_app"
    installed.mkdir(parents=True)
    (installed / ".installed-commit").write_text(head + "\n")
    app = home / "hejo_app"
    app.mkdir()
    (app / "running.json").write_text(json.dumps({"commit": head, "pid": 1, "started_at": "2026-01-01T00:00:00Z"}))
    archive = tmp_path / "input.zip"
    with zipfile.ZipFile(archive, "w") as zf:
        zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps({
            "CFBundleVersion": "202501010000", "CFBundleShortVersionString": "0.1.0", "HejoBuildCommit": head[:10]}))
    run(env, "python3", "-I", FAKE, "seed", tmp_path, repo, archive).check_returncode()

    def publish():
        result = run(env, "bash", PUBLISH, "--force", "--allow-adhoc", "--source", repo, "--zip", archive)
        assert not list(tmp_path.glob("hejo-publish-*"))
        assert str(tmp_path) not in result.stdout + result.stderr
        return result

    return publish, app / "app-releases"


def test_lookup_failure_does_not_create_publish_folder(tmp_path, publication):
    publish, folder = publication
    (tmp_path / "responses.json").unlink()
    assert publish().returncode == 1
    assert not folder.exists()


@pytest.mark.parametrize("error", ["tag", "digest", "version", "notes", "head"])
def test_failed_comparison_leaves_server_untouched(tmp_path, publication, env, error):
    publish, folder = publication
    publish().check_returncode()
    folder.chmod(0o750)
    before = {entry.name: entry.read_bytes() for entry in folder.iterdir()}
    responses = tmp_path / "responses.json"
    data = json.loads(responses.read_bytes())
    repo = tmp_path / "repo"
    if error == "tag":
        data["repos/example/fixture/git/matching-refs/tags/v"][0]["object"]["sha"] = "0" * 40
    elif error == "digest":
        data["repos/example/fixture/releases/tags/v0.1.0"]["assets"][0]["digest"] = "sha256:" + "0" * 64
    elif error == "version":
        (repo / "VERSION").write_text("0.2.0\n")
    elif error == "notes":
        (repo / "CHANGELOG.md").unlink()
    else:
        run(env, "git", "-C", repo, "-c", "user.name=test", "-c", "user.email=user@example.com",
            "commit", "--allow-empty", "-qm", "next").check_returncode()
    responses.write_text(json.dumps(data))
    assert publish().returncode == 1
    assert folder.stat().st_mode & 0o777 == 0o750
    assert {entry.name: entry.read_bytes() for entry in folder.iterdir()} == before


def test_replacing_input_during_github_query_preserves_checked_bytes(tmp_path, publication):
    publish, folder = publication
    archive = tmp_path / "input.zip"
    original = archive.read_bytes()
    # 첫 GET 때 호출자가 넘긴 경로를 바꿔도 검사를 시작한 사본이 게시된다.
    (tmp_path / "bin" / "gh").write_text(
        '#!/bin/bash\nprintf changed > "$HOME/input.zip"\nexec python3 -I "$HOME/gh.py" "$@"\n')
    shutil.copyfile(FAKE, tmp_path / "gh.py")
    publish().check_returncode()
    assert archive.read_bytes() == b"changed"
    assert (folder / "HEJO-0.1.0-202501010000.zip").read_bytes() == original
