"""고객 카드 대기를 `HOLDING`으로(hejo-v1-4 인계서 8절 T-P1~T-P8, T-P10, T-P11, customer-waits AC-1.1~1.4).

**고객 카드 대기**(계약 8절) 가운데 카드가 주제의 마지막 메시지(가장 큰 seq)인 1번을 본다. 사장이 글을 쓴 뒤에도 처리되지 않은
2번은 `test_customer_wait_return.py`가 본다. 임시 HERMES_HOME과 대역(`FakeCustomerSessions`·`FakeHermes`)으로만 돈다.
"""

from __future__ import annotations

import json
from typing import Any

import pytest

from fake_customers import card_board
from fake_hermes import Approval, Complete, Delta, Gate, Wait
from harness import async_test, make_env, settle, wait_for
from hejo_app.constants import CUSTOMER_CARD_ASK_LABELS, PENDING_MAX_ITEMS
from seed import Seeder

APPROVE = ("승인", "거절", "의견", "종결")  # 승인 카드의 버튼(team-kit customer_card 모양)
OPINION = ("의견", "종결")  # 답변 방향을 묻는 의견 카드의 버튼
both_cards = pytest.mark.parametrize("buttons", [APPROVE, OPINION], ids=["approve", "opinion"])
T0 = 1767225600.0  # 2026-01-01T00:00:00Z(시험 시계 시작 = 연결 시각)


def sid(n: int, source: str = "instagram") -> str:
    return f"{source}_{n:032d}"


def at(seconds: float) -> float:
    return T0 + seconds


async def connect(env, *, name: str = "고객 문의", members=("mira", "atlas"), lead: str | None = "mira",
                  profile: str = "mira") -> tuple[str, str]:
    body: dict[str, Any] = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    project = await env.ok(await env.post("/projects", body), 201)
    await env.ok(await env.put(f"/projects/{project['id']}/customer-channel", {"profile": profile, "sources": ["instagram", "naver_talk"]}))
    return project["id"], project["workspace_path"]


def events_after(env, seq: int = 0) -> list[Any]:
    return env.runtime.bus.replay_after(seq)


async def topic_of(env, tid: str) -> dict[str, Any]:
    return await env.ok(await env.get(f"/topics/{tid}"))


async def only_topic(env, pid: str) -> dict[str, Any]:
    items = (await env.ok(await env.get(f"/projects/{pid}/topics", limit=100, include_archived="true")))["items"]
    assert len(items) == 1
    return items[0]


async def members_of(env, pid: str) -> dict[str, str]:
    project = await env.ok(await env.get(f"/projects/{pid}"))
    return {m["profile"]: m["status"] for m in project["members"]}


async def departed_today(env) -> int:
    return (await env.ok(await env.get("/summary")))["departed_today"]


async def pending(env, **query) -> dict[str, Any]:
    return await env.ok(await env.get("/pending", **query))


def card_entry(topic: dict[str, Any]) -> dict[str, str]:
    return {"project_id": topic["project_id"], "topic_id": topic["id"], "created_at": topic["created_at"]}


async def holding_topic(env, buttons: tuple[str, ...] = APPROVE) -> tuple[str, str, str]:
    """고객 주제 하나를 글 행으로 만든 뒤(DEPARTED) 답을 기다리는 카드를 가져와 HOLDING으로 만든다. (project_id, topic_id, workspace)."""
    pid, ws = await connect(env)
    env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
    env.customers.add_text("mira", sid(1), "고객 A님이 배송 일정을 문의했어요.", uid="u-text", ts=at(10))
    await env.runtime.customers.run_once()
    env.customers.add_card("mira", sid(1), card_board("카드", next_buttons=buttons), uid="u-card", ts=at(20))
    await env.runtime.customers.run_once()
    tid = (await only_topic(env, pid))["id"]
    assert (await topic_of(env, tid))["status"] == "HOLDING"
    return pid, tid, ws


def test_ask_labels_constant():
    assert CUSTOMER_CARD_ASK_LABELS == ("승인", "의견")


# -- T-P1 (AC-01) -------------------------------------------------------------------------------------------------
@both_cards
@async_test
async def test_tp1_waiting_card_makes_topic_project_and_author_holding_and_moves_counts(tmp_path, buttons):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_text("mira", sid(1), "고객 A님이 문의했어요.", uid="u-text", ts=at(10))
        await env.runtime.customers.run_once()
        before = (await env.ok(await env.get(f"/projects/{pid}/topics")))["counts"]
        tid = (await only_topic(env, pid))["id"]
        assert (await topic_of(env, tid))["status"] == "DEPARTED"

        env.customers.add_card("mira", sid(1), card_board("카드", next_buttons=buttons), uid="u-card", ts=at(20))
        await env.runtime.customers.run_once()

        topic = await topic_of(env, tid)
        assert topic["status"] == "HOLDING" and topic["pending_count"] == 0
        assert (await env.ok(await env.get(f"/projects/{pid}")))["status"] == "HOLDING"
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}
        listed = await pending(env)
        assert listed["card_topics"] == [card_entry(topic)] and listed["items"] == []
        after = (await env.ok(await env.get(f"/projects/{pid}/topics")))["counts"]
        assert after["active"] == before["active"] + 1 and after["done"] == before["done"] - 1
        active = [t["id"] for t in (await env.ok(await env.get(f"/projects/{pid}/topics", filter="active")))["items"]]
        done = [t["id"] for t in (await env.ok(await env.get(f"/projects/{pid}/topics", filter="done")))["items"]]
        assert tid in active and tid not in done


# -- T-P2 (AC-02) -------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", ["close_only_card", "empty_next_card", "text_only", "unreadable_board"])
@async_test
async def test_tp2_last_message_that_asks_nothing_is_departed(tmp_path, case):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("승인 대기", next_buttons=APPROVE), uid="u-first", ts=at(10))
        if case == "close_only_card":
            env.customers.add_card("mira", sid(1), card_board("검토", next_buttons=("종결",)), uid="u-last", ts=at(20))
        elif case == "empty_next_card":
            env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u-last", ts=at(20))
        elif case == "text_only":
            env.customers.add_text("mira", sid(1), "고객 A님이 다시 문의했어요.", uid="u-last", ts=at(20))
        else:
            env.customers.add_card("mira", sid(1), arguments="{not json", uid="u-last", ts=at(20))
        await env.runtime.customers.run_once()
        topic = await only_topic(env, pid)
        assert topic["status"] == "DEPARTED"


@async_test
async def test_tp2_labels_match_exactly_and_odd_next_values_do_not_raise(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, tid, _ws = await holding_topic(env)
        store = env.runtime.store
        for nxt, status in (
            ([{"label": "의견"}, ["승인"], None, 1], "DEPARTED"), (["의견 ", "승인하기"], "DEPARTED"), ("의견", "DEPARTED"), (None, "DEPARTED"),
            ([{"label": "종결"}, None, "의견"], "HOLDING"),
        ):
            card = json.dumps({**card_board("카드"), "next": nxt}, ensure_ascii=False)
            store.run("UPDATE messages SET card = ? WHERE topic_id = ? AND card IS NOT NULL", (card, tid))
            assert (await topic_of(env, tid))["status"] == status, nxt


@async_test
async def test_tp2_user_message_after_approval_card_is_not_holding(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        seq = int(env.runtime.store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id = ?", (tid,)))
        Seeder(env.runtime).user_message("msg_after_card", tid, seq + 1, "승인", ["mira"], created_at="2026-01-01T00:01:00Z")
        assert (await topic_of(env, tid))["status"] != "HOLDING"


# -- T-P3 (AC-03) -------------------------------------------------------------------------------------------------
@async_test
async def test_tp3_event_order_when_import_makes_card_waiting(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_text("mira", sid(1), "고객 A님이 문의했어요.", uid="u-text", ts=at(10))
        await env.runtime.customers.run_once()
        tid = (await only_topic(env, pid))["id"]
        seq = env.runtime.bus.last_seq

        env.customers.add_card("mira", sid(1), card_board("승인 대기", next_buttons=APPROVE), uid="u-card", ts=at(20))
        await env.runtime.customers.run_once()
        events = events_after(env, seq)
        assert [e.type for e in events] == ["message.created", "agent.status", "topic.updated"]
        message, agent, topic = events
        assert message.data["topic_id"] == tid
        assert (agent.data["status"], agent.data["previous"], agent.data["profile"]) == ("HOLDING", "STANDBY", "mira")
        assert topic.data["reason"] == "status" and topic.data["previous_status"] == "DEPARTED"
        assert topic.data["topic"]["status"] == "HOLDING" and topic.data["takeoff"] is False


# -- T-P4 (AC-04) -------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("buttons,text", [(APPROVE, "승인"), (OPINION, "의견"), (OPINION, "종결")], ids=["approve", "opinion", "close"])
@async_test
async def test_tp4_answering_boards_then_departs_with_takeoff_and_later_buttonless_card_changes_nothing(tmp_path, buttons, text):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env, buttons)
        env.fake.bind_session(sid(1), "mira")
        gate = Gate()
        env.fake.script("mira", Wait(gate), Delta("답장을 보냈어요."), Complete())
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": text}), 201)
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id = ? AND state = 'running'", (tid,)) == 1)
        await settle(env)
        assert (await topic_of(env, tid))["status"] == "BOARDING"

        seq = env.runtime.bus.last_seq
        gate.open()
        await env.idle()
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        departed = [e for e in events_after(env, seq) if e.type == "topic.updated" and e.data["topic"]["status"] == "DEPARTED"]
        assert len(departed) == 1 and departed[0].data["takeoff"] is True

        seq = env.runtime.bus.last_seq
        env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u-sent", ts=at(60))
        await env.runtime.customers.run_once()
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        assert [e for e in events_after(env, seq) if e.type == "topic.updated" and e.data["reason"] == "status"] == []


@async_test
async def test_sending_to_card_waiting_topic_emits_agent_status_before_boarding(tmp_path):
    """계약 11.4절 2항(hejo-v1-4): 카드 대기뿐인 HOLDING이 사용자 메시지로 풀리면 agent.status가 topic.updated(BOARDING)보다 먼저."""
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        env.fake.bind_session(sid(1), "mira")
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("보냈어요."))
        seq = env.runtime.bus.last_seq
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await wait_for(lambda: any(e.type == "topic.updated" for e in events_after(env, seq)))
        events = [e for e in events_after(env, seq) if e.type in ("agent.status", "topic.updated")]
        assert [e.type for e in events][:2] == ["agent.status", "topic.updated"]
        assert (events[0].data["profile"], events[0].data["previous"], events[0].data["status"]) == ("mira", "HOLDING", "BOARDING")
        assert events[1].data["topic"]["status"] == "BOARDING" and events[1].data["previous_status"] == "HOLDING"
        gate.open()
        await env.idle()


# -- T-P5 (AC-05) -------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("buttons,released_by", [(APPROVE, "text"), (OPINION, "buttonless_card")])
@async_test
async def test_tp5_import_from_holding_to_departed_is_not_a_takeoff(tmp_path, buttons, released_by):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env, buttons)
        departed_before = await departed_today(env)
        rows_before = env.runtime.store.scalar("SELECT COUNT(*) FROM topic_departures")
        seq = env.runtime.bus.last_seq

        if released_by == "text":
            env.customers.add_text("mira", sid(1), "고객 A님이 다시 문의했어요.", uid="u-next", ts=at(30))
        else:
            env.customers.add_card("mira", sid(1), card_board("자동 전송", next_buttons=()), uid="u-next", ts=at(30))
        await env.runtime.customers.run_once()
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        updates = [e for e in events_after(env, seq) if e.type == "topic.updated"]
        assert len(updates) == 1 and updates[0].data["topic"]["status"] == "DEPARTED" and updates[0].data["takeoff"] is False
        assert await departed_today(env) == departed_before
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_departures") == rows_before


# -- T-P6 (AC-06) -------------------------------------------------------------------------------------------------
@async_test
async def test_tp6_approval_card_during_delivery_is_holding_and_stays_holding_without_takeoff(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_text("mira", sid(1), "고객 A님이 문의했어요.", uid="u-text", ts=at(10))
        await env.runtime.customers.run_once()
        tid = (await only_topic(env, pid))["id"]
        env.fake.bind_session(sid(1), "mira")
        gate = Gate()
        env.fake.script("mira", Wait(gate), Delta("초안을 다시 만들었어요."), Complete())
        seq = env.runtime.bus.last_seq
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "다시 써 줘"}), 201)
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id = ? AND state = 'running'", (tid,)) == 1)
        await settle(env)
        assert (await topic_of(env, tid))["status"] == "BOARDING"

        env.customers.add_card("mira", sid(1), card_board("승인 대기", next_buttons=APPROVE), uid="u-card", ts=at(30))
        await env.runtime.customers.run_once()
        assert (await topic_of(env, tid))["status"] == "HOLDING"

        gate.open()
        await env.idle()
        assert (await topic_of(env, tid))["status"] == "HOLDING"
        assert [e for e in events_after(env, seq) if e.type == "topic.updated" and e.data["takeoff"]] == []


# -- T-P7 (AC-07) -------------------------------------------------------------------------------------------------
@both_cards
@async_test
async def test_tp7_waiting_topic_refuses_delete_but_archives_and_unarchives(tmp_path, buttons):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env, buttons)

        seq = env.runtime.bus.last_seq
        refused = await env.delete(f"/topics/{tid}")
        assert refused.status_code == 409 and refused.json()["error"]["code"] == "topic_busy"
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}

        archived = await env.ok(await env.post(f"/topics/{tid}/archive"))
        assert archived["status"] == "HOLDING" and archived["archived"] is True
        assert await members_of(env, pid) == {"mira": "STANDBY", "atlas": "STANDBY"}
        events = events_after(env, seq)
        assert [e.type for e in events] == ["agent.status", "topic.updated"]
        assert (events[0].data["profile"], events[0].data["status"]) == ("mira", "STANDBY")
        assert events[1].data["reason"] == "archived" and events[1].data["takeoff"] is False

        seq = env.runtime.bus.last_seq
        await env.ok(await env.post(f"/topics/{tid}/unarchive"))
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}
        events = events_after(env, seq)
        assert [e.type for e in events] == ["agent.status", "topic.updated"]
        assert events[0].data["status"] == "HOLDING" and events[1].data["reason"] == "unarchived"


# -- T-P8 (AC-08) -------------------------------------------------------------------------------------------------
@async_test
async def test_tp8_pending_card_topics_order_filters_archive_and_both_lists(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("A 승인 대기", next_buttons=APPROVE), uid="a1", ts=at(10))
        await env.runtime.customers.run_once()
        env.clock.advance(10)  # B가 A보다 늦게 만들어진다
        env.customers.add_session("mira", sid(2), cwd=ws, title="고객 B")
        env.customers.add_card("mira", sid(2), card_board("B 승인 대기", next_buttons=APPROVE), uid="b1", ts=at(20))
        await env.runtime.customers.run_once()
        tid_a = env.runtime.store.scalar("SELECT id FROM topics WHERE origin_session_id = ?", (sid(1),))
        tid_b = env.runtime.store.scalar("SELECT id FROM topics WHERE origin_session_id = ?", (sid(2),))
        a, b = await topic_of(env, tid_a), await topic_of(env, tid_b)
        assert a["created_at"] < b["created_at"]

        listed = await pending(env)
        assert listed["card_topics"] == [card_entry(a), card_entry(b)]
        assert listed["items"] == [] and listed["count"] == 0 and listed["truncated"] is False

        # A에 새 승인 카드가 더 들어와 A의 카드가 B의 카드보다 늦어져도 순서는 [A, B]
        env.customers.add_card("mira", sid(1), card_board("A 새 초안", next_buttons=APPROVE), uid="a2", ts=at(40))
        await env.runtime.customers.run_once()
        assert (await pending(env))["card_topics"] == [card_entry(a), card_entry(b)]

        assert (await pending(env, kind="approval"))["card_topics"] == []
        other = await env.ok(await env.post("/projects", {"name": "다른 프로젝트", "members": ["nova"]}), 201)
        assert (await pending(env, project_id=other["id"]))["card_topics"] == []
        assert (await pending(env, project_id=pid))["card_topics"] == [card_entry(a), card_entry(b)]
        assert (await pending(env, topic_id=tid_b))["card_topics"] == [card_entry(b)]

        await env.ok(await env.post(f"/topics/{tid_a}/archive"))
        assert (await pending(env))["card_topics"] == [card_entry(b)]

        # 허락 대기와 카드 대기가 함께 있는 주제(B)는 items와 card_topics 양쪽에 나온다
        env.fake.bind_session(sid(2), "mira")
        env.fake.script("mira", Approval(), Complete("보냈어요."))
        await env.ok(await env.post(f"/topics/{tid_b}/messages", {"text": "보내 줘"}), 201)
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE topic_id = ? AND state = 'pending'", (tid_b,)) == 1)
        env.customers.add_card("mira", sid(2), card_board("B 새 초안", next_buttons=APPROVE), uid="b2", ts=at(60))
        await env.runtime.customers.run_once()
        both = await pending(env)
        assert [i["topic_id"] for i in both["items"]] == [tid_b] and both["count"] == 1
        assert both["card_topics"] == [card_entry(b)]
        await env.ok(await env.post(f"/pending/{both['items'][0]['id']}/respond", {"choice": "allow_once"}))
        await env.idle()


# -- T-P10 (AC-14) ------------------------------------------------------------------------------------------------
async def archived_holding_topic(env) -> tuple[str, str]:
    """승인 카드가 마지막인 고객 주제를 보관한다(연결 프로필 STANDBY)."""
    pid, tid, _ws = await holding_topic(env)
    await env.ok(await env.post(f"/topics/{tid}/archive"))
    assert (await members_of(env, pid))["mira"] == "STANDBY"
    return pid, tid


@async_test
async def test_tp10_revive_with_text_row_event_order(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await archived_holding_topic(env)
        departed_before = await departed_today(env)
        seq = env.runtime.bus.last_seq
        env.customers.add_text("mira", sid(1), "고객 A님이 다시 문의했어요.", uid="u-again", ts=at(60))
        await env.runtime.customers.run_once()
        events = events_after(env, seq)
        assert [e.type for e in events] == ["agent.status", "topic.updated", "message.created", "agent.status", "topic.updated"]
        up, unarchived, _message, down, status = events
        assert (up.data["status"], up.data["previous"]) == ("HOLDING", "STANDBY")
        assert unarchived.data["reason"] == "unarchived" and unarchived.data["topic"]["status"] == "HOLDING"
        assert unarchived.data["takeoff"] is False
        assert (down.data["status"], down.data["previous"]) == ("STANDBY", "HOLDING")
        assert status.data["reason"] == "status" and status.data["topic"]["status"] == "DEPARTED" and status.data["takeoff"] is False
        assert await departed_today(env) == departed_before


@async_test
async def test_tp10_revive_with_approval_card_keeps_holding_without_more_status_events(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await archived_holding_topic(env)
        seq = env.runtime.bus.last_seq
        env.customers.add_card("mira", sid(1), card_board("새 초안", next_buttons=APPROVE), uid="u-again", ts=at(60))
        await env.runtime.customers.run_once()
        events = events_after(env, seq)
        assert [e.type for e in events] == ["agent.status", "topic.updated", "message.created"]
        assert events[0].data["status"] == "HOLDING"
        assert events[1].data["reason"] == "unarchived" and events[1].data["topic"]["status"] == "HOLDING"


# -- T-P11 (AC-08) ------------------------------------------------------------------------------------------------
@async_test
async def test_tp11a_same_created_at_orders_by_topic_id(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        for n in (1, 2):  # 같은 주기 = 고정 시계의 같은 시각에 두 주제가 만들어진다
            env.customers.add_session("mira", sid(n), cwd=ws, title=f"고객 {n}", with_card=True)
        await env.runtime.customers.run_once()
        rows = env.runtime.store.all("SELECT id, created_at FROM topics WHERE project_id = ?", (pid,))
        assert len(rows) == 2 and rows[0]["created_at"] == rows[1]["created_at"]
        expected = sorted(r["id"] for r in rows)
        assert [c["topic_id"] for c in (await pending(env))["card_topics"]] == expected


async def make_card_topics(env, count: int, *, batch: int) -> tuple[str, list[str]]:
    """대역 고객 세션으로 카드 대기 주제를 `count`개 만든다(`batch`개마다 시계를 1초 옮겨 created_at이 섞이게). 기대 순서의 id 목록."""
    pid, ws = await connect(env)
    made = 0
    while made < count:
        for _ in range(min(batch, count - made)):
            made += 1
            env.customers.add_session("mira", sid(made), cwd=ws, title=f"고객 {made}", with_card=True)
        await env.runtime.customers.run_once()
        env.clock.advance(1)
    rows = env.runtime.store.all("SELECT id, created_at FROM topics WHERE project_id = ?", (pid,))
    assert len(rows) == count
    return pid, [r["id"] for r in sorted(rows, key=lambda r: (r["created_at"], r["id"]))]


@async_test
async def test_tp11b_exactly_max_card_topics_is_not_truncated(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, expected = await make_card_topics(env, PENDING_MAX_ITEMS, batch=100)
        listed = await pending(env)
        assert len(listed["card_topics"]) == PENDING_MAX_ITEMS == 200
        assert [c["topic_id"] for c in listed["card_topics"]] == expected
        assert listed["truncated"] is False


@async_test
async def test_tp11c_one_more_than_max_is_truncated_to_the_first_200(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, expected = await make_card_topics(env, PENDING_MAX_ITEMS + 1, batch=101)
        listed = await pending(env)
        ids = [c["topic_id"] for c in listed["card_topics"]]
        assert ids == expected[:PENDING_MAX_ITEMS]
        assert expected[PENDING_MAX_ITEMS] not in ids
        assert listed["truncated"] is True and listed["items"] == [] and listed["count"] == 0
