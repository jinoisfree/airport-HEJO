"""10단계 스키마 3(계약 10절): 2→3 데이터 보존 이행, 새 DB 직접 3, 새 열·UNIQUE, 이행 뒤 모든 기존 행의 새 필드 기본값."""

from __future__ import annotations

import sqlite3

import pytest

import hejo_app.store as store_mod
from harness import TestClock, async_test, make_env
from hejo_app.runtime import db_path_for
from hejo_app.store import Store
from hejo_app.views import Views
from fake_hermes import FakeHermes


def _make_v2_database(path) -> None:
    """버전 2 스키마(그때의 SQL 그대로: 1 + 2)로 DB를 만들고 대표 데이터를 넣는다."""
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = sqlite3.connect(path)
    for sql in (store_mod._SCHEMA_V1, store_mod._SCHEMA_V2):
        for statement in [s.strip() for s in sql.split(";") if s.strip()]:
            raw.execute(statement)
    raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (1, 't')")
    raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (2, 't')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'beef0002')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '4')")
    raw.execute("INSERT INTO projects(id, name, lead_profile, next_flight_no, workspace_path, created_at, updated_at) "
                "VALUES ('proj_v2', '2판 프로젝트', 'mira', 3, '/tmp/ws', 't', 't')")
    raw.execute("INSERT INTO project_members(project_id, profile, display_name, role, joined_at) VALUES ('proj_v2', 'mira', 'Mira', 'writer', 't')")
    raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('topic_v2', 'proj_v2', 2, '2판 주제', 't', 't')")
    raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, created_at) VALUES ('tsess_v2', 'topic_v2', 'mira', 'hs_v2', 't')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, completed_at) "
                "VALUES ('msg_v2_1', 'topic_v2', 1, 'user', '질문', 'completed', '[\"mira\"]', '2026-01-01T00:00:01Z', '2026-01-01T00:00:01Z')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, completed_at, completed_ord) "
                "VALUES ('msg_v2_2', 'topic_v2', 2, 'agent', 'mira', 'dlv_v2', '답', 'completed', '2026-01-01T00:00:02Z', '2026-01-01T00:00:03Z', 4)")
    raw.execute("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, created_at, finished_at, finished_ord) "
                "VALUES ('dlv_v2', 'msg_v2_1', 'topic_v2', 'proj_v2', 'mira', 'tsess_v2', 'done', 'msg_v2_2', 't', 't', 4)")
    raw.execute("INSERT INTO events(seq, type, data, created_at) VALUES (7, 'agent.status', '{}', 't')")
    raw.commit()
    raw.close()


def _columns(store: Store, table: str) -> set[str]:
    return {r["name"] for r in store.all(f"PRAGMA table_info({table})")}


def test_schema_2_database_is_upgraded_to_3_preserving_data(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    _make_v2_database(path)
    store = Store(path, TestClock())
    assert store_mod.SCHEMA_VERSION == 4 and store.schema_version == 4
    assert sorted(r["version"] for r in store.all("SELECT version FROM schema_version")) == [1, 2, 3, 4]
    assert store.epoch == "beef0002"  # db_epoch는 바뀌지 않는다
    assert store.scalar("SELECT value FROM meta WHERE key = 'ord'") == "4"
    assert {"customer_channel", "customer_connected_at"} <= _columns(store, "projects")  # 2→3 경로도 최종적으로 연결 시각 열을 가진다
    assert {"origin", "origin_session_id"} <= _columns(store, "topics")
    assert {"card", "hermes_message_uid"} <= _columns(store, "messages")
    assert store.scalar("SELECT customer_connected_at FROM projects WHERE id = 'proj_v2'") is None  # 연결 없는 행은 NULL

    # 기존 데이터가 그대로다
    assert store.scalar("SELECT name FROM projects WHERE id = 'proj_v2'") == "2판 프로젝트"
    assert store.scalar("SELECT workspace_path FROM projects WHERE id = 'proj_v2'") == "/tmp/ws"
    assert store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE id = 'tsess_v2'") == "hs_v2"
    assert [(r["id"], r["text"]) for r in store.all("SELECT * FROM messages ORDER BY seq")] == [("msg_v2_1", "질문"), ("msg_v2_2", "답")]
    assert store.scalar("SELECT state FROM deliveries WHERE id = 'dlv_v2'") == "done"
    assert store.scalar("SELECT COUNT(*) FROM events") == 1

    # 이행 뒤 모든 기존 행의 새 필드: 연결 없음·출처 없음·카드 없음
    views = Views(store)
    assert views.project(store.one("SELECT * FROM projects WHERE id = 'proj_v2'"))["customer_channel"] is None
    assert views.topic(store.one("SELECT * FROM topics WHERE id = 'topic_v2'"))["origin"] is None
    assert [views.message_by_id(m)["card"] for m in ("msg_v2_1", "msg_v2_2")] == [None, None]
    assert store.scalar("SELECT COUNT(*) FROM messages WHERE hermes_message_uid IS NOT NULL") == 0
    store.close()

    reopened = Store(path, TestClock())  # 다시 열어도 한 번만 올라간다
    assert sorted(r["version"] for r in reopened.all("SELECT version FROM schema_version")) == [1, 2, 3, 4]
    assert reopened.epoch == "beef0002"
    reopened.close()


def test_new_database_is_created_directly_at_schema_3(tmp_path):
    store = Store(tmp_path / "new" / "hejo.db", TestClock())
    assert store.schema_version == 4
    assert {"customer_channel", "customer_connected_at"} <= _columns(store, "projects")  # 새 DB는 열을 처음부터 가진다
    assert [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")] == [1, 2, 3, 4]
    assert {"origin", "origin_session_id"} <= _columns(store, "topics")
    assert {"card", "hermes_message_uid"} <= _columns(store, "messages")
    store.close()


def test_new_columns_enforce_the_contract_unique_constraints(tmp_path):
    store = Store(tmp_path / "u" / "hejo.db", TestClock())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
    ins = "INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at, origin, origin_session_id) VALUES (?, 'p', ?, 'x', 't', 't', ?, ?)"
    store.run(ins, ("t1", 1, None, None))
    store.run(ins, ("t2", 2, None, None))  # origin_session_id의 NULL은 여럿 허용
    store.run(ins, ("t3", 3, '{"kind":"customer"}', "instagram_s1"))
    with pytest.raises(sqlite3.IntegrityError):  # 같은 Hermes 세션에 주제는 하나뿐
        store.run(ins, ("t4", 4, '{"kind":"customer"}', "instagram_s1"))
    msg = ("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at, hermes_message_uid) "
           "VALUES (?, ?, ?, 'agent', '', 'completed', 't', ?)")
    store.run(msg, ("m1", "t1", 1, None))
    store.run(msg, ("m2", "t1", 2, None))  # NULL은 여럿 허용
    store.run(msg, ("m3", "t1", 3, "uid-1"))
    with pytest.raises(sqlite3.IntegrityError):  # 같은 주제의 같은 message_uid는 한 번만
        store.run(msg, ("m4", "t1", 4, "uid-1"))
    store.run(msg, ("m5", "t2", 1, "uid-1"))  # 다른 주제는 같은 uid를 가질 수 있다
    store.close()


@async_test
async def test_upgraded_v2_database_serves_through_the_api_and_accepts_a_new_customer_channel(hermes_home):
    _make_v2_database(db_path_for(hermes_home))
    async with make_env(hermes_home, fake=FakeHermes.with_team()) as env:
        health = await env.ok(await env.get("/health"))
        assert health["schema_version"] == 4 and health["db_epoch"] == "beef0002"
        project = await env.ok(await env.get("/projects/proj_v2"))
        assert project["customer_channel"] is None
        topic = await env.ok(await env.get("/topics/topic_v2"))
        assert topic["origin"] is None
        page = await env.ok(await env.get("/topics/topic_v2/messages"))
        assert [m["card"] for m in page["items"]] == [None, None]
        assert (await env.put("/projects/proj_v2/customer-channel", {"profile": "mira", "sources": ["instagram"]})).status_code == 200


# -- 10단계 보완 1: 스키마 3 안의 열 추가(`projects.customer_connected_at`, 번호는 3 그대로) ----------------------------------------
def _make_v3_database_without_connected_at(path) -> None:
    """보완 1 이전에 만들어진 스키마 3 DB(열 없음): 버전 3 SQL에서 `customer_connected_at` 열 추가만 뺀 모양. 연결 있는 프로젝트와 없는 프로젝트."""
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = sqlite3.connect(path)
    legacy_v3 = ";".join(st for st in store_mod._SCHEMA_V3.split(";") if "customer_connected_at" not in st)
    assert legacy_v3.count("ALTER TABLE") == 5 and "topics_origin_session_id" in legacy_v3
    for sql in (store_mod._SCHEMA_V1, store_mod._SCHEMA_V2, legacy_v3):
        for statement in [s.strip() for s in sql.split(";") if s.strip()]:
            raw.execute(statement)
    for version in (1, 2, 3):
        raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (?, 't')", (version,))
    raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'beef0003')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '9')")
    raw.execute("INSERT INTO projects(id, name, next_flight_no, workspace_path, customer_channel, created_at, updated_at) "
                "VALUES ('proj_conn', '연결 있음', 2, '/tmp/ws1', '{\"profile\": \"mira\", \"sources\": [\"instagram\"]}', 't', 't')")
    raw.execute("INSERT INTO projects(id, name, next_flight_no, workspace_path, created_at, updated_at) VALUES ('proj_none', '연결 없음', 1, '/tmp/ws2', 't', 't')")
    raw.commit()
    raw.close()


def test_schema_3_database_without_the_column_gets_it_and_connected_projects_are_filled_with_the_migration_time(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    _make_v3_database_without_connected_at(path)
    store = Store(path, TestClock("2026-03-04T05:06:07+00:00"))
    assert "customer_connected_at" in _columns(store, "projects")
    assert store.scalar("SELECT customer_connected_at FROM projects WHERE id = 'proj_conn'") == "2026-03-04T05:06:07Z"  # 이행 시각
    assert store.scalar("SELECT customer_connected_at FROM projects WHERE id = 'proj_none'") is None  # 연결이 없으면 NULL
    # 번호·표·메타는 그대로이고 데이터가 보존된다
    assert store.schema_version == 4 and [r["version"] for r in store.all("SELECT version FROM schema_version ORDER BY version")] == [1, 2, 3, 4]
    assert store.epoch == "beef0003" and store.scalar("SELECT value FROM meta WHERE key = 'ord'") == "9"
    assert store.scalar("SELECT customer_channel FROM projects WHERE id = 'proj_conn'") == '{"profile": "mira", "sources": ["instagram"]}'
    assert store.scalar("SELECT workspace_path FROM projects WHERE id = 'proj_conn'") == "/tmp/ws1"
    channel = Views(store).project(store.one("SELECT * FROM projects WHERE id = 'proj_conn'"))["customer_channel"]
    assert channel == {"profile": "mira", "sources": ["instagram"], "connected_at": "2026-03-04T05:06:07Z"}
    assert Views(store).project(store.one("SELECT * FROM projects WHERE id = 'proj_none'"))["customer_channel"] is None
    store.close()


def test_schema_3_database_that_already_has_the_column_is_left_as_is(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    _make_v3_database_without_connected_at(path)
    first = Store(path, TestClock("2026-03-04T05:06:07+00:00"))
    first.run("UPDATE projects SET customer_connected_at = '2026-01-01T00:10:00Z' WHERE id = 'proj_conn'")  # 사용자가 연결 시각을 이미 가졌다
    first.close()
    later = Store(path, TestClock("2027-01-01T00:00:00+00:00"))  # 훗날 다시 시작
    assert later.scalar("SELECT customer_connected_at FROM projects WHERE id = 'proj_conn'") == "2026-01-01T00:10:00Z"  # 값은 바뀌지 않는다
    assert later.scalar("SELECT customer_connected_at FROM projects WHERE id = 'proj_none'") is None
    assert [r["version"] for r in later.all("SELECT version FROM schema_version ORDER BY version")] == [1, 2, 3, 4]
    assert sorted(c for c in _columns(later, "projects") if c == "customer_connected_at") == ["customer_connected_at"]  # 열은 하나뿐
    later.close()


def test_a_connected_project_with_a_null_connected_at_is_filled_at_each_start(tmp_path):
    """열은 있는데 값이 NULL인 연결(보완 1 이전 빌드로 되돌렸다 연결한 경우 등)은 시작 시각으로 채운다. 연결이 없으면 NULL로 둔다."""
    path = tmp_path / "hejo_app" / "hejo.db"
    store = Store(path, TestClock("2026-03-04T05:06:07+00:00"))
    store.run("INSERT INTO projects(id, name, customer_channel, created_at, updated_at) VALUES ('p1', 'n', '{\"profile\": \"mira\", \"sources\": [\"instagram\"]}', 't', 't')")
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p2', 'n', 't', 't')")
    assert store.scalar("SELECT customer_connected_at FROM projects WHERE id = 'p1'") is None
    store.close()
    reopened = Store(path, TestClock("2026-05-06T07:08:09+00:00"))
    assert reopened.scalar("SELECT customer_connected_at FROM projects WHERE id = 'p1'") == "2026-05-06T07:08:09Z"
    assert reopened.scalar("SELECT customer_connected_at FROM projects WHERE id = 'p2'") is None
    reopened.close()


@async_test
async def test_legacy_schema_3_database_serves_connected_at_through_the_api(hermes_home):
    _make_v3_database_without_connected_at(db_path_for(hermes_home))
    async with make_env(hermes_home, fake=FakeHermes.with_team()) as env:
        health = await env.ok(await env.get("/health"))
        assert health["schema_version"] == 4 and health["db_epoch"] == "beef0003"
        project = await env.ok(await env.get("/projects/proj_conn"))
        assert project["customer_channel"] == {"profile": "mira", "sources": ["instagram"], "connected_at": "2026-01-01T00:00:00Z"}
