"""실행 기록(handoff 7.2): 플러그인 API가 마운트될 때 `$HERMES_HOME/hejo_app/running.json`에 이 프로세스가 올린 커밋을 적는다.

모양은 정확히 `commit`(40자리 소문자 16진수 또는 null)·`pid`·`started_at`(UTC ISO 8601) 세 키, 권한 600, 원자적 교체.
어떤 실패도 예외로 새지 않고 경로·값 없는 경고 한 줄만 남긴다. 임시 HERMES_HOME만 쓴다.
"""

from __future__ import annotations

import json
import logging
import os
import shutil
import stat
import sys
from datetime import datetime, timezone
from pathlib import Path

import pytest
from fastapi import FastAPI

from harness import PLUGIN_ROOT, load_dashboard_plugin
from hejo_app import running_record
from hejo_app.running_record import write_running_record

COMMIT = "0123456789abcdef0123456789abcdef01234567"
IGNORE = shutil.ignore_patterns(".venv", "__pycache__", ".pytest_cache", "tests", "uv.lock")


def _plugin_root(tmp_path: Path, content: str | bytes | None) -> Path:
    root = tmp_path / "plugin_root"
    root.mkdir(exist_ok=True)
    if content is not None:
        target = root / ".installed-commit"
        if isinstance(content, bytes):
            target.write_bytes(content)
        else:
            target.write_text(content, encoding="utf-8")
    return root


def _read(hermes_home: Path) -> dict:
    return json.loads((hermes_home / "hejo_app" / "running.json").read_text(encoding="utf-8"))


def test_record_uses_installed_commit_and_has_exactly_three_keys(tmp_path, hermes_home):
    path = write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT + "\n"))
    assert path == hermes_home / "hejo_app" / "running.json"
    record = _read(hermes_home)
    assert set(record) == {"commit", "pid", "started_at"}
    assert record["commit"] == COMMIT
    assert record["pid"] == os.getpid() and isinstance(record["pid"], int)
    started = datetime.fromisoformat(record["started_at"].replace("Z", "+00:00"))
    assert started.utcoffset() is not None and started.utcoffset().total_seconds() == 0
    assert abs((datetime.now(timezone.utc) - started).total_seconds()) < 120


def test_only_first_line_of_installed_commit_counts(tmp_path, hermes_home):
    write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT + "\nextra line\n"))
    assert _read(hermes_home)["commit"] == COMMIT


@pytest.mark.parametrize(
    "content",
    [
        None,  # 설치 기록 없음(개발용 복사 설치)
        "0123456\n",  # 짧은 해시
        COMMIT.upper() + "\n",  # 대문자
        "",  # 빈 파일
        "\n" + COMMIT + "\n",  # 첫 줄이 비어 있음
        COMMIT + "0\n",  # 41자리
        "g" * 40 + "\n",  # 16진수 아님
        b"\xff\xfe" + COMMIT.encode() + b"\n",  # UTF-8 아님
    ],
    ids=["missing", "short", "upper", "empty", "blank-first-line", "too-long", "not-hex", "not-utf8"],
)
def test_missing_or_malformed_installed_commit_gives_null(tmp_path, hermes_home, content):
    write_running_record(hermes_home, _plugin_root(tmp_path, content))
    record = _read(hermes_home)
    assert record["commit"] is None
    assert set(record) == {"commit", "pid", "started_at"}


def test_installed_commit_that_is_a_folder_gives_null(tmp_path, hermes_home):
    root = _plugin_root(tmp_path, None)
    (root / ".installed-commit").mkdir()
    write_running_record(hermes_home, root)
    assert _read(hermes_home)["commit"] is None


def test_record_file_mode_is_600(tmp_path, hermes_home):
    path = write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT))
    assert stat.S_IMODE(path.stat().st_mode) == 0o600


def test_rewrite_replaces_record_and_leaves_no_temp_file(tmp_path, hermes_home):
    root = _plugin_root(tmp_path, None)
    write_running_record(hermes_home, root)
    assert _read(hermes_home)["commit"] is None
    (root / ".installed-commit").write_text(COMMIT + "\n", encoding="utf-8")
    path = write_running_record(hermes_home, root)
    assert _read(hermes_home)["commit"] == COMMIT
    assert sorted(p.name for p in path.parent.iterdir()) == ["running.json"]
    assert stat.S_IMODE(path.stat().st_mode) == 0o600


def test_existing_db_folder_is_reused(tmp_path, hermes_home):
    folder = hermes_home / "hejo_app"
    folder.mkdir()
    (folder / "hejo.db").write_bytes(b"db")
    write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT))
    assert (folder / "hejo.db").read_bytes() == b"db"
    assert sorted(p.name for p in folder.iterdir()) == ["hejo.db", "running.json"]


def test_symlinked_record_is_replaced_without_touching_link_target(tmp_path, hermes_home):
    outside = tmp_path / "outside.json"
    outside.write_text("keep", encoding="utf-8")
    folder = hermes_home / "hejo_app"
    folder.mkdir()
    (folder / "running.json").symlink_to(outside)
    path = write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT))
    assert outside.read_text(encoding="utf-8") == "keep"
    assert not path.is_symlink() and path.is_file()
    assert _read(hermes_home)["commit"] == COMMIT


def test_unknown_home_does_not_raise_and_warns_without_values(tmp_path, hermes_home, monkeypatch, caplog):
    monkeypatch.delenv("HERMES_HOME", raising=False)
    from hejo_app import adapter

    def _unknown():
        raise adapter.HermesUnavailable("HERMES_HOME을 알 수 없습니다.")

    monkeypatch.setattr(adapter, "process_hermes_home", _unknown)
    with caplog.at_level(logging.WARNING, logger="hejo_app"):
        assert write_running_record(plugin_root=_plugin_root(tmp_path, COMMIT)) is None
    assert not (hermes_home / "hejo_app").exists()
    warnings = [r for r in caplog.records if r.name == "hejo_app" and r.levelno == logging.WARNING]
    assert len(warnings) == 1
    message = warnings[0].getMessage()
    assert "HermesUnavailable" in message and str(tmp_path) not in message and COMMIT not in message


def test_missing_environment_variable_without_hermes_does_not_raise(tmp_path, hermes_home, monkeypatch, caplog):
    """Hermes 밖(시험 환경)에서 `HERMES_HOME`이 없으면 기본 홈 찾기가 실패한다. 예외가 새지 않고 아무것도 쓰지 않는다."""
    import importlib.util

    if importlib.util.find_spec("hermes_constants") is not None:
        pytest.skip("시험 환경에 Hermes가 있다(환경 변수 없음 경로를 흉내 낼 수 없다)")
    monkeypatch.delenv("HERMES_HOME", raising=False)
    with caplog.at_level(logging.WARNING, logger="hejo_app"):
        assert write_running_record(plugin_root=_plugin_root(tmp_path, COMMIT)) is None
    messages = [r.getMessage() for r in caplog.records if r.name == "hejo_app" and r.levelno == logging.WARNING]
    assert messages == ["실행 기록을 쓰지 못했습니다: HermesUnavailable"]
    assert not (hermes_home / "hejo_app").exists()


def test_default_home_comes_from_process_hermes_home(tmp_path, hermes_home):
    path = write_running_record(plugin_root=_plugin_root(tmp_path, COMMIT))
    assert path == hermes_home / "hejo_app" / "running.json"
    assert _read(hermes_home)["commit"] == COMMIT


def test_unwritable_folder_does_not_raise(tmp_path, hermes_home, caplog):
    folder = hermes_home / "hejo_app"
    folder.mkdir()
    folder.chmod(0o500)
    try:
        if os.access(folder, os.W_OK):
            pytest.skip("이 계정은 읽기 전용 폴더에도 쓸 수 있다")
        with caplog.at_level(logging.WARNING, logger="hejo_app"):
            assert write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT)) is None
        assert list(folder.iterdir()) == []
        messages = [r.getMessage() for r in caplog.records if r.name == "hejo_app"]
        assert messages and all(str(tmp_path) not in m for m in messages)
    finally:
        folder.chmod(0o700)


def test_home_folder_that_is_a_file_does_not_raise(tmp_path, hermes_home):
    (hermes_home / "hejo_app").write_text("not a folder", encoding="utf-8")
    assert write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT)) is None
    assert (hermes_home / "hejo_app").read_text(encoding="utf-8") == "not a folder"


def test_write_failure_after_temp_file_cleans_up(tmp_path, hermes_home, monkeypatch):
    def _fail(*_args, **_kwargs):
        raise OSError("replace failed")

    monkeypatch.setattr(running_record.os, "replace", _fail)
    assert write_running_record(hermes_home, _plugin_root(tmp_path, COMMIT)) is None
    assert list((hermes_home / "hejo_app").iterdir()) == []


def test_loading_dashboard_plugin_api_writes_record_into_temp_home(tmp_path, hermes_home, monkeypatch):
    """로더 흉내(기존 `load_dashboard_plugin`)로 설치 사본의 `dashboard/plugin_api.py`를 읽으면 임시 홈에 그 사본의 커밋이 적힌다."""
    installed = hermes_home / "plugins" / "hejo_app"
    shutil.copytree(PLUGIN_ROOT, installed, ignore=IGNORE)
    (installed / ".installed-commit").write_text(COMMIT + "\n", encoding="utf-8")
    monkeypatch.setattr(sys, "path", list(sys.path))  # 사본 루트가 sys.path에 남지 않게 시험 뒤 되돌린다
    monkeypatch.delitem(sys.modules, "hermes_dashboard_plugin_hejo_app", raising=False)
    app = FastAPI()
    assert load_dashboard_plugin(installed, app) == "hejo_app"
    sys.modules.pop("hermes_dashboard_plugin_hejo_app", None)
    record = _read(hermes_home)
    assert record["commit"] == COMMIT and record["pid"] == os.getpid()
    path = hermes_home / "hejo_app" / "running.json"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600


def test_loading_repo_plugin_api_without_install_record_writes_null(hermes_home, monkeypatch):
    monkeypatch.setattr(sys, "path", list(sys.path))
    monkeypatch.delitem(sys.modules, "hermes_dashboard_plugin_hejo_app", raising=False)
    if (PLUGIN_ROOT / ".installed-commit").exists():
        pytest.skip("저장소 플러그인 폴더에 설치 기록이 있다")
    load_dashboard_plugin(PLUGIN_ROOT, FastAPI())
    sys.modules.pop("hermes_dashboard_plugin_hejo_app", None)
    assert _read(hermes_home)["commit"] is None
