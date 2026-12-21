"""6단계 첨부(SPEC 2절)와 스키마 1→2 제자리 이전(SPEC 10절): 업로드 규칙·한도·오류 코드·파일 권한·7일 정리, 이전 시험.

보호하는 계약: 6절 첨부 올리기, 10절 `attachments`·`message_activities`·`client_messages`와 스키마 버전 1→2, 12절 오류 코드."""

from __future__ import annotations

import base64
import logging
import os
import sqlite3
import stat
from datetime import timedelta

import pytest

from harness import TestClock, async_test, make_env, new_topic
from hejo_app import store as store_mod
from hejo_app.attachments import attachments_dir
from hejo_app.constants import ATTACHMENT_MAX_BYTES
from hejo_app.runtime import build_runtime, db_path_for
from hejo_app.store import Store
from hejo_app.views import Views
from fake_hermes import FakeHermes
from stage6_util import dump_database_text, upload


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


# -- 업로드 ---------------------------------------------------------------------------------------------------------
@async_test
async def test_upload_returns_metadata_stores_file_mode_600_under_private_dir_and_row(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        png = b"\x89PNG\r\n\x1a\n" + b"x" * 20
        image = await upload(env, tid, "screenshot.png", "image/png", png)
        report = await upload(env, tid, "report.pdf", "application/pdf", b"%PDF-1.4")
        assert set(image) == {"id", "name", "mime", "size", "kind"}
        assert (image["name"], image["mime"], image["size"], image["kind"]) == ("screenshot.png", "image/png", len(png), "image")
        assert (report["kind"], report["size"]) == ("file", 8)  # 이미지가 아니면 file
        assert image["id"].startswith("att_") and image["id"] != report["id"]

        path = hermes_home / "hejo_app" / "attachments" / image["id"]
        assert path == attachments_dir(env.runtime.store) / image["id"]
        assert path.read_bytes() == png
        assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
        assert stat.S_IMODE(os.stat(path.parent).st_mode) == 0o700
        row = env.runtime.store.one("SELECT * FROM attachments WHERE id = ?", (image["id"],))
        assert (row["topic_id"], row["name"], row["mime"], row["size"], row["kind"]) == (tid, "screenshot.png", "image/png", len(png), "image")


@async_test
async def test_image_kind_follows_mime_prefix_case_insensitively(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        assert (await upload(env, tid, "a.JPG", "IMAGE/jpeg", b"abc"))["kind"] == "image"
        assert (await upload(env, tid, "a.txt", "text/plain", b"abc"))["kind"] == "file"
        assert (await upload(env, tid, "a.svg", "application/image", b"abc"))["kind"] == "file"


@async_test
async def test_upload_size_limit_is_16_mib_decoded_and_over_limit_stores_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        exact = await upload(env, tid, "big.bin", "application/octet-stream", b"\0" * ATTACHMENT_MAX_BYTES)
        assert exact["size"] == ATTACHMENT_MAX_BYTES == 16 * 1024 * 1024  # 정확히 16 MiB는 올라간다
        before_files = sorted(p.name for p in attachments_dir(env.runtime.store).iterdir())
        before_rows = env.runtime.store.scalar("SELECT COUNT(*) FROM attachments")
        response = await env.post(f"/topics/{tid}/attachments", {"name": "big.bin", "mime": "application/octet-stream",
                                                                 "data_base64": b64(b"\0" * (ATTACHMENT_MAX_BYTES + 1))})
        assert response.status_code == 413
        error = response.json()["error"]
        assert error["code"] == "attachment_too_large" and error["details"] == {"max_bytes": ATTACHMENT_MAX_BYTES}
        assert sorted(p.name for p in attachments_dir(env.runtime.store).iterdir()) == before_files  # 아무것도 저장 안 함
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM attachments") == before_rows
        # 디코드하기 전부터 한도를 확실히 넘는 아주 긴 본문도 413
        huge = await env.post(f"/topics/{tid}/attachments", {"name": "x", "mime": "a/b", "data_base64": "A" * (ATTACHMENT_MAX_BYTES * 2)})
        assert huge.status_code == 413


@pytest.mark.parametrize("body, field", [
    ({"name": "a", "mime": "image/png", "data_base64": "***"}, "data_base64"),         # 깨진 base64
    ({"name": "a", "mime": "image/png", "data_base64": "iVBORw0KGgo"}, "data_base64"),  # 패딩이 틀림
    ({"name": "a", "mime": "image/png", "data_base64": ""}, "data_base64"),            # 빈 첨부
    ({"name": "a", "mime": "image/png", "data_base64": 5}, "data_base64"),
    ({"name": "a", "mime": "image/png"}, "data_base64"),
    ({"name": "", "mime": "image/png", "data_base64": "AAAA"}, "name"),
    ({"name": "n" * 256, "mime": "image/png", "data_base64": "AAAA"}, "name"),
    ({"mime": "image/png", "data_base64": "AAAA"}, "name"),
    ({"name": "a", "mime": "", "data_base64": "AAAA"}, "mime"),
    ({"name": "a", "mime": 3, "data_base64": "AAAA"}, "mime"),
    ({"name": "a", "mime": "image/png", "data_base64": "AAAA", "extra": 1}, "extra"),
])
@async_test
async def test_upload_rejects_invalid_bodies_with_invalid_request_and_stores_nothing(hermes_home, body, field):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        response = await env.post(f"/topics/{tid}/attachments", body)
        assert response.status_code == 400, response.text
        error = response.json()["error"]
        assert error["code"] == "invalid_request" and error["details"] == {"field": field}
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM attachments") == 0
        assert not attachments_dir(env.runtime.store).exists() or list(attachments_dir(env.runtime.store).iterdir()) == []


@async_test
async def test_upload_to_missing_topic_is_404_and_archived_topic_is_409(hermes_home):
    async with make_env(hermes_home) as env:
        response = await env.post("/topics/topic_missing/attachments", {"name": "a", "mime": "image/png", "data_base64": "AAAA"})
        assert response.status_code == 404 and response.json()["error"]["code"] == "topic_not_found"
        _, tid = await new_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        archived = await env.post(f"/topics/{tid}/attachments", {"name": "a", "mime": "image/png", "data_base64": "AAAA"})
        assert archived.status_code == 409 and archived.json()["error"]["code"] == "topic_archived"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM attachments") == 0


@async_test
async def test_attachment_bytes_never_reach_events_logs_or_message_text(hermes_home, caplog):
    secret = b"TOP-SECRET-ATTACHMENT-BYTES-0123456789"
    marker = secret.decode()
    caplog.set_level(logging.DEBUG)
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        att = await upload(env, tid, "secret.txt", "text/plain", secret)
        async with env.stream() as stream:
            sent = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "읽어줘", "to": ["mira"], "attachments": [att["id"]]}), 201)
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            streamed = stream.text
        # 어댑터에는 파일 경로만 넘어간다(바이트는 어댑터가 읽는다)
        call = fake.calls_of("run_turn")[0]
        assert call["attachments"][0]["kind"] == "file" and call["attachments"][0]["size"] == len(secret)
        stored = dump_database_text(env)  # 파일은 DB가 아니라 개인 칸 파일에만 있다
        assert marker not in stored and b64(secret) not in stored
        assert marker not in streamed and b64(secret) not in streamed
        assert marker not in "\n".join(r.getMessage() for r in caplog.records)
        assert marker not in repr(sent)
        assert marker not in str(env.runtime.store.all("SELECT text FROM messages"))


# -- 7일 정리 -------------------------------------------------------------------------------------------------------
@async_test
async def test_attachments_older_than_7_days_are_swept_on_upload_files_and_rows_together(hermes_home):
    clock = TestClock()
    async with make_env(hermes_home, clock=clock) as env:
        _, tid = await new_topic(env)
        old = await upload(env, tid, "old.png")
        clock.advance(6 * 86400 + 23 * 3600)  # 6일 23시간: 아직 보관
        young = await upload(env, tid, "young.png")  # 이 업로드가 정리를 돈다
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM attachments WHERE id = ?", (old["id"],)) == 1
        clock.advance(2 * 3600)  # old는 7일 1시간, young은 2시간
        newest = await upload(env, tid, "newest.png")
        ids = {r["id"] for r in store.all("SELECT id FROM attachments")}
        assert ids == {young["id"], newest["id"]}  # old만 정리됨
        files = {p.name for p in attachments_dir(store).iterdir()}
        assert files == ids  # 파일도 함께


@async_test
async def test_attachments_older_than_7_days_are_swept_at_plugin_start_and_orphan_files_removed(hermes_home):
    clock = TestClock()
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake, clock=clock) as env:
        _, tid = await new_topic(env)
        old = await upload(env, tid, "old.png")
        fresh = await upload(env, tid, "fresh.png")
        directory = attachments_dir(env.runtime.store)
        (directory / "att_orphan").write_bytes(b"x")  # 행 없는 파일
        env.runtime.store.run("UPDATE attachments SET created_at = '2025-12-01T00:00:00Z' WHERE id = ?", (old["id"],))
    runtime = build_runtime(hermes_home, fake, fake, clock=clock)  # 플러그인 시작
    try:
        ids = {r["id"] for r in runtime.store.all("SELECT id FROM attachments")}
        assert ids == {fresh["id"]}
        assert {p.name for p in directory.iterdir()} == {fresh["id"]}
    finally:
        runtime.store.close()


@async_test
async def test_deleting_a_project_removes_its_attachment_files(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env)
        att = await upload(env, tid)
        assert (attachments_dir(env.runtime.store) / att["id"]).exists()
        await env.ok(await env.delete(f"/projects/{pid}"))
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM attachments") == 0
        assert not (attachments_dir(env.runtime.store) / att["id"]).exists()


# -- 스키마 1 → 2 제자리 이전 ----------------------------------------------------------------------------------------
def _make_v1_database(path) -> dict:
    """버전 1 스키마(그때의 SQL 그대로)로 DB를 만들고 대표 데이터를 넣는다. 돌려주는 값은 나중에 비교할 사실."""
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = sqlite3.connect(path)
    for statement in [s.strip() for s in store_mod._SCHEMA_V1.split(";") if s.strip()]:
        raw.execute(statement)
    raw.execute("INSERT INTO schema_version(version, applied_at) VALUES (1, '2026-01-01T00:00:00Z')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('db_epoch', 'cafe0001')")
    raw.execute("INSERT INTO meta(key, value) VALUES ('ord', '7')")
    raw.execute("INSERT INTO projects(id, name, lead_profile, next_flight_no, created_at, updated_at) VALUES ('proj_old', '옛 프로젝트', 'mira', 3, 't', 't')")
    raw.execute("INSERT INTO project_members(project_id, profile, display_name, role, joined_at) VALUES ('proj_old', 'mira', 'Mira', 'writer', 't')")
    raw.execute("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('topic_old', 'proj_old', 2, '옛 주제', 't', 't')")
    raw.execute("INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, last_seen_seq, created_at) VALUES ('tsess_old', 'topic_old', 'mira', 'hs_old', 2, 't')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, completed_at) "
                "VALUES ('msg_old_1', 'topic_old', 1, 'user', '예전 질문', 'completed', '[\"mira\"]', '2026-01-01T00:00:01Z', '2026-01-01T00:00:01Z')")
    raw.execute("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, completed_at, completed_ord) "
                "VALUES ('msg_old_2', 'topic_old', 2, 'agent', 'mira', 'dlv_old', '예전 답', 'completed', '2026-01-01T00:00:02Z', '2026-01-01T00:00:03Z', 5)")
    raw.execute("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, created_at, finished_at, finished_ord) "
                "VALUES ('dlv_old', 'msg_old_1', 'topic_old', 'proj_old', 'mira', 'tsess_old', 'done', 'msg_old_2', 't', 't', 5)")
    raw.execute("INSERT INTO events(seq, type, data, created_at) VALUES (41, 'agent.status', '{\"profile\":\"mira\"}', 't')")
    raw.commit()
    raw.close()
    return {"epoch": "cafe0001"}


def test_schema_1_database_is_upgraded_in_place_preserving_data(tmp_path):
    path = tmp_path / "hejo_app" / "hejo.db"
    facts = _make_v1_database(path)
    store = Store(path, TestClock())
    assert store_mod.SCHEMA_VERSION == 4 and store.schema_version == 4
    assert sorted(r["version"] for r in store.all("SELECT version FROM schema_version")) == [1, 2, 3, 4]
    assert store.epoch == facts["epoch"]  # db_epoch는 바뀌지 않는다
    assert store.scalar("SELECT value FROM meta WHERE key = 'ord'") == "7"
    tables = {r["name"] for r in store.all("SELECT name FROM sqlite_master WHERE type='table'")}
    assert {"attachments", "message_activities", "client_messages"} <= tables

    def columns(table: str) -> set[str]:
        return {r["name"] for r in store.all(f"PRAGMA table_info({table})")}

    assert {"id", "topic_id", "name", "mime", "size", "kind", "path", "created_at"} <= columns("attachments")
    assert {"id", "message_id", "ord", "kind", "name", "label", "context", "state", "started_at", "ended_at"} <= columns("message_activities")
    assert {"topic_id", "client_message_id", "response", "created_at"} <= columns("client_messages")
    assert {"attachment_ids", "activities_truncated"} <= columns("messages")
    assert "steer_of" in columns("deliveries")

    # 기존 데이터가 그대로다
    assert store.scalar("SELECT name FROM projects WHERE id = 'proj_old'") == "옛 프로젝트"
    assert store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE id = 'tsess_old'") == "hs_old"
    assert [(r["id"], r["text"], r["state"]) for r in store.all("SELECT * FROM messages ORDER BY seq")] == [
        ("msg_old_1", "예전 질문", "completed"), ("msg_old_2", "예전 답", "completed")]
    assert store.scalar("SELECT state FROM deliveries WHERE id = 'dlv_old'") == "done"
    assert store.scalar("SELECT COUNT(*) FROM events") == 1

    # 기존 메시지는 `activities: []`, `activities_truncated: false`로 읽힌다
    views = Views(store)
    old_reply = views.message_by_id("msg_old_2")
    assert old_reply["activities"] == [] and old_reply["activities_truncated"] is False
    assert views.message_by_id("msg_old_1")["activities"] == []
    store.close()

    reopened = Store(path, TestClock())  # 다시 열어도 한 번만 올라간다
    assert sorted(r["version"] for r in reopened.all("SELECT version FROM schema_version")) == [1, 2, 3, 4]
    assert reopened.epoch == facts["epoch"]
    reopened.close()


@async_test
async def test_upgraded_database_serves_old_messages_and_accepts_new_activity_flow(hermes_home):
    """이전한 DB로 플러그인을 시작하면 옛 메시지가 새 키와 함께 조회되고, 새 전송·활동·멱등 키가 저장된다."""
    path = db_path_for(hermes_home)
    _make_v1_database(path)
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        health = await env.ok(await env.get("/health"))
        assert health["schema_version"] == 4 and health["db_epoch"] == "cafe0001"
        page = await env.ok(await env.get("/topics/topic_old/messages"))
        assert [m["text"] for m in page["items"]] == ["예전 질문", "예전 답"]
        assert all(m["activities"] == [] and m["activities_truncated"] is False for m in page["items"])
        sent = await env.ok(await env.post("/topics/topic_old/messages", {"text": "이어서", "to": ["mira"], "client_message_id": "cm-after-upgrade"}), 201)
        await env.idle()
        assert sent["message"]["seq"] == 3
        replay = await env.ok(await env.post("/topics/topic_old/messages", {"text": "이어서", "to": ["mira"], "client_message_id": "cm-after-upgrade"}), 201)
        assert replay == sent
