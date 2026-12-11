"""게시 스크립트 `scripts/package/publish-app.sh`(계약 10절 릴리스 폴더): 자체 시험이 통과하고, 두 번 게시하면 압축 파일이 하나만
남으며 플러그인이 재시작 없이 그 릴리스를 내준다. 모든 게시는 임시 `HERMES_HOME`에만 한다(swift 빌드 없음, `--zip`)."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import zipfile
from pathlib import Path

import pytest

from app_release_util import releases_dir
from harness import REPO_ROOT, async_test, make_env

SCRIPT = REPO_ROOT / "scripts" / "package" / "publish-app.sh"

pytestmark = pytest.mark.skipif(shutil.which("bash") is None or shutil.which("python3") is None, reason="bash·python3 필요")


def _env(home: Path) -> dict[str, str]:
    env = dict(os.environ)
    env["HERMES_HOME"] = str(home)
    return env


def _fake_zip(path: Path, build: str, commit: str = "a1b2c3d") -> Path:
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
        for build in ("202601010000", "202601020000"):
            result = subprocess.run(["bash", str(SCRIPT), "--home", str(env.home), "--zip", str(_fake_zip(tmp_path / f"{build}.zip", build))],
                                    capture_output=True, text=True, timeout=60, env=_env(env.home))
            assert result.returncode == 0, result.stderr
            assert str(env.home) not in result.stdout + result.stderr
            assert [p.name for p in releases_dir(env.home).glob("*.zip")] == [f"HEJO-0.1.0-{build}.zip"]
            info = (await env.get("/app/release")).json()
            assert info["build"] == build
            r = await env.get("/app/release/archive", build=build)
            assert r.status_code == 200 and r.content == (tmp_path / f"{build}.zip").read_bytes()
