"""처리되지 않은 고객 카드가 '내 답 필요'로 돌아온다(계약 8절 **고객 카드 대기** 2번, 11.4절 10항 (f)).

사장의 글이 끝난 뒤 `CUSTOMER_RESULT_GRACE_SECONDS` 안에 결과 카드가 오지 않으면 다시 고객 카드 대기다. 임시 HERMES_HOME과
대역(`FakeCustomerSessions`·`FakeHermes`)으로만 돈다.
"""

from __future__ import annotations

from typing import Any

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, Wait
from harness import TestClock, async_test, make_env, settle
from hejo_app.constants import CUSTOMER_RESULT_GRACE_SECONDS, CUSTOMER_WAIT_RETURN_DAYS
from hejo_app.runner import CustomerSessionsUnavailable, HermesError
from seed import Seeder
from test_hv14_card_holding import (
    APPROVE, at, both_cards, card_entry, departed_today, events_after, holding_topic, members_of, pending, sid, topic_of,
)

GRACE = CUSTOMER_RESULT_GRACE_SECONDS
CARD_AT = 20  # `holding_topic`이 가져온 카드의 시각(연결 뒤 초)
LIFE = CUSTOMER_WAIT_RETURN_DAYS * 86400


async def send(env, tid: str, text: str = "승인", *script: Any, to: str = "mira") -> None:
    """사장의 글을 보내고 전달이 끝날 때까지 기다린다. `script`가 없으면 직원은 글로만 답한다."""
    env.fake.bind_session(sid(1), "mira")
    env.fake.script(to, *(script or (Delta("처리하지 못했어요."), Complete())))
    await env.ok(await env.post(f"/topics/{tid}/messages", {"text": text, "to": [to]}), 201)
    await env.idle()


async def cycle(env) -> list[Any]:
    """고객 채널을 한 주기 돌리고 그 주기가 낸 이벤트를 돌려준다."""
    seq = env.runtime.bus.last_seq
    await env.runtime.customers.run_once()
    return events_after(env, seq)


def go_to(env, seconds: float) -> None:
    """시험 시계를 연결 뒤 `seconds`초로 옮긴다."""
    env.clock.advance(at(seconds) - env.clock.now().timestamp())


def states(events: list[Any]) -> list[tuple[Any, ...]]:
    """상태 이벤트만 순서대로: ("agent", 직원, 상태) 또는 ("topic", 앞 상태, 상태, 이륙)."""
    out: list[tuple[Any, ...]] = []
    for e in events:
        if e.type == "agent.status":
            out.append(("agent", e.data["profile"], e.data["status"]))
        elif e.type == "topic.updated":
            out.append(("topic", e.data["previous_status"], e.data["topic"]["status"], e.data["takeoff"]))
    return out


RETURNED = [("agent", "mira", "HOLDING"), ("topic", "DEPARTED", "HOLDING", False)]
RELEASED = [("agent", "mira", "STANDBY"), ("topic", "HOLDING", "DEPARTED", False)]


async def returned_topic(env) -> tuple[str, str]:
    """사장이 답했지만 처리되지 않아 고객 카드 대기로 돌아온 주제(project_id, topic_id). 답한 뒤 돌아올 때까지 주기가 한 번도 돌지
    않은 경우다(읽기가 오래 걸리거나 맥이 잠든 때)."""
    pid, tid, _ws = await holding_topic(env)
    go_to(env, 100)
    await send(env, tid)
    env.clock.advance(GRACE)
    assert states(await cycle(env)) == RETURNED
    return pid, tid


# -- 돌아오기 ------------------------------------------------------------------------------------------------------
@both_cards
@async_test
async def test_unprocessed_answer_returns_after_the_grace(tmp_path, buttons):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env, buttons)
        go_to(env, 100)
        await send(env, tid, buttons[0])
        assert await cycle(env) == []
        env.clock.advance(GRACE - 1)
        assert await cycle(env) == []
        assert (await topic_of(env, tid))["status"] == "DEPARTED" and (await pending(env))["card_topics"] == []

        env.clock.advance(1)
        events = await cycle(env)
        assert states(events) == RETURNED and [e.type for e in events] == ["agent.status", "topic.updated"]
        assert events[1].data["reason"] == "status"
        topic = await topic_of(env, tid)
        assert topic["status"] == "HOLDING" and topic["pending_count"] == 0
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}
        assert (await pending(env))["card_topics"] == [card_entry(topic)]
        assert await departed_today(env) == 1  # 전달이 끝났을 때의 이륙 하나뿐이다
        assert (await env.delete(f"/topics/{tid}")).status_code == 409

        assert await cycle(env) == []  # 그대로면 다시 알리지 않는다


@async_test
async def test_result_card_within_the_grace_never_shows_holding_again(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        seq = env.runtime.bus.last_seq
        await send(env, tid)
        await cycle(env)
        env.clock.advance(GRACE - 1)
        env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u-sent", ts=at(110))
        for _ in range(5):
            await cycle(env)
            env.clock.advance(GRACE)
        assert states(events_after(env, seq)) == [
            ("agent", "mira", "BOARDING"), ("topic", "HOLDING", "BOARDING", False),
            ("agent", "mira", "STANDBY"), ("topic", "BOARDING", "DEPARTED", True),
        ]
        assert await departed_today(env) == 1


@async_test
async def test_result_card_imported_by_the_cycle_that_passes_the_grace_wins(tmp_path):
    """시간이 지난 뒤 첫 주기가 결과 카드도 함께 가져오면 돌아왔다고 알리지 않는다."""
    async with make_env(tmp_path / "h") as env:
        _pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid)
        env.clock.advance(GRACE)
        env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u-sent", ts=at(110))
        assert states(await cycle(env)) == []
        assert (await topic_of(env, tid))["status"] == "DEPARTED"


@async_test
async def test_running_delivery_stays_boarding_however_long_it_takes(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, tid = await returned_topic(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("다시 했어요."))
        seq = env.runtime.bus.last_seq
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "다시 해 줘"}), 201)
        await settle(env)
        for _ in range(3):
            await cycle(env)
            env.clock.advance(GRACE * 5)
        assert (await topic_of(env, tid))["status"] == "BOARDING"
        assert states(events_after(env, seq)) == [("agent", "mira", "BOARDING"), ("topic", "HOLDING", "BOARDING", False)]

        # 기다리는 시간은 새 전달이 끝난 때부터 다시 센다
        gate.open()
        await env.idle()
        env.clock.advance(GRACE - 1)
        await cycle(env)
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        env.clock.advance(1)
        assert states(await cycle(env)) == RETURNED


@async_test
async def test_failed_delivery_is_delayed_then_returns(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid, "승인", Raise(HermesError("오류")))
        await cycle(env)
        assert (await topic_of(env, tid))["status"] == "DELAYED" and (await members_of(env, pid))["mira"] == "DELAYED"
        env.clock.advance(GRACE)
        assert states(await cycle(env)) == [("agent", "mira", "HOLDING"), ("topic", "DELAYED", "HOLDING", False)]


@async_test
async def test_message_to_another_agent_returns_to_the_card_author(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid, "이 고객 어떻게 할까?", to="atlas")
        await cycle(env)
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        assert await members_of(env, pid) == {"mira": "STANDBY", "atlas": "STANDBY"}
        env.clock.advance(GRACE)
        assert states(await cycle(env)) == RETURNED
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}


@async_test
async def test_message_without_delivery_counts_from_its_own_time(tmp_path):
    """카드 뒤에 끝난 전달이 없으면 마지막 메시지의 시각에서 센다. 카드보다 먼저 끝난 전달은 보지 않는다."""
    async with make_env(tmp_path / "h") as env:
        _pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid)
        env.customers.add_card("mira", sid(1), card_board("새 초안", next_buttons=APPROVE), uid="u-new", ts=at(1000))
        go_to(env, 1000)
        await cycle(env)
        assert (await topic_of(env, tid))["status"] == "HOLDING"

        go_to(env, 2000)
        seq = int(env.runtime.store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id = ?", (tid,)))
        Seeder(env.runtime).user_message("msg_alone", tid, seq + 1, "메모", [], created_at=env.runtime.store.now_ts())
        assert states(await cycle(env)) == RELEASED
        env.clock.advance(GRACE - 1)
        assert await cycle(env) == []
        env.clock.advance(1)
        assert states(await cycle(env)) == RETURNED


# -- 돌아오지 않거나 풀리기 -------------------------------------------------------------------------------------------
@async_test
async def test_returned_card_is_released_after_its_life(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await returned_topic(env)
        departures = env.runtime.store.scalar("SELECT COUNT(*) FROM topic_departures")
        go_to(env, CARD_AT + LIFE - 1)
        assert await cycle(env) == []
        assert (await topic_of(env, tid))["status"] == "HOLDING"

        env.clock.advance(1)
        assert states(await cycle(env)) == RELEASED
        assert (await topic_of(env, tid))["status"] == "DEPARTED"
        assert (await members_of(env, pid))["mira"] == "STANDBY" and (await pending(env))["card_topics"] == []
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_departures") == departures
        assert await cycle(env) == []


@pytest.mark.parametrize("answered", [True, False], ids=["answered", "unanswered"])
@async_test
async def test_old_card_returns_only_while_it_is_the_last_message(tmp_path, answered):
    async with make_env(tmp_path / "h") as env:
        _pid, tid, _ws = await holding_topic(env)
        go_to(env, CARD_AT + LIFE)
        if answered:
            await send(env, tid)
        env.clock.advance(GRACE)
        assert states(await cycle(env)) == []
        assert (await topic_of(env, tid))["status"] == ("DEPARTED" if answered else "HOLDING")


@async_test
async def test_imported_text_after_the_card_ends_the_wait(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, tid = await returned_topic(env)
        env.customers.add_text("mira", sid(1), "고객 A님이 다시 문의했어요.", uid="u-text-2", ts=at(170))
        assert states(await cycle(env)) == RELEASED
        await send(env, tid, "확인했어")
        env.clock.advance(GRACE * 2)
        assert states(await cycle(env)) == []
        assert (await topic_of(env, tid))["status"] == "DEPARTED"


@async_test
async def test_archived_topic_returns_without_counting(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid)
        await cycle(env)
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        env.clock.advance(GRACE)
        assert states(await cycle(env)) == [("topic", "DEPARTED", "HOLDING", False)]
        assert (await members_of(env, pid))["mira"] == "STANDBY" and (await pending(env))["card_topics"] == []

        seq = env.runtime.bus.last_seq
        await env.ok(await env.post(f"/topics/{tid}/unarchive"))
        assert states(events_after(env, seq)) == [("agent", "mira", "HOLDING"), ("topic", "HOLDING", "HOLDING", False)]
        assert [c["topic_id"] for c in (await pending(env))["card_topics"]] == [tid]


# -- 알림을 내는 주기 -------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", ["read_failed", "disconnected"])
@async_test
async def test_change_is_announced_without_a_successful_import(tmp_path, case):
    async with make_env(tmp_path / "h") as env:
        pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid)
        await cycle(env)
        if case == "read_failed":
            env.customers.fail = CustomerSessionsUnavailable("db_locked")
        else:
            await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        env.clock.advance(GRACE)
        assert states(await cycle(env)) == RETURNED
        go_to(env, CARD_AT + LIFE)
        assert states(await cycle(env)) == RELEASED


@async_test
async def test_restart_still_announces_a_return_and_repeats_nothing(tmp_path):
    home, clock, fake = tmp_path / "h", TestClock(), FakeHermes.with_team()
    async with make_env(home, clock=clock, fake=fake) as env:
        customers = env.customers
        _pid, tid, _ws = await holding_topic(env)
        go_to(env, 100)
        await send(env, tid)
        await cycle(env)
    clock.advance(GRACE)
    async with make_env(home, clock=clock, fake=fake, customers=customers) as env:
        assert states(await cycle(env)) == RETURNED
    async with make_env(home, clock=clock, fake=fake, customers=customers) as env:
        assert await cycle(env) == []
        assert (await topic_of(env, tid))["status"] == "HOLDING"


@async_test
async def test_restart_announces_a_wait_released_while_stopped(tmp_path):
    """플러그인이 꺼진 사이 카드가 돌아오는 기간이 지났다. 풀렸다고 알려야 다음 카드의 대기도 새로 알려진다."""
    home, clock, fake = tmp_path / "h", TestClock(), FakeHermes.with_team()
    async with make_env(home, clock=clock, fake=fake) as env:
        customers = env.customers
        pid, tid = await returned_topic(env)
    clock.advance(LIFE)
    async with make_env(home, clock=clock, fake=fake, customers=customers) as env:
        assert states(await cycle(env)) == RELEASED
        customers.add_card("mira", sid(1), card_board("새 초안", next_buttons=APPROVE), uid="u-new", ts=clock.now().timestamp())
        assert states(await cycle(env)) == RETURNED
        assert (await members_of(env, pid))["mira"] == "HOLDING" and (await topic_of(env, tid))["status"] == "HOLDING"


@async_test
async def test_restart_announces_the_release_before_a_new_card(tmp_path):
    """꺼진 사이 풀렸고, 다시 켠 뒤 첫 주기에 새 카드가 들어온다. 풀린 화면을 이미 읽어 간 앱에도 새 대기가 알려진다."""
    home, clock, fake = tmp_path / "h", TestClock(), FakeHermes.with_team()
    async with make_env(home, clock=clock, fake=fake) as env:
        customers = env.customers
        await returned_topic(env)
    clock.advance(LIFE)
    customers.add_card("mira", sid(1), card_board("새 초안", next_buttons=APPROVE), uid="u-new", ts=clock.now().timestamp())
    async with make_env(home, clock=clock, fake=fake, customers=customers) as env:
        assert states(await cycle(env)) == RELEASED + RETURNED


@async_test
async def test_cycle_does_not_announce_boarding_ahead_of_the_owner_message(tmp_path):
    """글을 저장한 뒤 엔진이 `message.created`를 내기 전에 주기가 돌아도 상태 이벤트가 앞서 나가지 않는다(11.4절 2항·6항 (d))."""
    async with make_env(tmp_path / "h") as env:
        pid, tid = await returned_topic(env)
        store, seeder = env.runtime.store, Seeder(env.runtime)
        seq = int(store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id = ?", (tid,)))
        session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = 'mira'", (tid,))
        seeder.user_message("msg_queued", tid, seq + 1, "다시 해 줘", ["mira"], created_at=store.now_ts())
        seeder.delivery("dlv_queued", "msg_queued", tid, pid, "mira", session, "queued")
        assert await cycle(env) == []
