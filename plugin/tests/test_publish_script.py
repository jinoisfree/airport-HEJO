"""게시 스크립트 `scripts/package/publish-app.sh`(계약 10절 릴리스 폴더): 자체 시험이 통과하고, 두 번 게시하면 압축 파일이 하나만
남으며 플러그인이 재시작 없이 그 릴리스를 내준다. 같은 빌드를 --force로 다시 게시하면 다른 이름으로 두고 플러그인이 그것을 내준다.
빌드 번호 규칙(`release_rules.py`)과 build-app.sh가 그 규칙으로 빌드 전에 거부하는지(swift 빌드 없음). 모든 게시는 임시 `HERMES_HOME`에만 한다(swift 빌드 없음, `--zip`).
가짜 압축 파일은 서명이 없으므로 `--allow-adhoc`으로 게시한다(서명 확인은 publish-app.sh 자체 시험이 시험한다).
게시는 앱과 서버 플러그인이 같은 커밋일 때만 되므로, 임시 git 저장소의 커밋으로 가짜 앱을 만들고 임시 홈에 그 커밋의 설치 기록·
실행 기록을 둔다(같은 커밋 확인의 거절 경우는 publish-app.sh 자체 시험이 시험한다)."""

from __future__ import annotations

import datetime
import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import zipfile
from pathlib import Path

import pytest

from app_release_util import releases_dir, write_manifest
from harness import REPO_ROOT, async_test, make_env
from hejo_app.running_record import write_running_record

SCRIPT = REPO_ROOT / "scripts" / "package" / "publish-app.sh"
BUILD_SCRIPT = REPO_ROOT / "scripts" / "package" / "build-app.sh"
RULES = REPO_ROOT / "scripts" / "package" / "release_rules.py"

pytestmark = pytest.mark.skipif(shutil.which("bash") is None or shutil.which("python3") is None, reason="bash·python3 필요")


def _env(home: Path) -> dict[str, str]:
    env = dict(os.environ, HOME=str(home.parent), HERMES_HOME=str(home),
               GH_CONFIG_DIR=str(home.parent / "gh-config"), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    for key in ("GH_TOKEN", "GITHUB_TOKEN", "HEJO_VERSION"):
        env.pop(key, None)
    return env


def _publish_env(home: Path, repo: Path, archive: Path) -> dict[str, str]:
    env = _env(home)
    fixtures = repo.parent / "fixtures"
    fake = SCRIPT.with_name("fake_github.py")
    binary = repo.parent / "bin" / "gh"
    binary.parent.mkdir(exist_ok=True)
    shutil.copyfile(fake, binary)
    binary.chmod(0o700)
    env.update(GH_FIXTURE_DIR=str(fixtures), PATH=str(binary.parent) + os.pathsep + env["PATH"])
    subprocess.run(["python3", "-I", fake, "seed", fixtures, repo, archive], env=env, check=True)
    return env


def _same_commit(root: Path, home: Path) -> tuple[Path, str]:
    """임시 git 저장소에 커밋 하나를 만들고, `home`에 그 커밋의 설치 기록과 실행 기록을 둔다. (저장소, 짧은 해시)를 돌려준다."""
    repo = root / "repo"
    repo.mkdir()
    env = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CEILING_DIRECTORIES": str(root)}
    (repo / "VERSION").write_text("0.1.0\n")
    (repo / "CHANGELOG.md").write_text("## [Unreleased]\n\n## [0.1.0]\n\n- 시험용 변경\n")

    def git(*args: str) -> str:
        return subprocess.run(["git", "-C", str(repo), "-c", "user.name=test", "-c", "user.email=user@example.com",
                               "-c", "commit.gpgsign=false", *args], check=True, capture_output=True, text=True, env=env).stdout.strip()

    for args in (("init", "-q"), ("add", "."), ("commit", "-q", "-m", "x")):
        git(*args)
    git("remote", "add", "origin", "https://github.com/example/fixture.git")
    full, short = git("rev-parse", "HEAD"), git("rev-parse", "--short", "HEAD")
    installed = home / "plugins" / "hejo_app"
    installed.mkdir(parents=True, exist_ok=True)
    (installed / ".installed-commit").write_text(full + "\n")
    assert write_running_record(home, installed)  # 본체가 켜질 때 쓰는 그대로
    return repo, short


def _fake_zip(path: Path, build: str, commit: str) -> Path:
    info = {"CFBundleShortVersionString": "0.1.0", "CFBundleVersion": build, "HejoBuildCommit": commit}
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("HEJO.app/Contents/Info.plist", plistlib.dumps(info))
        zf.writestr("HEJO.app/Contents/MacOS/HejoApp", build.encode())
    return path


def test_publish_script_self_test_passes(tmp_path):
    result = subprocess.run(["bash", str(SCRIPT), "--self-test"], capture_output=True, text=True, timeout=120,
                            env=_env(tmp_path / "unused"))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "publish-app.sh 자체 시험 통과" in result.stdout


@async_test
async def test_two_publishes_keep_one_archive_and_the_plugin_serves_the_newest(tmp_path):
    async with make_env(tmp_path / "h") as env:
        repo, commit = _same_commit(tmp_path, env.home)
        for build in ("202601010000", "202601020000"):
            archive = _fake_zip(tmp_path / f"{build}.zip", build, commit)
            result = subprocess.run(["bash", str(SCRIPT), "--home", str(env.home), "--allow-adhoc", "--source", str(repo),
                                     "--zip", str(archive)],
                                    capture_output=True, text=True, timeout=60, env=_publish_env(env.home, repo, archive))
            assert result.returncode == 0, result.stderr
            assert str(env.home) not in result.stdout + result.stderr
            assert [p.name for p in releases_dir(env.home).glob("*.zip")] == [f"HEJO-0.1.0-{build}.zip"]
            info = (await env.get("/app/release")).json()
            assert info["build"] == build
            r = await env.get("/app/release/archive", build=build)
            assert r.status_code == 200 and r.content == (tmp_path / f"{build}.zip").read_bytes()


@async_test
async def test_same_build_republished_with_force_gets_a_new_name_and_the_plugin_serves_it(tmp_path):
    build = "202601010000"
    async with make_env(tmp_path / "h") as env:
        repo, commit = _same_commit(tmp_path, env.home)
        first = _fake_zip(tmp_path / "first.zip", build, commit)
        second = tmp_path / "second.zip"
        with zipfile.ZipFile(second, "w") as zf:
            zf.writestr("HEJO.app/Contents/Info.plist",
                        plistlib.dumps({"CFBundleShortVersionString": "0.1.0", "CFBundleVersion": build, "HejoBuildCommit": commit}))
            zf.writestr("HEJO.app/Contents/MacOS/HejoApp", b"other bytes")

        def publish(path: Path, *extra: str) -> subprocess.CompletedProcess:
            return subprocess.run(["bash", str(SCRIPT), "--home", str(env.home), "--allow-adhoc", "--source", str(repo),
                                   "--zip", str(path), *extra],
                                  capture_output=True, text=True, timeout=60, env=_publish_env(env.home, repo, path))
        assert publish(first).returncode == 0
        refused = publish(second)
        assert refused.returncode == 4 and "다른 내용으로 이미 게시되어 있다" in refused.stderr
        assert (await env.get("/app/release/archive", build=build)).content == first.read_bytes()
        assert publish(second, "--force").returncode == 0
        sha8 = hashlib.sha256(second.read_bytes()).hexdigest()[:8]
        assert sorted(p.name for p in releases_dir(env.home).glob("*.zip")) == [f"HEJO-0.1.0-{build}-{sha8}.zip"]
        r = await env.get("/app/release/archive", build=build)
        assert r.status_code == 200 and r.content == second.read_bytes()


@pytest.mark.parametrize("damage", ["content", "size", "size_force", "size_type", "size_missing"])
@async_test
async def test_republishing_the_same_archive_repairs_a_damaged_file_on_the_server(tmp_path, damage):
    build = "202601010000"
    async with make_env(tmp_path / "h") as env:
        repo, commit = _same_commit(tmp_path, env.home)
        archive = _fake_zip(tmp_path / "a.zip", build, commit)
        good = archive.read_bytes()
        command = ["bash", str(SCRIPT), "--home", str(env.home), "--allow-adhoc", "--source", str(repo), "--zip", str(archive)]
        publish_env = _publish_env(env.home, repo, archive)
        subprocess.run(command, check=True, capture_output=True, timeout=60, env=publish_env)
        (served,) = releases_dir(env.home).glob("*.zip")
        if damage == "content":
            served.write_bytes(good[:-1] + bytes([good[-1] ^ 1]))  # 크기는 같고 내용만 다르다
        else:
            manifest = json.loads((served.parent / "latest.json").read_text())
            if damage == "size_missing":
                del manifest["size"]
            else:
                manifest["size"] = float(len(good)) if damage == "size_type" else len(good) + 1
            write_manifest(env.home, manifest)
            assert (await env.get("/app/release")).status_code == 404
            if damage == "size_force":
                command.append("--force")
        result = subprocess.run(command, capture_output=True, text=True, timeout=60, env=publish_env)
        assert result.returncode == 0, result.stderr
        r = await env.get("/app/release/archive", build=build)
        assert r.status_code == 200 and r.content == good


def test_publish_is_refused_when_the_install_did_not_finish(tmp_path):
    """게이트웨이를 다시 켜지 못한 설치는 설치 기록을 남기지 않는다(install.sh). 실행 기록이 맞아도 게시하지 않는다."""
    home = tmp_path / "h"
    repo, commit = _same_commit(tmp_path, home)
    (home / "plugins" / "hejo_app" / ".installed-commit").unlink()
    archive = _fake_zip(tmp_path / "a.zip", "202601010000", commit)
    result = subprocess.run(["bash", str(SCRIPT), "--home", str(home), "--allow-adhoc", "--source", str(repo), "--zip", str(archive)],
                            capture_output=True, text=True, timeout=60, env=_publish_env(home, repo, archive))
    assert result.returncode == 6 and "record-missing" in result.stderr
    assert not releases_dir(home).exists()


# -- 빌드 번호 규칙(release_rules.py, build-app.sh와 publish-app.sh가 함께 쓴다) ----------------------------------------
def _rules():
    spec = importlib.util.spec_from_file_location("release_rules", RULES)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.parametrize("value,ok", [
    ("202601010000", True), ("202402291159", True), ("209912312359", True), ("202412312359", True),
    ("0", False), ("1", False), ("20260101000", False), ("2026010100000", False), ("999999999999", False),
    ("202302010000", False), ("210001010000", False), ("202600010000", False), ("202613010000", False),
    ("202602300000", False), ("202502290000", False), ("202601320000", False), ("202601012400", False),
    ("202601010060", False), ("2026-1010000", False), (202601010000, False),
])
def test_build_number_rule(value, ok):
    assert (_rules().build_problem(value) is None) is ok


def test_future_build_rule_allows_ten_minutes_of_slack():
    rules = _rules()
    now = datetime.datetime(2026, 12, 31, 23, 55, tzinfo=datetime.timezone.utc)
    assert rules.future_problem("202701010005", now) is None
    assert rules.future_problem("202701010006", now) is not None
    assert rules.future_problem("202601010000", now) is None


def test_archive_name_rule():
    rules = _rules()
    for name in ("HEJO-0.1.0-202601010000.zip", "HEJO-0.1.0-202601010000-0123abcd.zip", "HEJO-1.0-rc1-202601010000.zip"):
        assert rules.is_archive_name(name), name
    for name in ("notes.zip", "HEJO-0.1.0-1.zip", "HEJO-0.1.0-202601010000.zip.tmp", "HEJO-0.1.0-202601010000-0123ABCD.zip",
                 "x/HEJO-0.1.0-202601010000.zip", ".publish-zip-0123456789ab.tmp", "HEJO--202601010000.zip"):
        assert not rules.is_archive_name(name), name


def _fake_source(root: Path) -> Path:
    package = root / "apps" / "macos" / "HejoApp"
    package.mkdir(parents=True)
    (package / "Package.swift").write_text("// swift build가 돌면 안 되는 가짜 패키지\n")
    return root


@pytest.mark.parametrize("value", ["999999999999", "202602300000", "12", "abc"])
def test_build_app_refuses_an_invalid_hejo_build_before_building(tmp_path, value):
    source = _fake_source(tmp_path / "src")
    env = dict(os.environ, HEJO_BUILD=value)
    result = subprocess.run(["bash", str(BUILD_SCRIPT), "--source", str(source), "--out", str(tmp_path / "out")],
                            capture_output=True, text=True, timeout=60, env=env)
    assert result.returncode == 1 and "HEJO_BUILD가 올바르지 않다" in result.stderr
    assert "release 빌드" not in result.stdout


@pytest.mark.skipif(shutil.which("git") is None, reason="git 필요")
def test_build_app_refuses_a_commit_time_outside_the_rule(tmp_path):
    source = _fake_source(tmp_path / "src")
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="user@example.com", GIT_COMMITTER_NAME="t",
               GIT_COMMITTER_EMAIL="user@example.com", GIT_COMMITTER_DATE="2001-01-01T00:00:00Z", GIT_AUTHOR_DATE="2001-01-01T00:00:00Z",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    env.pop("HEJO_BUILD", None)
    for cmd in (["init", "-q"], ["add", "."], ["commit", "-q", "-m", "x"]):
        subprocess.run(["git", "-C", str(source), *cmd], check=True, env=env, capture_output=True)
    result = subprocess.run(["bash", str(BUILD_SCRIPT), "--source", str(source), "--out", str(tmp_path / "out")],
                            capture_output=True, text=True, timeout=60, env=env)
    assert result.returncode == 1 and "커밋 시각으로 만든 빌드 번호가 올바르지 않다" in result.stderr
    assert "release 빌드" not in result.stdout
