"""hejo-v1-2 REQ-HV12-01: 주제와 첫 글을 한 번에 만든다(`POST /projects/{project_id}/topics/start`).

보호하는 계약: 6절 **주제와 첫 글 한 번에 만들기**(요청·응답·받는 직원·첨부 합계 16 MiB·처리 순서·4xx는 커밋 전에만·실패하면 아무것도
저장하지 않음·24시간 멱등·임시 제목), 10절 `meta` 키 두 종류, 11.4절 11항. 시험 번호는 인계서(docs/changes/hejo-v1-2/handoff.md)
7절의 T-01-01~09다. 모든 시험은 임시 `HERMES_HOME`과 가짜 Hermes에서 돈다.
"""

from __future__ import annotations

import asyncio
import base64
import json
import shutil
import sqlite3
import subprocess
import sys
from typing import Any

import pytest

from fake_hermes import Complete, Delta
from harness import REPO_ROOT, async_test, make_env, messages
from hejo_app import api as api_mod, attachments as attachments_mod
from hejo_app.constants import ATTACHMENT_MAX_BYTES
from hejo_app.topic_title import derive_title, pending_key
from hejo_app.runner import ModelOption, ModelRef, RunnerSettings
from finance_agent_util import assign
from seed import Seeder, contract_world

PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 24
TXT = "메모 내용".encode()


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


async def make_project(env, members=("mira", "atlas"), lead: str | None = "mira", name="프로젝트") -> str:
    body: dict[str, Any] = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    return (await env.ok(await env.post("/projects", body), 201))["id"]


async def start(env, project_id: str, body: dict[str, Any]):
    return await env.post(f"/projects/{project_id}/topics/start", body)


def drain(queue: asyncio.Queue) -> list[tuple[str, dict[str, Any]]]:
    out = []
    while not queue.empty():
        ev = queue.get_nowait()
        out.append((ev.type, ev.data))
    return out


def snapshot(env, project_id: str | None = None) -> dict[str, Any]:
    """'요청 전후 같음'을 보는 값: 행 수, 다음 편명, 첨부 폴더 파일 수, `meta` 행 수."""
    store = env.runtime.store
    folder = attachments_mod.attachments_dir(store)
    snap = {
        table: store.scalar(f"SELECT COUNT(*) FROM {table}")
        for table in ("topics", "messages", "deliveries", "attachments", "topic_sessions", "agent_settings", "meta", "client_messages")
    }
    snap["files"] = len(list(folder.iterdir())) if folder.is_dir() else 0
    snap["flight"] = {r["id"]: r["next_flight_no"] for r in store.all("SELECT id, next_flight_no FROM projects")}
    snap["meta_rows"] = sorted((r["key"], r["value"]) for r in store.all("SELECT key, value FROM meta"))
    return snap


def meta_keys(env, prefix: str) -> list[str]:
    return [r["key"] for r in env.runtime.store.all("SELECT key FROM meta WHERE substr(key, 1, ?) = ?", (len(prefix), prefix))]


# -- T-01-01 글만 시작 -------------------------------------------------------------------------------------------
@async_test
async def test_t01_01_text_only_creates_topic_first_message_and_one_lead_delivery(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        before = env.runtime.store.scalar("SELECT next_flight_no FROM projects WHERE id = ?", (pid,))
        r = await start(env, pid, {"text": "메일 확인해 줘\n급한 것부터"})
        assert r.status_code == 201, r.text
        data = r.json()
        assert set(data) == {"topic", "message", "deliveries", "recipient_rule"}
        topic, message = data["topic"], data["message"]
        assert topic["flight_no"] == before and topic["flight_code"] == f"HJ{before:03d}"
        assert env.runtime.store.scalar("SELECT next_flight_no FROM projects WHERE id = ?", (pid,)) == before + 1
        assert topic["title"] == "메일 확인해 줘"
        assert topic["status"] == "BOARDING" and topic["agents"] == ["mira"] and topic["archived"] is False
        assert topic["default_recipient"] == {"profile": "mira", "reason": "lead"}
        assert (message["seq"], message["author_kind"], message["text"], message["topic_id"]) == (1, "user", "메일 확인해 줘\n급한 것부터", topic["id"])
        assert message["recipients"] == ["mira"]
        assert "attachments" not in message
        assert data["recipient_rule"] == "lead"
        assert [(d["recipient_profile"], d["state"], d["message_id"]) for d in data["deliveries"]] == [("mira", "queued", message["id"])]
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key = ?", (pending_key(topic["id"]),)) == "1"
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key = ?", ("topic_title_pending:" + topic["id"],)) == "1"  # 리터럴 접두
        assert meta_keys(env, "topic_start:") == []  # client_message_id가 없으면 멱등 기록도 없다
        await env.idle()
        turns = env.fake.calls_of("run_turn")
        assert [(t["profile"], t["text"]) for t in turns] == [("mira", "메일 확인해 줘\n급한 것부터")]
        got = await env.ok(await env.get(f"/topics/{topic['id']}"))
        assert got["status"] == "DEPARTED"


# -- T-01-02 to 두 명 ----------------------------------------------------------------------------------------------
@async_test
async def test_t01_02_two_mentions_make_two_deliveries_with_mention_rule(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        data = await env.ok(await start(env, pid, {"text": "둘이 같이 봐 줘", "to": ["mira", "atlas"]}), 201)
        assert data["recipient_rule"] == "mention"
        assert [d["recipient_profile"] for d in data["deliveries"]] == ["mira", "atlas"]
        assert data["message"]["recipients"] == ["mira", "atlas"]
        assert data["topic"]["agents"] == ["mira", "atlas"]
        await env.idle()
        assert sorted(t["profile"] for t in env.fake.calls_of("run_turn")) == ["atlas", "mira"]


# -- T-01-03 첨부 2개 ----------------------------------------------------------------------------------------------
@async_test
async def test_t01_03_attachments_belong_to_the_new_topic_and_reach_the_employee(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        body = {"text": "첨부를 봐 줘", "attachments": [
            {"name": "화면.png", "mime": "image/png", "data_base64": b64(PNG)},
            {"name": "메모.txt", "mime": "text/plain", "data_base64": b64(TXT)},
        ]}
        data = await env.ok(await start(env, pid, body), 201)
        tid, mid = data["topic"]["id"], data["message"]["id"]
        store = env.runtime.store
        rows = store.all("SELECT * FROM attachments WHERE topic_id = ? ORDER BY name", (tid,))
        assert sorted((r["name"], r["mime"], r["kind"], r["size"]) for r in rows) == [
            ("메모.txt", "text/plain", "file", len(TXT)), ("화면.png", "image/png", "image", len(PNG))]
        for r in rows:
            assert attachments_mod.attachment_path(store, r["id"]).read_bytes() == (PNG if r["kind"] == "image" else TXT)
        linked = json.loads(store.scalar("SELECT attachment_ids FROM messages WHERE id = ?", (mid,)))
        assert sorted(linked) == sorted(r["id"] for r in rows)
        assert data["message"]["attachments"] == [
            {"id": linked[0], "name": "화면.png", "mime": "image/png", "size": len(PNG), "kind": "image"},
            {"id": linked[1], "name": "메모.txt", "mime": "text/plain", "size": len(TXT), "kind": "file"},
        ]
        await env.idle()
        turn = env.fake.calls_of("run_turn")[0]
        assert sorted((a["kind"], a["name"], a["size"]) for a in turn["attachments"]) == [
            ("file", "메모.txt", len(TXT)), ("image", "화면.png", len(PNG))]


# -- T-01-04 서버 거절 5종 -----------------------------------------------------------------------------------------
REJECTIONS = [
    ("no_lead", 422, "no_recipient"),
    ("not_member", 422, "not_a_member"),
    ("blank_text", 400, "invalid_request"),
    ("total_too_large", 413, "attachment_too_large"),
    ("no_project", 404, "project_not_found"),
]


@pytest.mark.parametrize("case, status, code", REJECTIONS)
@async_test
async def test_t01_04_rejections_create_nothing(hermes_home, case, status, code):
    async with make_env(hermes_home) as env:
        pid = await make_project(env, lead=None if case == "no_lead" else "mira")
        body: dict[str, Any] = {"text": "할 일", "client_message_id": "cmid_reject"}
        if case == "not_member":
            body["to"] = ["nova"]
        elif case == "blank_text":
            body["text"] = "  \n\t "
        elif case == "total_too_large":  # 하나씩은 한도 안이지만 합계가 16 MiB를 넘는다
            half = b"\1" * (ATTACHMENT_MAX_BYTES // 2 + 1)
            body["attachments"] = [{"name": f"큰{i}.bin", "mime": "application/octet-stream", "data_base64": b64(half)} for i in range(2)]
        target = "proj_missing" if case == "no_project" else pid
        before = snapshot(env)
        queue = env.runtime.bus.subscribe()
        r = await start(env, target, body)
        assert r.status_code == status, r.text
        assert r.json()["error"]["code"] == code
        await asyncio.sleep(0.05)
        await env.idle()
        assert snapshot(env) == before
        assert drain(queue) == []
        assert env.fake.calls_of("run_turn") == []


@async_test
async def test_t01_04_too_many_attachments_and_unknown_fields_create_nothing(hermes_home):
    """기존 개수 초과 코드(`400 too_many_attachments`)와 모르는 필드(`400 invalid_request`)도 같은 '전후 같음'이다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        before = snapshot(env)
        images = [{"name": f"{i}.png", "mime": "image/png", "data_base64": b64(PNG)} for i in range(11)]
        r = await start(env, pid, {"text": "많다", "attachments": images})
        assert (r.status_code, r.json()["error"]["code"]) == (400, "too_many_attachments")
        r = await start(env, pid, {"text": "모드", "mode": "steer"})
        assert (r.status_code, r.json()["error"]["code"]) == (400, "invalid_request")
        r = await start(env, pid, {"text": "x", "attachments": [{"name": "a", "mime": "text/plain", "data_base64": "@@@"}]})
        assert (r.status_code, r.json()["error"]["code"]) == (400, "invalid_request")
        assert snapshot(env) == before


# -- T-01-05 쓰는 도중 실패 -----------------------------------------------------------------------------------------
class _FailingCommit:
    """`store.conn` 대역: 처음 오는 `COMMIT` 하나에서 예외를 낸다(나머지는 진짜 연결에 넘긴다)."""

    def __init__(self, conn: sqlite3.Connection):
        self._conn = conn
        self.armed = True

    def execute(self, sql: str, *args: Any):
        if self.armed and sql == "COMMIT":
            self.armed = False
            raise sqlite3.OperationalError("주입한 커밋 실패")
        return self._conn.execute(sql, *args)

    def __getattr__(self, name: str) -> Any:
        return getattr(self._conn, name)


@pytest.mark.parametrize("where", ["second_file_write", "message_insert", "commit"])
@async_test
async def test_t01_05_failure_while_writing_leaves_everything_as_before(hermes_home, monkeypatch, where):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        store = env.runtime.store
        body = {"text": "첨부 둘", "settings": {"mira": {"reasoning": "High"}}, "attachments": [
            {"name": "1.png", "mime": "image/png", "data_base64": b64(PNG)},
            {"name": "2.txt", "mime": "text/plain", "data_base64": b64(TXT)},
        ]}
        before = snapshot(env)
        queue = env.runtime.bus.subscribe()
        written: list[str] = []
        real_write = attachments_mod.write_file
        injecting = {"on": True}  # 주입을 끈 뒤에도 대역은 그대로 둔다(monkeypatch.undo는 시험 환경 변수까지 되돌리므로 쓰지 않는다)

        def counting_write(st, data):
            if not injecting["on"]:
                return real_write(st, data)
            if where == "second_file_write" and len(written) == 1:
                raise OSError("주입한 둘째 파일 쓰기 실패")
            attachment_id = real_write(st, data)
            written.append(attachment_id)
            return attachment_id

        monkeypatch.setattr(attachments_mod, "write_file", counting_write)
        proxy = None
        if where == "message_insert":
            real_insert = env.runtime.service._insert_user_message

            def failing_insert(*args, **kwargs):
                if not injecting["on"]:
                    return real_insert(*args, **kwargs)
                assert len(written) == 2  # 파일 두 개를 모두 쓴 뒤다
                raise RuntimeError("주입한 메시지 저장 실패")
            monkeypatch.setattr(env.runtime.service, "_insert_user_message", failing_insert)
        elif where == "commit":
            proxy = _FailingCommit(store.conn)
            store.conn = proxy  # type: ignore[assignment]
        r = await start(env, pid, body)
        assert r.status_code >= 500, r.text
        if proxy is not None:
            assert proxy.armed is False
            store.conn = proxy._conn
        assert len(written) == (1 if where == "second_file_write" else 2)  # 실제로 파일을 쓴 뒤에 실패했다
        for attachment_id in written:
            assert not attachments_mod.attachment_path(store, attachment_id).exists()  # 첫째 파일도 남지 않는다
        await asyncio.sleep(0.05)
        await env.idle()
        assert snapshot(env) == before
        assert drain(queue) == []
        assert env.fake.calls_of("run_turn") == []
        # 같은 요청을 정상으로 다시 보내면 편명이 건너뛰지 않고 이어진다
        injecting["on"] = False
        again = await env.ok(await start(env, pid, body), 201)
        assert again["topic"]["flight_no"] == before["flight"][pid]
        await env.idle()


# -- T-01-06 이벤트 순서 --------------------------------------------------------------------------------------------
@async_test
async def test_t01_06_event_order_created_then_user_message_then_delivery(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("답입니다"), Complete())
        queue = env.runtime.bus.subscribe()
        data = await env.ok(await start(env, pid, {"text": "순서 확인"}), 201)
        await env.idle()
        events = drain(queue)
        tid = data["topic"]["id"]
        kinds = [t for t, _ in events]
        first, second, third = events[0], events[1], events[2]
        assert first[0] == "topic.updated"
        assert (first[1]["reason"], first[1]["previous_status"], first[1]["takeoff"]) == ("created", None, False)
        assert first[1]["topic"]["id"] == tid and first[1]["topic"]["status"] == "BOARDING"  # 그 시점의 실제 상태
        assert first[1]["topic"]["agents"] == ["mira"] and first[1]["topic"]["title"] == "순서 확인"
        assert second[0] == "message.created" and second[1]["message"]["id"] == data["message"]["id"]
        assert [d["id"] for d in second[1]["deliveries"]] == [d["id"] for d in data["deliveries"]]
        # 이후는 11.4절 3번부터: 직원 답 message.created(streaming) → agent.status → delta → completed → agent.status → topic.updated
        assert third[0] == "message.created" and third[1]["message"]["author_kind"] == "agent" and third[1]["message"]["state"] == "streaming"
        assert kinds[3:] == ["agent.status", "message.delta", "message.completed", "agent.status", "topic.updated"]
        assert events[-1][1]["reason"] == "status" and events[-1][1]["takeoff"] is True
        assert not any(t == "topic.updated" and d["reason"] == "renamed" for t, d in events)  # 표식 없는 답: 제목 그대로


# -- T-01-07 임시 제목 ---------------------------------------------------------------------------------------------
TITLE_TABLE = [
    ("메일 확인해 줘", "메일 확인해 줘"),
    ("가" * 40, "가" * 40),
    ("가" * 41, "가" * 40),
    ("가" * 39 + " 나다", "가" * 39),
    ("\n\n  둘째 줄 글 \n셋째 줄", "둘째 줄 글"),
    ("오늘  일정\t정리", "오늘  일정\t정리"),
]


@pytest.mark.parametrize("text, title", TITLE_TABLE)
def test_t01_07_derived_title_table(text, title):
    assert derive_title(text) == title


@async_test
async def test_t01_07_derived_title_table_through_the_route(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        for text, title in TITLE_TABLE:
            data = await env.ok(await start(env, pid, {"text": text}), 201)
            assert data["topic"]["title"] == title
            assert data["message"]["text"] == text  # 첫 글은 입력 그대로
        await env.idle()


# -- T-01-08 멱등 ---------------------------------------------------------------------------------------------------
@async_test
async def test_t01_08_same_key_returns_first_response_and_creates_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        body = {"text": "한 번만", "client_message_id": "cmid_1",
                "attachments": [{"name": "a.txt", "mime": "text/plain", "data_base64": b64(TXT)}]}
        first = await env.ok(await start(env, pid, body), 201)
        await env.idle()
        before = snapshot(env)
        queue = env.runtime.bus.subscribe()
        again = await env.ok(await start(env, pid, body), 201)
        assert again == first
        await asyncio.sleep(0.05)
        await env.idle()
        assert snapshot(env) == before and drain(queue) == []
        assert len(env.fake.calls_of("run_turn")) == 1
        record = json.loads(env.runtime.store.scalar("SELECT value FROM meta WHERE key = ?", (f"topic_start:{pid}:cmid_1",)))
        assert record["response"] == first and isinstance(record["created_at"], str)


@async_test
async def test_t01_08_key_expires_after_24_hours(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        body = {"text": "하루 뒤", "client_message_id": "cmid_day"}
        first = await env.ok(await start(env, pid, body), 201)
        await env.idle()
        env.clock.advance(24 * 3600 - 1)
        assert (await env.ok(await start(env, pid, body), 201)) == first  # 아직 24시간 안
        env.clock.advance(1)
        second = await env.ok(await start(env, pid, body), 201)
        assert second["topic"]["id"] != first["topic"]["id"] and second["topic"]["flight_no"] == first["topic"]["flight_no"] + 1
        await env.idle()
        assert meta_keys(env, "topic_start:") == [f"topic_start:{pid}:cmid_day"]  # 지난 기록은 지워지고 새 기록 하나


@async_test
async def test_t01_08_same_key_in_another_project_is_unrelated(hermes_home):
    async with make_env(hermes_home) as env:
        p1 = await make_project(env, name="하나")
        p2 = await make_project(env, name="둘")
        a = await env.ok(await start(env, p1, {"text": "같은 키", "client_message_id": "cmid_x"}), 201)
        b = await env.ok(await start(env, p2, {"text": "같은 키", "client_message_id": "cmid_x"}), 201)
        assert a["topic"]["project_id"] == p1 and b["topic"]["project_id"] == p2 and a["topic"]["id"] != b["topic"]["id"]
        await env.idle()
        assert sorted(meta_keys(env, "topic_start:")) == sorted([f"topic_start:{p1}:cmid_x", f"topic_start:{p2}:cmid_x"])


@async_test
async def test_t01_08_rejected_request_leaves_no_record(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        r = await start(env, pid, {"text": "거절", "to": ["nova"], "client_message_id": "cmid_r"})
        assert r.status_code == 422
        assert meta_keys(env, "topic_start:") == []
        data = await env.ok(await start(env, pid, {"text": "이번엔 됨", "client_message_id": "cmid_r"}), 201)
        assert data["message"]["text"] == "이번엔 됨"
        await env.idle()


@async_test
async def test_t01_08_failure_after_commit_then_same_key_returns_first_201_once(hermes_home, monkeypatch):
    """서비스가 주제를 만들고 반환한 뒤 응답을 내보내는 단계에서 예외 → 500. 같은 키 재전송은 처음 201 본문이고 모두 한 번씩만 있다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        captured: list[Any] = []
        real_ok = api_mod._ok

        def failing_ok(data: Any, status: int = 200):
            if status == 201 and not captured:
                captured.append(data)
                raise RuntimeError("주입한 응답 단계 실패")
            return real_ok(data, status)

        monkeypatch.setattr(api_mod, "_ok", failing_ok)
        body = {"text": "커밋 뒤 실패", "to": ["mira", "atlas"], "client_message_id": "cmid_after"}
        r = await start(env, pid, body)
        assert (r.status_code, r.json()["error"]["code"]) == (500, "internal_error")
        await env.idle()
        again = await env.ok(await start(env, pid, body), 201)
        assert again == captured[0]  # 처음 만든 201 본문 그대로
        await env.idle()
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM topics WHERE project_id = ?", (pid,)) == 1
        assert store.scalar("SELECT COUNT(*) FROM messages WHERE author_kind = 'user'") == 1
        assert store.scalar("SELECT COUNT(*) FROM deliveries") == 2
        turns = env.fake.calls_of("run_turn")
        assert sorted(t["delivery_id"] for t in turns) == sorted(d["id"] for d in again["deliveries"])  # 전달당 턴 한 번


@async_test
async def test_t01_08_project_delete_removes_start_records_and_pending_marks(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        other = await make_project(env, name="남는 프로젝트")
        env.fake.script("mira", Delta("표식 없는 답"), Complete())
        a = await env.ok(await start(env, pid, {"text": "지울 것", "client_message_id": "cmid_del"}), 201)
        b = await env.ok(await start(env, other, {"text": "남을 것", "client_message_id": "cmid_del"}), 201)
        await env.idle()
        assert pending_key(a["topic"]["id"]) in meta_keys(env, "topic_title_pending:")
        await env.ok(await env.delete(f"/projects/{pid}"))
        assert meta_keys(env, "topic_start:") == [f"topic_start:{other}:cmid_del"]
        assert meta_keys(env, "topic_title_pending:") == [pending_key(b["topic"]["id"])]


# -- 검토 권고 반영 --------------------------------------------------------------------------------------------------
@async_test
async def test_review_announce_failure_after_commit_still_runs_delivery_once(hermes_home, monkeypatch):
    """커밋 뒤 `announcer.topic`이 예외를 내도 전달 실행은 예약된다(응답은 500). 같은 키 재전송은 처음 201이고 턴은 한 번뿐이다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.script("mira", Delta("답입니다"), Complete())
        service = env.runtime.service
        real_topic = service.announcer.topic
        calls: list[str] = []

        def failing_topic(topic_id: str, *args: Any, **kwargs: Any):
            calls.append(topic_id)
            if len(calls) == 1:
                raise RuntimeError("주입한 알림 실패")
            return real_topic(topic_id, *args, **kwargs)

        monkeypatch.setattr(service.announcer, "topic", failing_topic)
        body = {"text": "알림 실패", "client_message_id": "cmid_announce"}
        r = await start(env, pid, body)
        assert (r.status_code, r.json()["error"]["code"]) == (500, "internal_error")
        await env.idle()
        store = env.runtime.store
        turns = env.fake.calls_of("run_turn")
        assert len(turns) == 1
        assert [row["state"] for row in store.all("SELECT state FROM deliveries")] == ["done"]
        record = json.loads(store.scalar("SELECT value FROM meta WHERE key = ?", (f"topic_start:{pid}:cmid_announce",)))
        again = await start(env, pid, body)
        assert again.status_code == 201 and again.json() == record["response"]
        await env.idle()
        assert len(env.fake.calls_of("run_turn")) == 1
        assert store.scalar("SELECT COUNT(*) FROM topics WHERE project_id = ?", (pid,)) == 1


@async_test
async def test_review_missing_project_with_colon_is_404_not_a_replay(hermes_home):
    """`P`에 키 `foo:bar`로 시작한 뒤 `P:foo`에 키 `bar`로 보내면 저장 키 모양은 같지만 없는 프로젝트이므로 404이고 아무것도 만들지 않는다."""
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        assert ":" not in pid
        await env.ok(await start(env, pid, {"text": "처음", "client_message_id": "foo:bar"}), 201)
        await env.idle()
        before = snapshot(env)
        queue = env.runtime.bus.subscribe()
        r = await start(env, f"{pid}:foo", {"text": "처음", "client_message_id": "bar"})
        assert (r.status_code, r.json()["error"]["code"]) == (404, "project_not_found")
        await asyncio.sleep(0.05)
        await env.idle()
        assert snapshot(env) == before and drain(queue) == []
        assert len(env.fake.calls_of("run_turn")) == 1


async def _expired_world(env) -> tuple[str, str, dict[str, Any]]:
    """만료된 시작 기록 1개와 보관 기간(7일)이 지난 첨부 1개(행·파일)가 있는 상태를 만든다. (담당 있는 프로젝트, 담당 없는 프로젝트, 첫 응답)."""
    pid = await make_project(env)
    no_lead = await make_project(env, lead=None, name="담당 없음")
    first = await env.ok(await start(env, pid, {
        "text": "오래된 것", "client_message_id": "cmid_old",
        "attachments": [{"name": "a.txt", "mime": "text/plain", "data_base64": b64(TXT)}]}), 201)
    await env.idle()
    env.clock.advance(8 * 24 * 3600)
    store = env.runtime.store
    assert meta_keys(env, "topic_start:") == [f"topic_start:{pid}:cmid_old"]
    assert store.scalar("SELECT COUNT(*) FROM attachments") == 1
    assert len(list(attachments_mod.attachments_dir(store).iterdir())) == 1
    return pid, no_lead, first


@async_test
async def test_review_rejections_leave_expired_records_and_old_attachments_alone(hermes_home):
    """4xx 5종은 만료된 시작 기록·오래된 첨부도 정리하지 않는다(`meta` 행, 첨부 행·파일이 요청 전과 같다)."""
    async with make_env(hermes_home) as env:
        pid, no_lead, _first = await _expired_world(env)
        half = b"\1" * (ATTACHMENT_MAX_BYTES // 2 + 1)
        cases = [
            (no_lead, {"text": "할 일", "client_message_id": "cmid_old"}, 422, "no_recipient"),
            (pid, {"text": "할 일", "to": ["nova"], "client_message_id": "cmid_old"}, 422, "not_a_member"),
            (pid, {"text": "  \n\t ", "client_message_id": "cmid_old"}, 400, "invalid_request"),
            (pid, {"text": "할 일", "client_message_id": "cmid_old", "attachments": [
                {"name": f"큰{i}.bin", "mime": "application/octet-stream", "data_base64": b64(half)} for i in range(2)]},
             413, "attachment_too_large"),
            ("proj_missing", {"text": "할 일", "client_message_id": "cmid_old"}, 404, "project_not_found"),
        ]
        for target, body, status, code in cases:
            before = snapshot(env)
            r = await start(env, target, body)
            assert (r.status_code, r.json()["error"]["code"]) == (status, code), r.text
            await env.idle()
            assert snapshot(env) == before, code
        assert meta_keys(env, "topic_start:") == [f"topic_start:{pid}:cmid_old"]
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM attachments") == 1


@async_test
async def test_review_successful_start_sweeps_expired_and_expired_key_makes_new_topic(hermes_home):
    """같은 상태에서 정상 요청: 만료된 시작 기록이 지워지고(같은 키 재전송은 새 주제), 오래된 첨부도 그때 정리된다."""
    async with make_env(hermes_home) as env:
        pid, _no_lead, first = await _expired_world(env)
        other = await env.ok(await start(env, pid, {
            "text": "다른 키", "client_message_id": "cmid_new",
            "attachments": [{"name": "b.txt", "mime": "text/plain", "data_base64": b64(TXT)}]}), 201)
        await env.idle()
        store = env.runtime.store
        assert meta_keys(env, "topic_start:") == [f"topic_start:{pid}:cmid_new"]  # 만료 기록은 지워졌다
        assert store.scalar("SELECT COUNT(*) FROM attachments") == 1  # 오래된 첨부는 정리되고 새 첨부 하나
        assert store.scalar("SELECT COUNT(*) FROM attachments WHERE topic_id = ?", (first["topic"]["id"],)) == 0
        assert len(list(attachments_mod.attachments_dir(store).iterdir())) == 1
        again = await env.ok(await start(env, pid, {"text": "오래된 것", "client_message_id": "cmid_old"}), 201)
        assert again["topic"]["id"] not in (first["topic"]["id"], other["topic"]["id"])
        await env.idle()
        assert sorted(meta_keys(env, "topic_start:")) == sorted([f"topic_start:{pid}:cmid_new", f"topic_start:{pid}:cmid_old"])


# -- T-01-09 계약 예시와 점검 도구 ------------------------------------------------------------------------------------
START_EXAMPLES = ("topics-start-ok.json", "topics-start-settings.json", "topics-start-attachment.json", "topics-start-no-recipient.json", "topics-start-invalid.json")


@pytest.mark.parametrize("name", START_EXAMPLES)
@async_test
async def test_t01_09_start_examples_replay_with_values(tmp_path, name):
    """예시를 `contract_world` 시드 그대로 재생해 모양뿐 아니라 값(상태·직원·담당 규칙·편명·제목)도 맞는지 본다."""
    ex = json.loads((REPO_ROOT / "docs" / "api-examples" / "plugin" / name).read_text(encoding="utf-8"))
    async with make_env(tmp_path / "h") as env:
        contract_world(Seeder(env.runtime))
        response = await env.request(ex["method"], ex["path"], body=ex["request"]["body"], headers=ex["request"]["headers"])
        assert response.status_code == ex["status"], response.text
        got = response.json()
        if ex["status"] >= 400:
            assert got["error"]["code"] == ex["response"]["error"]["code"]
            assert env.runtime.store.scalar("SELECT COUNT(*) FROM topics WHERE project_id IN ('proj_example_2', 'proj_example_3')") == 1
            return
        want = ex["response"]
        for key in ("title", "flight_no", "flight_code", "status", "archived", "agents", "default_recipient", "pending_count", "origin"):
            assert got["topic"][key] == want["topic"][key], key
        for key in ("seq", "author_kind", "text", "state", "recipients", "cleared", "error", "activities", "card"):
            assert got["message"][key] == want["message"][key], key
        if "attachments" in want["message"]:
            [attachment] = got["message"]["attachments"]
            [expected] = want["message"]["attachments"]
            assert attachment == {**expected, "id": attachment["id"]}
        assert [(d["recipient_profile"], d["state"]) for d in got["deliveries"]] == [
            (d["recipient_profile"], d["state"]) for d in want["deliveries"]]
        assert got["recipient_rule"] == want["recipient_rule"]
        await env.idle()


def test_t01_09_check_examples_script_passes():
    result = subprocess.run([sys.executable, "-I", str(REPO_ROOT / "scripts" / "check-examples.py")],
                            cwd=REPO_ROOT, capture_output=True, text=True, timeout=120)
    assert result.returncode == 0, result.stdout[-2000:] + result.stderr[-2000:]


# -- 기존 경로 불변(AC-08)의 보조 확인 ---------------------------------------------------------------------------------
@async_test
async def test_t01_09_existing_title_route_and_send_make_no_pending_mark(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        topic = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "기존 방식"}), 201)
        assert topic["status"] == "DEPARTED" and topic["title"] == "기존 방식"
        await env.ok(await env.post(f"/topics/{topic['id']}/messages", {"text": "기존 방식"}), 201)
        await env.idle()
        assert meta_keys(env, "topic_title_pending:") == []
        assert [m["text"] for m in await messages(env, topic["id"])][0] == "기존 방식"


@async_test
async def test_web_start_settings_reach_first_turn(hermes_home):
    node = shutil.which("node")
    if not node:
        pytest.skip("웹 요청 생성에 Node가 필요하다")
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        script = REPO_ROOT / "plugin/tests/webapp/start-settings.mjs"
        request = json.loads(subprocess.check_output([node, str(script), pid], timeout=15))
        assert request["method"] == "POST"
        assert request["path"] == f"/api/plugins/hejo_app/projects/{pid}/topics/start"
        model = {"provider": "example-provider", "id": "model-example-2"}
        assert request["body"]["settings"] == {
            "mira": {"model": model, "reasoning": "High", "permission": "Bypass"}
        }
        await env.ok(await env.request(**request), 201)
        await env.idle()
        calls = [(name, args) for name, args in env.fake.calls if name in ("apply_settings", "run_turn")]
        assert [(name, args["profile"]) for name, args in calls] == [
            ("apply_settings", "mira"), ("run_turn", "mira")
        ]
        assert calls[0][1]["settings"] == RunnerSettings(model=ModelRef(**model), reasoning="high", yolo=True)


@async_test
async def test_start_settings_first_turn_per_recipient_and_retry(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        model = {"provider": "example-provider", "id": "model-example-2"}
        body = {"text": "첫 글", "to": ["atlas", "mira"], "client_message_id": "first",
                "settings": {"atlas": {"model": model, "reasoning": "Max", "permission": "Bypass"},
                             "mira": {"reasoning": "Low", "permission": "Plan"}}}
        original = env.fake.list_models

        def list_models(profile):
            assert not env.runtime.store.conn.in_transaction
            return original(profile)

        monkeypatch.setattr(env.fake, "list_models", list_models)
        first, second = await asyncio.gather(start(env, pid, body), start(env, pid, body))
        result = await env.ok(first, 201)
        assert await env.ok(second, 201) == result
        await env.idle()
        for profile, expected in {
            "atlas": RunnerSettings(model=ModelRef(**model), reasoning="max", yolo=True),
            "mira": RunnerSettings(reasoning="low"),
        }.items():
            calls = [(name, c) for name, c in env.fake.calls
                     if name in ("apply_settings", "run_turn") and c["profile"] == profile]
            assert [name for name, _ in calls] == ["apply_settings", "run_turn"]
            assert calls[0][1]["settings"] == expected
        retry = {**body, "settings": {"atlas": {"reasoning": "Medium"}}}
        assert await env.ok(await start(env, pid, retry), 201) == result
        tid = result["topic"]["id"]
        saved = await env.ok(await env.get(f"/topics/{tid}/agents/atlas/settings"))
        assert saved["reasoning"]["value"] == "Max"
        await env.ok(await start(env, pid, {"text": "기본", "to": body["to"]}), 201)
        await env.idle()
        assert len(env.fake.calls_of("apply_settings")) == 2


@async_test
async def test_start_settings_rejections_write_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await make_project(env)
        env.fake.models["mira"] = [ModelOption("outside", "one", "A", external=True)]
        before = snapshot(env)
        for settings, code, field in [
            (None, "invalid_request", "settings"),
            ({"atlas": {"reasoning": "High"}}, "invalid_value", "settings"),
            ({"mira": {"reasoning": None}}, "invalid_value", "reasoning"),
            ({"mira": {"model": None}}, "invalid_value", "model"),
            ({"mira": {"permission": None}}, "invalid_value", "permission"),
            ({"mira": {"model": {"provider": "outside", "id": "missing"}}}, "invalid_value", "model"),
            ({"mira": {"model": {"provider": "outside", "id": "one"}}}, "invalid_value", "model"),
            ({"mira": {"unexpected": True}}, "unsupported_setting", None),
        ]:
            response = await start(env, pid, {"text": "글", "secret": True, "client_message_id": "key", "settings": settings})
            assert response.status_code == 400
            error = response.json()["error"]
            assert error["code"] == code
            if field:
                assert error["details"]["field"] == field
            assert snapshot(env) == before


@pytest.mark.parametrize("kind", ["finance", "artifact", "secret", "head"])
@async_test
async def test_start_settings_special_topics(hermes_home, kind):
    async with make_env(hermes_home) as env:
        if kind == "head":
            revision = (await env.ok(await env.get("/head")))["revision"]
            await env.ok(await env.put("/head", {"profile": "mira", "revision": revision}))
        pid = await assign(env, "mira") if kind == "finance" else await make_project(env)
        extra = {"finance": {"finance_context": {"month": "2026-01", "page": "ledger"}},
                 "artifact": {"artifact_context": {"mode": "create"}}, "secret": {"secret": True}, "head": {}}[kind]
        await env.ok(await start(env, pid, {"text": "정리", "settings": {"mira": {"reasoning": "High"}}, **extra}), 201)
        await env.idle()
        assert env.fake.calls_of("apply_settings")[0]["settings"].reasoning == "high"
        assert env.fake.calls_of("run_turn")[0]["profile"] == "mira"
