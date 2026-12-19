"""10단계 발견·가져오기(계약 6절 '고객 채널', 11.4절 10항): 가짜 고객 세션 읽기(`FakeCustomerSessions`)로 로직 전체를 덮는다.

실제 `hermes_state`·`conduit_chat`을 쓰는 시험은 `test_stage10_real_library.py`(라이브러리가 있을 때만)다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import threading
from typing import Any

import pytest

from fake_customers import FakeCustomerSessions, card_board
from harness import async_test, make_env, shape_diff
from hejo_app.constants import CUSTOMER_CARD_UNREADABLE_TEXT
from hejo_app.customer_channel import parse_board, topic_title
from hejo_app.runner import CustomerSession, CustomerSessionsUnavailable
from seed import EXAMPLES

PLUGIN_EXAMPLES = EXAMPLES / "plugin"


def sid(n: int, source: str = "instagram") -> str:
    return f"{source}_{n:032d}"


def example(name: str) -> dict[str, Any]:
    return json.loads((PLUGIN_EXAMPLES / name).read_text(encoding="utf-8"))


async def connect(env, *, name: str = "고객 문의", members=("mira", "atlas"), lead: str | None = "mira",
                  profile: str = "mira", sources=("instagram", "naver_talk")) -> tuple[str, str]:
    """프로젝트를 만들고 고객 채널을 연결한다. (project_id, workspace_path)."""
    body: dict[str, Any] = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    project = await env.ok(await env.post("/projects", body), 201)
    await env.ok(await env.put(f"/projects/{project['id']}/customer-channel", {"profile": profile, "sources": list(sources)}))
    return project["id"], project["workspace_path"]


def events_after(env, seq: int = 0) -> list[Any]:
    return env.runtime.bus.replay_after(seq)


async def topics_of(env, pid: str, **query) -> list[dict[str, Any]]:
    return (await env.ok(await env.get(f"/projects/{pid}/topics", limit=100, **query)))["items"]


async def messages_of(env, tid: str) -> list[dict[str, Any]]:
    return (await env.ok(await env.get(f"/topics/{tid}/messages", limit=100)))["items"]


# -- 발견 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_source_removed_while_reading_is_not_imported(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, workspace = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=workspace, with_card=True)
        path = f"/projects/{pid}/customer-channel"
        read = env.customers.read_history
        loop = asyncio.get_running_loop()
        ready, resume = asyncio.Event(), threading.Event()

        def delayed(*args):
            result = read(*args)
            loop.call_soon_threadsafe(ready.set)
            assert resume.wait(10)
            return result

        monkeypatch.setattr(env.customers, "read_history", delayed)
        sync = asyncio.create_task(env.runtime.customers.run_once())
        try:
            await asyncio.wait_for(ready.wait(), 5)
            await env.ok(await env.put(path, {"profile": "mira", "sources": ["naver_talk"]}))
        finally:
            resume.set()
            stats = await sync
        assert stats.topics == stats.messages == 0
        assert await topics_of(env, pid) == []
        await env.ok(await env.put(path, {"profile": "mira", "sources": ["instagram"]}))
        stats = await env.runtime.customers.run_once()
        assert stats.topics == stats.messages == 1


@async_test
async def test_discovery_creates_one_customer_topic_per_session_bound_to_the_profile_session(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        env.customers.add_session("mira", sid(2, "naver_talk"), source="naver_talk", cwd=ws, title="톡톡 · 고객 B", with_card=True)
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 2 and stats.messages == 2

        topics = await topics_of(env, pid)
        assert [t["title"] for t in topics] == ["톡톡 · 고객 B", "고객 A"]  # 편명 내림차순 = 문의 순서대로 부여
        assert [t["flight_no"] for t in topics] == [2, 1]
        first = topics[1]
        assert first["origin"] == {"kind": "customer", "source": "instagram", "hermes_session_id": sid(1)}
        # 마지막 메시지가 승인 카드(`with_card`의 기본 보드)라서 고객 카드 대기 → HOLDING(hejo-v1-4, 계약 8절)
        assert first["agents"] == ["mira"] and first["status"] == "HOLDING" and first["archived"] is False
        assert first["default_recipient"] == {"profile": "mira", "reason": "last_responder"}  # 같은 주기에 카드를 가져와 마지막 답 직원이 정해졌다
        assert (await env.ok(await env.get(f"/projects/{pid}")))["topic_count"] == 2

        # (주제, 직원) 세션을 연결 프로필·뿌리 id로 미리 묶었고, HEJO가 새 Hermes 세션을 열지 않았다
        rows = env.runtime.store.all("SELECT profile, hermes_session_id, cwd FROM topic_sessions ORDER BY seq")
        assert [(r["profile"], r["hermes_session_id"]) for r in rows] == [("mira", sid(1)), ("mira", sid(2, "naver_talk"))]
        assert all(r["cwd"] == ws for r in rows)
        assert env.fake.calls_of("open_session") == []


@async_test
async def test_second_cycle_does_not_duplicate_and_new_sessions_get_the_next_flight_number(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        await env.runtime.customers.run_once()
        seq = env.runtime.bus.last_seq
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and env.runtime.bus.last_seq == seq  # 이벤트도 다시 나가지 않는다
        env.customers.add_session("mira", sid(2), cwd=ws, title="고객 B", with_card=True)
        await env.runtime.customers.run_once()
        assert [t["flight_no"] for t in await topics_of(env, pid)] == [2, 1]


@pytest.mark.parametrize("title, expected", [
    ("  고객 A  ", "고객 A"),
    (None, "고객 instagram 000000"),
    ("", "고객 instagram 000000"),
    ("   \n ", "고객 instagram 000000"),
    ("가" * 150, "가" * 120),
    ("  " + "나" * 130 + "  ", "나" * 120),
])
@async_test
async def test_topic_title_rules(tmp_path, title, expected):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(7), cwd=ws, title=title, with_card=True)
        await env.runtime.customers.run_once()
        assert [t["title"] for t in await topics_of(env, pid)] == [expected]


def test_fallback_title_uses_the_id_suffix_after_the_source_prefix():
    s = CustomerSession(id="naver_talk_abcdef0123456789", source="naver_talk", cwd=None, title=None)
    assert topic_title(s) == "고객 naver_talk abcdef"  # `<source>_` 접두를 뗀 나머지의 앞 6자
    assert topic_title(CustomerSession(id="xyz1234567", source="instagram")) == "고객 instagram xyz123"  # 접두가 없으면 id 앞 6자


@async_test
async def test_title_is_fixed_at_creation_and_hermes_title_changes_are_not_followed(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="처음 제목", with_card=True)
        await env.runtime.customers.run_once()
        env.customers.sessions["mira"][0] = CustomerSession(id=sid(1), source="instagram", cwd=ws, title="나중 제목")
        await env.runtime.customers.run_once()
        assert [t["title"] for t in await topics_of(env, pid)] == ["처음 제목"]


@async_test
async def test_sessions_outside_the_project_folder_or_sources_are_excluded(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env, sources=("instagram",))
        elsewhere = tmp_path / "elsewhere"
        elsewhere.mkdir()
        link = tmp_path / "link-to-workspace"
        link.symlink_to(ws)
        env.customers.add_session("mira", sid(1), cwd=ws, title="일치", with_card=True)
        env.customers.add_session("mira", sid(2), cwd=str(elsewhere), title="폴더 다름", with_card=True)
        env.customers.add_session("mira", sid(3), cwd=None, title="폴더 없음", with_card=True)
        env.customers.add_session("mira", sid(4), cwd="relative/path", title="상대 경로", with_card=True)
        env.customers.add_session("mira", sid(5), cwd=str(link), title="심볼릭 링크(실경로 같음)", with_card=True)
        env.customers.add_session("mira", sid(6, "naver_talk"), source="naver_talk", cwd=ws, title="출처 아님", with_card=True)
        env.customers.add_session("mira", sid(7), source="slack", cwd=ws, title="모르는 출처", with_card=True)
        await env.runtime.customers.run_once()
        assert sorted(t["title"] for t in await topics_of(env, pid)) == ["심볼릭 링크(실경로 같음)", "일치"]


@async_test
async def test_reader_returning_a_session_outside_sources_is_still_excluded(tmp_path):
    """읽기 구현이 출처 필터를 어겨도 `sources`에 없는 세션은 주제가 되지 않는다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env, sources=("instagram",))

        class Leaky(FakeCustomerSessions):
            def list_root_sessions(self, profile, sources):
                with self._lock:
                    return list(self.sessions.get(profile, []))

        leaky = Leaky()
        leaky.add_session("mira", sid(1, "naver_talk"), source="naver_talk", cwd=ws, title="톡톡", with_card=True)
        env.runtime.customers.reader = leaky
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []


@async_test
async def test_a_session_that_already_has_a_topic_in_any_project_is_skipped(tmp_path):
    async with make_env(tmp_path / "h") as env:
        first, ws1 = await connect(env, name="첫째", members=("mira",), profile="mira")
        second, ws2 = await connect(env, name="둘째", members=("atlas",), lead="atlas", profile="atlas")
        env.customers.add_session("mira", sid(1), cwd=ws1, title="고객 A", with_card=True)
        # 같은 세션 id가 둘째 프로젝트 연결 프로필의 읽기에서도 같은 폴더로 보인다고 해도(예외적 중복) 주제는 하나뿐이다
        env.customers.add_session("atlas", sid(1), cwd=ws2, title="고객 A", with_card=True)
        await env.runtime.customers.run_once()
        total = env.runtime.store.scalar("SELECT COUNT(*) FROM topics WHERE origin_session_id = ?", (sid(1),))
        assert total == 1
        assert len(await topics_of(env, first)) == 1 and await topics_of(env, second) == []


@async_test
async def test_user_archived_topic_is_not_recreated_and_revives_when_the_customer_writes_again(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("승인 대기"), uid="u1", ts=1767225660.0)
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        seq = env.runtime.bus.last_seq

        # 새 행이 없으면 보관된 채로 두고, 같은 세션의 주제를 새로 만들지도 않는다
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 0 and stats.revived == 0
        assert await topics_of(env, pid) == []
        archived = await topics_of(env, pid, include_archived="true")
        assert len(archived) == 1 and archived[0]["archived"] is True and env.runtime.bus.last_seq == seq

        # 고객이 다시 문의하면(새 대상 행) 보관 해제 + topic.updated(unarchived) 뒤에 새 메시지. 보관 당시 마지막이 승인 카드라
        # 보관 해제로 연결 프로필이 HOLDING으로 돌아오므로 agent.status가 먼저 나간다(hejo-v1-4, 11.4절 10항 (b))
        env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u2", ts=1767225700.0)
        stats = await env.runtime.customers.run_once()
        assert stats.revived == 1 and stats.messages == 1 and stats.topics == 0
        events = events_after(env, seq)
        assert [e.type for e in events][:3] == ["agent.status", "topic.updated", "message.created"]
        assert events[1].data["reason"] == "unarchived" and events[1].data["topic"]["archived"] is False
        assert (await env.ok(await env.get(f"/topics/{tid}")))["archived"] is False
        assert len(await topics_of(env, pid)) == 1


# -- 가져오기 ------------------------------------------------------------------------------------------------------
@async_test
async def test_cards_and_texts_are_imported_as_agent_messages_with_the_board_untouched(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        board = card_board("승인 대기")
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_text("mira", sid(1), "고객 A님이 배송 일정을 문의했어요.", uid="u0", ts=1767225630.0)
        env.customers.add_card("mira", sid(1), board, uid="u1", ts=1767225660.0)
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 2
        tid = (await topics_of(env, pid))[0]["id"]
        msgs = await messages_of(env, tid)
        assert [m["seq"] for m in msgs] == [1, 2]
        text_msg, card_msg = msgs
        assert text_msg["card"] is None and text_msg["text"] == "고객 A님이 배송 일정을 문의했어요."
        assert card_msg["card"] == board and card_msg["text"] == board["markdown"]
        for m in msgs:  # 가져온 직원 메시지의 표지(5절)
            assert (m["author_kind"], m["author_profile"], m["delivery_id"], m["state"], m["recipients"], m["error"]) == (
                "agent", "mira", None, "completed", None, None)
            assert m["created_at"] == m["completed_at"] and m["activities"] == [] and m["cleared"] is False
        assert text_msg["created_at"] == "2026-01-01T00:00:30Z" and card_msg["created_at"] == "2026-01-01T00:01:00Z"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["last_message_at"] == "2026-01-01T00:01:00Z"


@async_test
async def test_imported_messages_match_the_example_shapes_including_events(tmp_path):
    """예시(`messages-list-card`·`event-message-created-card`·`event-topic-updated-customer`)와 같은 모양이다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        sample = example("messages-list-card.json")["response"]["items"][1]
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), sample["card"], uid="u1", ts=1767225660.0)
        await env.runtime.customers.run_once()
        events = events_after(env)
        types = [e.type for e in events]
        # (a) 주제 만들기 (c) 가져오기 (d) 승인 카드라 고객 카드 대기: agent.status(HOLDING) → topic.updated(status, HOLDING). hejo-v1-4
        assert types == ["topic.updated", "message.created", "agent.status", "topic.updated"]
        created, message, agent, responder = events
        assert agent.data["status"] == "HOLDING" and agent.data["profile"] == "mira"
        assert created.data["reason"] == "created" and created.data["previous_status"] is None and created.data["takeoff"] is False
        assert created.data["topic"]["last_message_at"] is None
        assert shape_diff(example("event-topic-updated-customer.json")["data"], created.data) == []
        assert shape_diff(example("event-message-created-card.json")["data"], message.data) == []
        assert message.data["deliveries"] == []
        assert message.data["message"]["card"] == sample["card"] and message.data["message"]["text"] == sample["text"]
        assert responder.data["reason"] == "status" and responder.data["takeoff"] is False
        assert responder.data["topic"]["status"] == "HOLDING"
        assert responder.data["topic"]["default_recipient"] == {"profile": "mira", "reason": "last_responder"}
        # GET 목록의 같은 메시지도 예시의 키 집합과 같다
        tid = (await topics_of(env, pid))[0]["id"]
        listed = (await messages_of(env, tid))[0]
        assert shape_diff(sample, listed) == []


@async_test
async def test_event_order_per_cycle_and_responder_event_only_when_default_recipient_changes(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1", ts=1767225660.0)
        env.customers.add_card("mira", sid(1), card_board("b"), uid="u2", ts=1767225661.0)
        await env.runtime.customers.run_once()
        # 승인 카드라 고객 카드 대기가 된다: 새 메시지를 모두 낸 뒤 agent.status → topic.updated(hejo-v1-4)
        assert [e.type for e in events_after(env)] == ["topic.updated", "message.created", "message.created", "agent.status", "topic.updated"]
        seq = env.runtime.bus.last_seq
        env.customers.add_card("mira", sid(1), card_board("c"), uid="u3", ts=1767225662.0)
        await env.runtime.customers.run_once()
        # 이미 마지막 답 직원이 mira이고 이미 HOLDING이라 아무 상태도 바뀌지 않는다 → message.created만
        assert [e.type for e in events_after(env, seq)] == ["message.created"]


@async_test
async def test_without_a_lead_the_first_card_makes_the_connected_profile_the_default_recipient(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env, lead=None)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board(), uid="u1")
        await env.runtime.customers.run_once()
        assert (await topics_of(env, pid))[0]["default_recipient"] == {"profile": "mira", "reason": "last_responder"}


@async_test
async def test_imported_approval_card_makes_topic_and_card_author_holding_without_pending_items(tmp_path):
    """hejo-v1-4(AC-01·03·07): 마지막 메시지가 승인 카드면 주제·프로젝트·카드를 쓴 연결 프로필이 HOLDING. 대기 항목은 아니다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("승인 대기"), uid="u1")
        await env.runtime.customers.run_once()
        topic = (await topics_of(env, pid))[0]
        assert topic["status"] == "HOLDING" and topic["pending_count"] == 0  # 카드는 pending_count에 세지 않는다
        pending = await env.ok(await env.get("/pending"))
        assert pending["items"] == [] and pending["count"] == 0
        assert pending["card_topics"] == [{"project_id": pid, "topic_id": topic["id"], "created_at": topic["created_at"]}]
        project = await env.ok(await env.get(f"/projects/{pid}"))
        assert project["status"] == "HOLDING"
        assert {m["profile"]: m["status"] for m in project["members"]} == {"mira": "HOLDING", "atlas": "STANDBY"}
        types = [(e.type, e.data.get("reason")) for e in events_after(env)]
        assert types[-3:] == [("message.created", None), ("agent.status", None), ("topic.updated", "status")]
        assert events_after(env)[-1].data["takeoff"] is False
        assert (await env.ok(await env.get("/summary")))["departed_today"] == 0  # 가져오기는 이륙이 아니다


@async_test
async def test_only_customer_delivery_rows_are_imported_and_hejo_turn_rows_are_not(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_turn("mira", sid(1), "user", "승인")  # HEJO 턴의 사용자 글
        env.customers.add_turn("mira", sid(1), "assistant", "승인해서 답장을 보냈어요.")  # HEJO 턴의 답(이미 스트리밍으로 저장)
        env.customers.add_text("mira", sid(1), "알림 글", uid="u-note", delivery_id="dlv-note")
        env.customers.add_text("mira", sid(1), "표지 없는 직원 글", uid="u-x", delivery_id=None)
        env.customers.add_text("mira", sid(1), "", uid="u-empty")  # 본문이 비면 가져오지 않는다
        env.customers.add_text("mira", sid(1), None, uid="u-none")
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        assert [m["text"] for m in await messages_of(env, tid)] == ["알림 글"]


@async_test
async def test_rows_are_not_imported_twice_even_without_message_uid_and_across_cycles(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("a"), uid=None)  # message_uid 없음 → `id:<행 id>`가 키
        env.customers.add_text("mira", sid(1), "글", uid=None)
        await env.runtime.customers.run_once()
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        assert len(await messages_of(env, tid)) == 2
        keys = [r["hermes_message_uid"] for r in env.runtime.store.all("SELECT hermes_message_uid FROM messages ORDER BY seq")]
        assert all(k.startswith("id:") for k in keys) and len(set(keys)) == 2
        env.customers.add_card("mira", sid(1), card_board("b"), uid="new")
        await env.runtime.customers.run_once()
        assert len(await messages_of(env, tid)) == 3  # 새 행만 더해진다


@async_test
async def test_unreadable_boards_become_plain_messages_and_log_only_row_id_and_reason_code(tmp_path, caplog):
    secret = "비밀고객문장"
    bad = {
        "invalid_json": "{not json " + secret,
        "not_an_object": json.dumps([secret]),
        "invalid_cards": json.dumps({"cards": [], "next": [], "markdown": secret}),
        "invalid_next": json.dumps({"cards": [{"type": "composed"}], "next": "승인", "markdown": secret}),
        "invalid_markdown": json.dumps({"cards": [{"type": "composed"}], "next": [], "markdown": [secret]}),
    }
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        rows = {code: env.customers.add_card("mira", sid(1), arguments=arg, uid=f"u-{code}") for code, arg in bad.items()}
        with caplog.at_level(logging.DEBUG, logger="hejo_app"):
            await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        msgs = await messages_of(env, tid)
        assert [(m["text"], m["card"]) for m in msgs] == [(CUSTOMER_CARD_UNREADABLE_TEXT, None)] * 5
        for code, row in rows.items():
            assert any(f"행 {row.id}" in r.getMessage() and code in r.getMessage() for r in caplog.records), code
        assert secret not in caplog.text  # 원문은 기록하지 않는다
        assert secret not in json.dumps(msgs, ensure_ascii=False)  # 저장도 하지 않는다


def test_parse_board_defaults_and_boundaries():
    cards = [{"type": "composed", "sections": []}]
    assert parse_board(json.dumps({"cards": cards}))[0] == {"cards": cards, "next": [], "markdown": ""}  # next·markdown이 없으면 [] · ""
    assert parse_board({"cards": cards, "next": ["의견"], "markdown": "m"})[0] == {"cards": cards, "next": ["의견"], "markdown": "m"}  # 이미 풀린 사전도 받는다
    assert parse_board(json.dumps({"cards": cards, "unknown": 1}))[0] == {"cards": cards, "next": [], "markdown": ""}
    assert parse_board(None) == (None, "invalid_json")
    assert parse_board('"text"') == (None, "not_an_object")
    assert parse_board(json.dumps({"cards": None})) == (None, "invalid_cards")
    assert parse_board(json.dumps({"cards": cards, "next": None})) == (None, "invalid_next")
    assert parse_board(json.dumps({"cards": cards, "next": [1]})) == (None, "invalid_next")
    assert parse_board(json.dumps({"cards": cards, "markdown": None})) == (None, "invalid_markdown")


@async_test
async def test_tool_call_of_another_tool_is_treated_as_a_text_row(tmp_path):
    from hejo_app.runner import CustomerRow

    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.rows[("mira", sid(1))].append(CustomerRow(
            id=90, role="assistant", message_uid="u-other", content="다른 도구와 함께 온 글",
            tool_calls=({"id": "c1", "type": "function", "function": {"name": "other_tool", "arguments": "{}"}},),
            display_metadata={"customer_delivery_id": "d"}, timestamp=1767225600.0))
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        assert [(m["text"], m["card"]) for m in await messages_of(env, tid)] == [("다른 도구와 함께 온 글", None)]


@async_test
async def test_history_of_a_compressed_lineage_is_read_from_the_root_id_and_deduped(tmp_path):
    """압축 계보: 주제는 뿌리 id 하나로만 있고, 뿌리부터 tip까지의 기록(세그먼트 사이 같은 message_uid 중복 포함)을 한 번씩 가져온다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")  # 목록에는 뿌리만 보인다(계약 2절)
        env.customers.add_card("mira", sid(1), card_board("앞 세그먼트"), uid="u-a")
        env.customers.add_card("mira", sid(1), card_board("앞 세그먼트"), uid="u-a")  # 요약 뒤 세그먼트가 같은 uid 행을 다시 가짐
        env.customers.add_card("mira", sid(1), card_board("tip 세그먼트"), uid="u-b")
        await env.runtime.customers.run_once()
        topics = await topics_of(env, pid)
        assert len(topics) == 1 and topics[0]["origin"]["hermes_session_id"] == sid(1)
        assert len(await messages_of(env, topics[0]["id"])) == 2
        assert ("read_history", "mira", sid(1)) in env.customers.calls  # tip id가 아니라 뿌리 id로 읽는다


# -- 연결 끊기·다시 연결 ------------------------------------------------------------------------------------------
@async_test
async def test_disconnect_stops_discovery_but_keeps_topics_and_sending_works_reconnect_resumes_without_duplicates(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1")
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))

        env.customers.add_session("mira", sid(2), cwd=ws, title="고객 B", with_card=True)
        env.customers.add_card("mira", sid(1), card_board("b"), uid="u2")
        before = len(env.customers.calls)
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 0 and len(env.customers.calls) == before  # 읽지도 않는다
        assert len(await topics_of(env, pid)) == 1 and len(await messages_of(env, tid)) == 1  # 만든 주제·가져온 메시지는 그대로

        env.fake.bind_session(sid(1), "mira")
        sent = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)  # 글 보내기는 계속 된다
        assert sent["deliveries"][0]["recipient_profile"] == "mira"
        await env.idle()

        # 다시 연결하면 `connected_at`이 새로 정해진다(10단계 보완 1): 끊어 둔 동안의 행(시각 00:00:30)은 새 기준보다 앞이라 가져오지 않는다
        env.clock.advance(60)
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        env.customers.add_card("mira", sid(1), card_board("c"), uid="u3", ts=1767225700.0)  # 새 기준(00:01:00) 뒤의 행
        await env.runtime.customers.run_once()
        assert len(await topics_of(env, pid)) == 1  # 끊어 둔 동안의 세션(sid 2)은 연결 뒤의 고객 행이 없어 주제가 아니다
        msgs = [m["text"] for m in await messages_of(env, tid)]
        assert msgs.count(card_board("a")["markdown"]) == 1 and msgs.count(card_board("b")["markdown"]) == 0  # 이미 가져온 행은 중복 없이, 끊긴 동안 행은 없음
        assert msgs.count(card_board("c")["markdown"]) == 1


@async_test
async def test_changing_workspace_path_affects_only_later_discovery(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        await env.runtime.customers.run_once()
        new_ws = os.path.join(os.path.expanduser("~"), "Documents", "other")
        os.makedirs(new_ws)
        await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": new_ws}))
        env.customers.add_session("mira", sid(2), cwd=ws, title="옛 폴더 고객", with_card=True)
        env.customers.add_session("mira", sid(3), cwd=new_ws, title="새 폴더 고객", with_card=True)
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1")
        await env.runtime.customers.run_once()
        titles = sorted(t["title"] for t in await topics_of(env, pid))
        assert titles == ["고객 A", "새 폴더 고객"]  # 이미 묶인 주제는 그대로, 발견은 새 폴더 기준
        tid = next(t["id"] for t in await topics_of(env, pid) if t["title"] == "고객 A")
        assert len(await messages_of(env, tid)) == 2  # 묶인 주제의 가져오기는 계속 된다


@async_test
async def test_topics_of_a_previously_connected_profile_are_not_read_through_another_profile(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        await env.runtime.customers.run_once()
        imported = env.runtime.store.scalar("SELECT COUNT(*) FROM messages")
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "atlas", "sources": ["instagram"]}))
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1")
        before = len(env.customers.calls)
        await env.runtime.customers.run_once()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == imported  # 연결 프로필(atlas)의 세션이 아니므로 읽지 않는다
        assert {profile for _, profile, _ in env.customers.calls[before:]} == {"atlas"}


# -- 실패 가두기 ---------------------------------------------------------------------------------------------------
@async_test
async def test_unavailable_reader_skips_the_cycle_and_the_next_cycle_recovers(tmp_path, caplog):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1")
        env.customers.fail = CustomerSessionsUnavailable("db_locked")
        env.customers.fail_remaining = 2
        with caplog.at_level(logging.INFO, logger="hejo_app"):
            first = await env.runtime.customers.run_once()
            second = await env.runtime.customers.run_once()
        assert first.skipped == 1 and second.skipped == 1 and await topics_of(env, pid) == []
        warnings = [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING]
        assert len(warnings) == 1 and "db_locked" in warnings[0]  # 같은 사유는 한 번만 경고한다
        third = await env.runtime.customers.run_once()
        assert third.topics == 1 and third.messages == 1 and third.skipped == 0
        assert (await env.ok(await env.get("/health")))["plugin"] == "hejo_app"  # /health는 영향 없음


@async_test
async def test_unexpected_reader_error_in_one_project_does_not_block_others_or_the_next_cycle(tmp_path, caplog):
    secret = "비밀고객이름"
    async with make_env(tmp_path / "h") as env:
        first, ws1 = await connect(env, name="첫째", members=("mira",), profile="mira")
        second, ws2 = await connect(env, name="둘째", members=("atlas",), lead="atlas", profile="atlas")
        env.customers.add_session("mira", sid(1), cwd=ws1, title="고객 A", with_card=True)
        env.customers.add_session("atlas", sid(2), cwd=ws2, title="고객 B", with_card=True)
        real = env.customers.list_root_sessions

        def flaky(profile, sources):
            if profile == "mira":
                raise RuntimeError(f"읽기 오류 {secret}")
            return real(profile, sources)

        env.customers.list_root_sessions = flaky  # type: ignore[method-assign]
        with caplog.at_level(logging.DEBUG, logger="hejo_app"):
            stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.skipped == 1
        assert await topics_of(env, first) == [] and len(await topics_of(env, second)) == 1
        assert secret not in caplog.text and "RuntimeError" in caplog.text  # 예외 클래스 이름만 남긴다
        env.customers.list_root_sessions = real  # type: ignore[method-assign]
        await env.runtime.customers.run_once()
        assert len(await topics_of(env, first)) == 1


@async_test
async def test_history_failure_of_one_topic_does_not_block_other_topics(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        for n in (1, 2):
            env.customers.add_session("mira", sid(n), cwd=ws, title=f"고객 {n}")
            env.customers.add_card("mira", sid(n), card_board(f"c{n}"), uid=f"u{n}")
        # 발견: 기록을 읽지 못한 세션만 이번 주기에 건너뛰고(연결 뒤 고객 행을 확인할 수 없다) 다른 세션은 주제가 된다
        env.customers.fail_history_for = {sid(1)}
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 1 and stats.skipped == 1
        env.customers.fail_history_for = set()
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 1 and stats.skipped == 0
        # 가져오기: 이미 묶인 주제의 기록 읽기 실패도 다른 주제를 막지 않는다
        for n in (1, 2):
            env.customers.add_card("mira", sid(n), card_board(f"d{n}"), uid=f"v{n}", ts=1767225700.0)
        env.customers.fail_history_for = {sid(1)}
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 1 and stats.skipped == 1
        env.customers.fail_history_for = set()
        stats = await env.runtime.customers.run_once()
        assert stats.messages == 1 and stats.skipped == 0


@async_test
async def test_without_a_reader_nothing_happens(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.runtime.customers.reader = None
        stats = await env.runtime.customers.run_once()
        assert (stats.topics, stats.messages, stats.skipped) == (0, 0, 0)


# -- 로그 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_logs_never_contain_customer_names_titles_or_texts(tmp_path, caplog):
    name, text, title = "고객비밀이름", "비밀카드문장", "고객비밀제목"
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title=title)
        env.customers.add_session("mira", sid(2), cwd=ws, title=None)
        env.customers.add_card("mira", sid(1), card_board("승인 대기", markdown=f"{name} {text}"), uid="u1")
        env.customers.add_text("mira", sid(1), f"{name} {text}", uid="u2")
        env.customers.add_card("mira", sid(1), arguments=f"not json {name} {text}", uid="u3")
        env.customers.add_card("mira", sid(2), card_board(markdown=f"{text}"), uid="u4")
        with caplog.at_level(logging.DEBUG):
            await env.runtime.customers.run_once()
            env.customers.fail = CustomerSessionsUnavailable("db_error")
            await env.runtime.customers.run_once()
        assert caplog.records, "기록이 하나도 없으면 이 시험이 의미가 없다"
        joined = caplog.text
        for secret in (name, text, title):
            assert secret not in joined
        assert any(sid(1)[:8] in r.getMessage() for r in caplog.records)  # 세션은 id 앞 8자로 구별한다
        assert sid(1) not in joined  # 전체 id는 쓰지 않는다
