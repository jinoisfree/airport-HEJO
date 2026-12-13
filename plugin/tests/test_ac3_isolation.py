"""AC3: 플러그인 id는 기존 `hejo`·`conduit_push`와 겹치지 않는 `hejo_app`이고, 모든 시험은 임시 HERMES_HOME에서만 돌며
실제 `~/.hermes`를 읽거나 쓰지 않는다(접근 시 실패하는 방어 시험 포함)."""

from __future__ import annotations

import json
import os
import sqlite3
import sys
from pathlib import Path

import pytest

import home_guard
from harness import PLUGIN_ROOT, async_test, make_env
from hejo_app.runtime import db_path_for


# -- 방어가 실제로 작동함 ------------------------------------------------------------------------------------------
def test_guard_blocks_open_of_real_hermes_home():
    target = home_guard.REAL_HOME / ".hermes" / "config.yaml"
    with home_guard.expecting_violation():
        with pytest.raises(home_guard.RealHermesAccess):
            open(target)
        assert home_guard.violations, "접근이 기록돼야 한다"


def test_guard_blocks_stat_listdir_scandir_and_sqlite_of_real_hermes_home():
    root = home_guard.REAL_HOME / ".hermes"
    with home_guard.expecting_violation():
        with pytest.raises(home_guard.RealHermesAccess):
            os.stat(root)
        with pytest.raises(home_guard.RealHermesAccess):
            os.lstat(root / "state.db")
        with pytest.raises(home_guard.RealHermesAccess):
            os.listdir(root)
        with pytest.raises(home_guard.RealHermesAccess):
            os.scandir(root)
        with pytest.raises(home_guard.RealHermesAccess):
            sqlite3.connect(str(root / "state.db"))
        with pytest.raises(home_guard.RealHermesAccess):
            Path(root / "plugins").exists()  # pathlib도 os.stat를 거친다
        with pytest.raises(home_guard.RealHermesAccess):
            os.makedirs(root / "plugins" / "x")  # 쓰기 계열


def test_guard_blocks_even_through_dotdot_and_symlink_spelling(tmp_path):
    sneaky = home_guard.REAL_HOME / "x" / ".." / ".hermes" / "config.yaml"
    link = tmp_path / "link"
    link.symlink_to(home_guard.REAL_HOME / ".hermes")
    with home_guard.expecting_violation():
        with pytest.raises(home_guard.RealHermesAccess):
            open(sneaky)
        with pytest.raises(home_guard.RealHermesAccess):
            os.listdir(link)


def test_guard_lets_temp_paths_through(tmp_path, hermes_home):
    (tmp_path / "ok.txt").write_text("ok")
    assert (tmp_path / "ok.txt").read_text() == "ok"
    assert os.listdir(hermes_home) == []
    conn = sqlite3.connect(str(tmp_path / "x.db"))
    conn.execute("select 1")
    conn.close()
    assert not home_guard.violations


def test_real_home_comes_from_passwd_not_environment(monkeypatch):
    """시험이 HOME을 임시 폴더로 돌려도 방어 대상은 `pwd`의 실제 홈이다."""
    assert os.environ["HOME"] != str(home_guard.REAL_HOME)
    assert Path.home() != home_guard.REAL_HOME
    assert any(root.endswith(".hermes") for root in home_guard.FORBIDDEN_ROOTS)


def test_home_and_hermes_home_are_temporary(hermes_home, tmp_path):
    assert Path(os.environ["HERMES_HOME"]) == hermes_home
    assert str(hermes_home).startswith(str(tmp_path))
    assert not str(hermes_home).startswith(str(home_guard.REAL_HOME / ".hermes"))
    assert Path(os.environ["HOME"]).is_relative_to(tmp_path)


# -- 플러그인 id --------------------------------------------------------------------------------------------------
def test_plugin_id_is_hejo_app_and_differs_from_existing_plugins():
    manifest = json.loads((PLUGIN_ROOT / "dashboard" / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["name"] == "hejo_app"
    assert manifest["name"] not in {"hejo", "conduit_push"}
    plugin_yaml = (PLUGIN_ROOT / "plugin.yaml").read_text(encoding="utf-8")
    assert plugin_yaml.splitlines()[0] == "name: hejo_app"
    import hejo_app

    assert hejo_app.PLUGIN_ID == "hejo_app"


@async_test
async def test_health_reports_plugin_id_and_mount_prefix(hermes_home):
    async with make_env(hermes_home) as env:
        body = await env.ok(await env.get("/health"))
        assert body["plugin"] == "hejo_app"
        # 기존 플러그인 경로는 이 라우터에 없다
        assert (await env.request("GET", "/api/plugins/hejo/health")).status_code == 404
        assert (await env.request("GET", "/api/plugins/conduit_push/health")).status_code == 404


# -- DB는 임시 HERMES_HOME 아래에만 --------------------------------------------------------------------------------------
@async_test
async def test_database_is_created_only_under_the_temporary_hermes_home(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.get("/health"))
    db = db_path_for(hermes_home)
    assert db == hermes_home / "hejo_app" / "hejo.db" and db.exists()
    assert not db.is_relative_to(home_guard.REAL_HOME / ".hermes")


def test_hermes_modules_are_not_imported_by_the_plugin():
    """실제 Hermes를 import하지 않는다(어댑터도 import 시점에는 Hermes가 필요 없다)."""
    import hejo_app.adapter  # noqa: F401
    import hejo_app.api  # noqa: F401
    import hejo_app.customer_reader  # noqa: F401
    import hejo_app.hermes_admin  # noqa: F401
    import hejo_app.hermes_gateway  # noqa: F401

    roots = {"hermes_cli", "tui_gateway", "hermes_constants", "agent", "hermes", "persistence", "persistence_assembly", "tools", "gateway"}
    loaded = [m for m in sys.modules if m.split(".")[0] in roots]
    assert loaded == []
