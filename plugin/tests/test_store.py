"""계약 10절 저장 관계와 1.3절 DB 위치: `$HERMES_HOME/hejo_app/hejo.db`(시작 프로필 기준 고정), 스키마 버전 표, 이행 안전."""

from __future__ import annotations

import os
import sqlite3

import pytest

from harness import TestClock, async_test, make_env, new_topic, send
from hejo_app.runtime import build_runtime, db_path_for
from hejo_app.store import SCHEMA_VERSION, Store, StoreError
from fake_hermes import FakeHermes


def test_schema_has_contract_tables_and_columns(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    tables = {r["name"] for r in store.all("SELECT name FROM sqlite_master WHERE type='table'")}
    assert {"schema_version", "meta", "projects", "project_members", "topics", "topic_sessions", "messages", "deliveries",
            "pending", "topic_grants", "agent_settings", "events", "topic_departures",
            "attachments", "message_activities", "client_messages"} <= tables

    def columns(table: str) -> set[str]:
        return {r["name"] for r in store.all(f"PRAGMA table_info({table})")}

    # 계약 10절의 `*` 표: 이름이 확정된 컬럼
    assert {"id", "topic_id", "profile", "hermes_session_id", "last_seen_seq", "created_at"} <= columns("topic_sessions")
    assert {"id", "topic_id", "seq", "author_kind", "author_profile", "delivery_id", "text", "state", "error_code",
            "error_message", "created_at", "completed_at"} <= columns("messages")
    assert {"id", "message_id", "recipient_profile", "topic_session", "state", "reply_message_id", "error_code",
            "error_message", "created_at", "started_at", "finished_at"} <= columns("deliveries")
    assert columns("schema_version") == {"version", "applied_at"}
    assert store.schema_version == SCHEMA_VERSION == 4
    assert store.scalar("SELECT value FROM meta WHERE key='db_epoch'") == store.epoch


def test_agent_grants_table_is_added_to_an_existing_version_4_database(tmp_path):
    path = tmp_path / "hejo.db"
    old = Store(path, TestClock())
    old.run("DROP TABLE agent_grants")  # 이 표가 없던 판의 DB
    old.run("INSERT INTO hired_profiles(name, display_name, role, created_at) VALUES ('mira', 'Mira', 'writer', 't')")
    old.close()
    store = Store(path, TestClock())
    assert [r["name"] for r in store.all("PRAGMA table_info(agent_grants)")] == ["id", "profile", "server", "tool", "created_at"]
    assert store.schema_version == 4 and store.scalar("SELECT COUNT(*) FROM hired_profiles") == 1
    store.run("INSERT INTO agent_grants VALUES ('g1', 'mira', 's', 't', 'x')")
    with pytest.raises(sqlite3.IntegrityError):  # (직원, 서버, 도구) 유일
        store.run("INSERT INTO agent_grants VALUES ('g2', 'mira', 's', 't', 'x')")


def test_unique_constraints_protect_one_session_per_topic_and_agent(tmp_path):
    store = Store(tmp_path / "x" / "hejo.db", TestClock())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
    store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t', 'p', 1, 'x', 't', 't')")
    store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES ('s1', 't', 'mira', 't')")
    with pytest.raises(sqlite3.IntegrityError):
        store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES ('s2', 't', 'mira', 't')")
    with pytest.raises(sqlite3.IntegrityError):  # (프로젝트, 편명) 유일
        store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t2', 'p', 1, 'y', 't', 't')")


def test_epoch_is_stable_across_reopen_and_differs_between_databases(tmp_path):
    clock = TestClock()
    first = Store(tmp_path / "a" / "hejo.db", clock)
    epoch = first.epoch
    first.close()
    assert Store(tmp_path / "a" / "hejo.db", clock).epoch == epoch
    assert Store(tmp_path / "b" / "hejo.db", clock).epoch != epoch


def test_database_newer_than_code_is_refused_and_left_untouched(tmp_path):
    path = tmp_path / "hejo.db"
    Store(path, TestClock()).close()
    raw = sqlite3.connect(path)
    raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (99, 'x')")
    raw.commit()
    raw.close()
    before = {r[0] for r in sqlite3.connect(path).execute("SELECT version FROM schema_version")}
    with pytest.raises(StoreError, match="새롭"):
        Store(path, TestClock())
    after = {r[0] for r in sqlite3.connect(path).execute("SELECT version FROM schema_version")}
    assert before == after == {1, 2, 3, 4, 99}  # 조용한 초기화 금지


def test_failed_migration_rolls_back_and_raises(tmp_path, monkeypatch):
    import hejo_app.store as store_mod

    monkeypatch.setattr(store_mod, "MIGRATIONS", [(1, "CREATE TABLE schema_version (version INTEGER, applied_at TEXT); CREATE TABLE broken (")])
    with pytest.raises(StoreError, match="이행 실패"):
        Store(tmp_path / "m.db", TestClock())


def test_transaction_rolls_back_everything_on_error(tmp_path):
    store = Store(tmp_path / "t.db", TestClock())
    with pytest.raises(RuntimeError):
        with store.txn():
            store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
            raise RuntimeError("중간 실패")
    assert store.scalar("SELECT COUNT(*) FROM projects") == 0
    with store.txn():  # 중첩은 바깥에 합쳐진다
        with store.txn():
            store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
    assert store.scalar("SELECT COUNT(*) FROM projects") == 1


def test_unopenable_database_raises_store_error(tmp_path):
    (tmp_path / "hejo_app").write_text("파일")  # 디렉터리가 있어야 할 자리
    with pytest.raises(StoreError):
        Store(tmp_path / "hejo_app" / "hejo.db", TestClock())


@async_test
async def test_database_location_is_pinned_to_start_profile_home_not_request_scope(hermes_home, tmp_path, monkeypatch):
    """Hermes는 요청마다 `?profile=`로 HERMES_HOME을 바꿀 수 있다. DB는 프로세스 시작 시점의 홈에 고정된다(계약 1.3절)."""
    async with make_env(hermes_home) as env:
        project = await env.ok(await env.post("/projects", {"name": "고정"}), 201)
        other = tmp_path / "profile_scoped_home"
        other.mkdir()
        monkeypatch.setenv("HERMES_HOME", str(other))  # 요청 범위의 홈이 바뀐 것을 흉내 낸다
        got = await env.ok(await env.get(f"/projects/{project['id']}", profile="atlas"))
        assert got["name"] == "고정"
        assert os.listdir(other) == []  # 다른 홈에는 아무것도 만들지 않았다
    assert db_path_for(hermes_home).exists()


@async_test
async def test_reopening_the_store_returns_the_same_data(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, lead="mira")
        await send(env, tid, "안녕", ["mira"])
        await env.idle()
        before = await env.ok(await env.get(f"/topics/{tid}/messages"))
        project_before = await env.ok(await env.get(f"/projects/{pid}"))
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())  # 저장소를 새로 연다
    from hejo_app.views import Views

    views = Views(runtime.store)
    rows = runtime.store.all("SELECT * FROM messages WHERE topic_id = ? ORDER BY seq", (tid,))
    assert [views.message(r) for r in rows] == before["items"]
    assert views.project_by_id(pid)["lead_profile"] == project_before["lead_profile"] == "mira"
