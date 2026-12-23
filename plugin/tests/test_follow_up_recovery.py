"""놓친 후속 답(계약 6절 **놓친 답 채우기**·**재시작**·**제한**, 5절 `follow_up`): AC14·AC15·AC20·AC22.

다시 시작은 같은 DB·가짜 Hermes·시계로 실행 환경을 새로 만드는 것이다. `crash`를 부르고 나가면 전달이 `running`인 채 남아 다음 시작의
`recover()`가 닫고, 그냥 나가면 종료 처리가 닫는다. 연결 계층은 다시 붙을 때마다 기록에 있는 차례를 모두 다시 넘길 수 있다고 본다.
"""

from __future__ import annotations

import asyncio

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, Raise, Think, Wait
from harness import TestClock, async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.clock import format_ts
from hejo_app.constants import FOLLOW_UP_WATCH_HOURS
from hejo_app.runner import HermesError, HermesUnavailable
from stage6_util import agent_replies, delivery_state, ok_message, stored_events, wait_running
from test_follow_up import answered, follow_rows, row_made

DAY = FOLLOW_UP_WATCH_HOURS * 3600


class World:
    """다시 시작해도 남는 것: 폴더(DB), 가짜 Hermes, 시계."""

    def __init__(self, home):
        self.home, self.fake, self.clock = home, FakeHermes.with_team(), TestClock()

    def run(self):
        return make_env(self.home, fake=self.fake, clock=self.clock)

    def at(self, seconds: float = 0) -> float:
        """지금부터 `seconds` 뒤의 epoch 초."""
        return self.clock.current.timestamp() + seconds

    def ts(self) -> str:
        return format_ts(self.clock.current)


@pytest.fixture
def world(hermes_home):
    return World(hermes_home)


def crash(env) -> None:
    """이 뒤로 전달을 닫지 못하고 꺼진다."""
    env.runtime.engine._finish = lambda *a, **k: None


async def texts(env, tid) -> list[str]:
    return [m["text"] for m in await agent_replies(env, tid)]


async def ask(env, tid, *steps, text="둘째") -> str:
    """Hermes에서 도는 중인 내 질문."""
    env.fake.script("mira", *steps, Wait(Gate()))
    mine = (await ok_message(env, tid, text=text, to=["mira"]))["deliveries"][0]["id"]
    await wait_running(env, mine)
    if steps:
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT text FROM messages WHERE delivery_id = ?", (mine,)))
    return mine


async def fill(env, sid, *turns) -> None:
    """`(글, 끝난 시각)`들을 끝난 순서로 한꺼번에 넘긴다."""
    for text, at in turns:
        env.fake.auto_turn(sid, Complete(text=text), at=at)
    await env.idle()


# -- AC14: 꺼진 사이 끝난 자동 차례 -------------------------------------------------------------------------------------------
@async_test
async def test_missed_answers_appear_once_in_order_however_often_it_restarts(world):
    async with world.run() as env:
        tid, base, sid = await answered(env)
    world.clock.advance(600)
    missed = [("하나", world.at(-300.5)), ("NO_REPLY", world.at(-250)), ("둘", world.at(-200.7)), ("같은 초", world.at(-200.2)),
              ("", world.at(-100))]
    for _ in range(3):
        async with world.run() as env:
            assert [r.hermes_session_id for r in world.fake.watched[-1]] == [sid]
            await fill(env, sid, *missed)
            assert await texts(env, tid) == ["첫 답", "하나", "둘", "같은 초"]
            assert [(r["state"], r["follow_up_of"]) for r in follow_rows(env)] == [("done", base)] * 3
        world.clock.advance(60)


@async_test
async def test_filled_answer_carries_the_time_it_ended_in_hermes(world):
    async with world.run() as env:
        _, tid = await new_topic(env, ("mira", "nova"))
        await send(env, tid, "시작", ["mira"])
        await env.idle()
        sid = env.fake.calls_of("run_turn")[-1]["session"]
        world.clock.advance(100)
        ended, moment = world.ts(), world.at(0.9)
        world.clock.advance(100)
        await send(env, tid, "나중 글", ["nova"])  # 놓친 답보다 나중에 오간 다른 직원과의 글
        await env.idle()
        last = world.ts()
        world.clock.advance(100)
        env.fake.auto_turn(sid, Delta("늦은 "), Complete(text="늦은 답"), at=moment)
        await env.idle()
        (row,) = follow_rows(env)
        assert (row["created_at"], row["started_at"], row["finished_at"]) == (ended,) * 3
        reply = (await agent_replies(env, tid))[-1]
        assert (reply["text"], reply["created_at"], reply["completed_at"]) == ("늦은 답", ended, ended)
        topic = env.runtime.store.one("SELECT last_message_at FROM topics WHERE id = ?", (tid,))
        assert topic["last_message_at"] == last  # 뒤로 돌아가지 않는다
        assert row["finished_ord"] == env.runtime.store.scalar("SELECT MAX(finished_ord) FROM deliveries")  # 순서값은 HEJO가 끝낸 순서
        # 도는 차례의 시각은 지금까지처럼 지금이다
        env.fake.auto_turn(sid, Complete(text="지금 답"))
        await env.idle()
        reply = (await agent_replies(env, tid))[-1]
        assert reply["created_at"] == reply["completed_at"] == world.ts()
        assert env.runtime.store.scalar("SELECT last_message_at FROM topics WHERE id = ?", (tid,)) == world.ts()


@pytest.mark.parametrize("offset,shown", [(-DAY - 1, False), (-DAY, True)])
@async_test
async def test_answers_older_than_the_watch_window_are_not_filled(world, offset, shown):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(3 * DAY)
        await fill(env, sid, ("오래된 답", world.at(offset)))
        assert (await texts(env, tid))[1:] == (["오래된 답"] if shown else [])


@pytest.mark.parametrize("offset,shown", [(-1, False), (0, False), (0.9, False), (1, True)])
@async_test
async def test_only_turns_that_ended_after_the_last_finished_delivery_are_filled(world, offset, shown):
    async with world.run() as env:
        world.clock.advance(50)
        tid, _, sid = await answered(env)
        finished = world.at()
        world.clock.advance(50)
    async with world.run() as env:
        await fill(env, sid, ("놓친 답", finished + offset))
        assert (await texts(env, tid))[1:] == (["놓친 답"] if shown else [])


@pytest.mark.parametrize("restarted", [False, True])
@async_test
async def test_a_question_that_failed_during_the_outage_does_not_hide_an_earlier_missed_answer(world, restarted):
    """끊긴 사이 자동 차례가 끝났고, 그 뒤 보낸 질문은 연결 오류로 실패했다. 다시 이으면(그 전에 다시 시작됐어도) 놓친 답이 뜬다."""
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(100)
        missed = world.at(-50)
        env.fake.script("mira", Raise(HermesUnavailable("끊김")))
        await send(env, tid, "둘째", ["mira"])
        await env.idle()
        if not restarted:
            await fill(env, sid, ("놓친 답", missed))
            assert (await texts(env, tid))[-1] == "놓친 답"
    for _ in range(2):
        async with world.run() as env:
            await fill(env, sid, ("놓친 답", missed))
            assert await texts(env, tid) == ["첫 답", "", "놓친 답"]


@async_test
async def test_a_live_follow_up_is_not_filled_again_after_a_restart(world):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Complete(text="들은 답"), after=base)
        await env.idle()
    heard = world.at()
    world.clock.advance(10)
    async with world.run() as env:
        await fill(env, sid, ("들은 답", heard), ("못 들은 답", heard + 5))
        assert await texts(env, tid) == ["첫 답", "들은 답", "못 들은 답"]


@async_test
async def test_order_holds_when_turns_take_different_time_and_a_live_one_follows(world):
    """앞 차례가 답하느라 오래 걸려도 뒤 차례가 앞지르지 않는다. 도는 차례도 채우기가 끝난 뒤에 뜬다."""
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(100)
        gate = Gate()
        env.fake.auto_turn(sid, Wait(gate), Complete(text="하나"), at=world.at(-30))
        env.fake.auto_turn(sid, Complete(text="둘"), at=world.at(-20))
        env.fake.auto_turn(sid, Raise(HermesError("끊김")), at=world.at(-15))  # 앞 차례가 깨져도 다음은 채운다
        env.fake.auto_turn(sid, Complete(text="셋"), at=world.at(-10))
        env.fake.auto_turn(sid, Complete(text="도는 답"))
        await row_made(env)
        for _ in range(20):
            await asyncio.sleep(0)
        assert await texts(env, tid) == ["첫 답"]
        gate.open()
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "하나", "둘", "셋", "도는 답"]


@async_test
async def test_a_stuck_session_does_not_hold_back_another(world):
    async with world.run() as env:
        _, _, slow = await answered(env)
        tid, _, sid = await answered(env)
        world.clock.advance(100)
        gate = Gate()
        env.fake.auto_turn(slow, Wait(gate), Complete(text="느림"), at=world.at(-30))
        env.fake.auto_turn(sid, Complete(text="빠름"), at=world.at(-20))
        await wait_for(lambda: any(r["state"] == "done" for r in follow_rows(env)))
        assert await texts(env, tid) == ["첫 답", "빠름"]
        gate.open()
        await env.idle()


def test_turns_kept_until_the_loop_is_known_start_in_the_order_they_ended(world):
    async def prepare():
        async with world.run() as env:
            return (await answered(env))[::2]

    tid, sid = asyncio.run(prepare())
    world.clock.advance(100)
    runtime = rt_mod.build_runtime(world.home, world.fake, world.fake, clock=world.clock)
    for i in range(5):
        world.fake.auto_turn(sid, Complete(text=f"답 {i}"), at=world.at(-50 + i // 2))

    async def first_request():
        runtime.ensure_background()
        await asyncio.wait_for(runtime.engine.idle(), 10)
        found = [r["text"] for r in runtime.store.all(
            "SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'agent' ORDER BY seq", (tid,))]
        await runtime.shutdown()
        return found

    assert asyncio.run(first_request()) == ["첫 답", *(f"답 {i}" for i in range(5))]


# -- AC15: 도는 중 다시 시작 ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("crashed", [True, False], ids=["crash", "shutdown"])
@async_test
async def test_question_that_ended_while_off_gets_its_answer_once(world, crashed):
    async with world.run() as env:
        tid, first, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid, Delta("쓰다가"))
        if crashed:
            crash(env)
    ended = world.at(30)
    world.clock.advance(100)
    for _ in range(3):
        async with world.run() as env:
            assert [r.hermes_session_id for r in world.fake.watched[-1]] == [sid]
            env.fake.auto_turn(sid, Complete(text="첫 답"), after=first, at=world.at(-1000), resumed=True)
            env.fake.auto_turn(sid, Complete(text="이어진 답"), after=mine, at=ended, resumed=True)
            env.fake.auto_turn(sid, Complete(text="그 뒤 자동 답"), after=mine, at=ended + 5)
            await env.idle()
            replies = await agent_replies(env, tid)
            assert [(m["text"], m["state"]) for m in replies] == [
                ("첫 답", "completed"), ("쓰다가", "cancelled"), ("이어진 답", "completed"), ("그 뒤 자동 답", "completed")]
            assert [r["follow_up_of"] for r in follow_rows(env)] == [mine, mine]
            assert "follow_up" not in replies[1] and replies[2]["follow_up"] is True
        world.clock.advance(100)


@async_test
async def test_question_still_running_streams_and_survives_another_restart(world):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid)
        crash(env)
    world.clock.advance(10)
    async with world.run() as env:  # 아직 돈다: 평소 차례처럼 흐르고 허락도 받는다
        env.fake.auto_turn(sid, Delta("이어서 "), Approval(request_id="r1"), Wait(Gate()), after=mine, resumed=True)
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        assert follow_rows(env)[0]["state"] == "running"
        crash(env)
    world.clock.advance(10)
    ended = world.at(-5)
    for _ in range(2):
        async with world.run() as env:  # 두 번째 재시작 사이 끝났다
            env.fake.auto_turn(sid, Complete(text="이어서 끝"), after=mine, at=ended, resumed=True)
            await env.idle()
            assert [(m["text"], m["state"]) for m in (await agent_replies(env, tid))[1:]] == [
                ("", "cancelled"), ("이어서 ", "cancelled"), ("이어서 끝", "completed")]
        world.clock.advance(10)


@async_test
async def test_follow_up_cut_by_a_restart_is_filled_as_a_new_reply(world):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Delta("하다가"), Wait(Gate()), after=base)
        await wait_for(lambda: follow_rows(env) and follow_rows(env)[0]["reply_message_id"] is not None)
        crash(env)
    ended = world.at(5)
    world.clock.advance(100)
    for _ in range(2):
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete(text="하다가 끝"), after=base, at=ended)
            await env.idle()
            assert [(m["text"], m["state"]) for m in (await agent_replies(env, tid))[1:]] == [
                ("하다가", "cancelled"), ("하다가 끝", "completed")]
        world.clock.advance(10)


@pytest.mark.parametrize("live", [False, True], ids=["ended", "running"])
@async_test
async def test_question_the_user_stopped_is_not_revived(world, live):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid, Delta("하다가"))
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
    world.clock.advance(100)
    async with world.run() as env:
        turn = env.fake.auto_turn(sid, Approval(request_id="r1", offers=("once", "deny")), Question(request_id="q1"),
                                  Complete(text="되살아남"), after=mine, at=None if live else world.at(-1), resumed=True)
        await env.idle()
        assert turn.events.ag_frame is None  # 끝까지 읽었다
        assert await texts(env, tid) == ["첫 답", "하다가"] and not follow_rows(env)
        assert [c["choice"] for c in env.fake.calls_of("respond_approval")] == ["deny"]
        assert len(env.fake.calls_of("answer_question")) == 1
        assert not env.runtime.store.one("SELECT 1 FROM pending")


@pytest.mark.parametrize("visible", [False, True])
@async_test
async def test_question_stopped_after_a_restart_is_not_revived_by_the_next_one(world, visible):
    """이어 돌던 질문을 멈추면, 보일 내용이 없어 후속 전달이 지워졌어도 다음 시작이 그 답을 되살리지 않는다."""
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid)
        crash(env)
    world.clock.advance(10)
    async with world.run() as env:
        env.fake.auto_turn(sid, Delta("이어서") if visible else Think(), Wait(Gate()), after=mine, resumed=True)
        await row_made(env)
        await wait_for(lambda: sid in env.fake._auto_intr)
        if visible:
            await wait_for(lambda: follow_rows(env)[0]["reply_message_id"] is not None)
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
        before = await texts(env, tid)
    world.clock.advance(10)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text="중단된 글"), after=mine, at=world.at(-10), resumed=True)
        env.fake.auto_turn(sid, Complete(text="중단된 글"), after=mine, at=world.at(-9), resumed=True)
        await env.idle()
        assert await texts(env, tid) == before


@async_test
async def test_question_that_never_reached_hermes_does_not_hide_missed_answers(world):
    """앞 답을 기다리다(`queued`) 꺼진 질문은 돈 적이 없다: 보낸 시각도 닫힌 시각도 놓친 답을 가리지 않는다."""
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid)
        ended = world.at(5)
        world.clock.advance(20)
        queued = (await send(env, tid, "셋째", ["mira"]))["deliveries"][0]["id"]
        assert delivery_state(env, queued) == "queued"
        crash(env)
    world.clock.advance(100)
    for _ in range(2):
        async with world.run() as env:
            assert delivery_state(env, queued) == "failed"
            env.fake.auto_turn(sid, Complete(text="내 답"), after=mine, at=ended, resumed=True)
            await env.idle()
            assert await texts(env, tid) == ["첫 답", "", "", "내 답"]
            assert follow_rows(env)[0]["follow_up_of"] == mine


@async_test
async def test_answer_is_kept_when_an_earlier_auto_turn_was_attached_to_the_same_question(world):
    """앞 차례를 몰라 그 질문에 붙은 자동 답이 있어도, 뒤이어 끝난 질문의 답은 뜬다."""
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        mine = await ask(env, tid)
        crash(env)
    world.clock.advance(100)
    async with world.run() as env:
        await fill(env, sid, ("자동 답", world.at(-50)))
        env.fake.auto_turn(sid, Complete(text="내 답"), after=mine, resumed=True)
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "", "자동 답", "내 답"]
        assert [r["follow_up_of"] for r in follow_rows(env)] == [mine, mine]


@pytest.mark.parametrize("column", ["head_relay", "head_wake"])
@async_test
async def test_reports_and_wakes_are_left_to_their_own_retry(world, column):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        mine = await ask(env, tid)
        crash(env)
    world.clock.advance(100)
    async with world.run() as env:
        env.runtime.store.run(f"UPDATE deliveries SET {column} = 'x1' WHERE id = ?", (mine,))
        for after in (mine, None, "dlv_none"):
            env.fake.auto_turn(sid, Complete(text="겹친 보고"), after=after, at=world.at(-1), resumed=True)
        await env.idle()
        assert not follow_rows(env) and len(await texts(env, tid)) == 2


# -- AC20: 후속 답 표시 --------------------------------------------------------------------------------------------------
@async_test
async def test_only_follow_up_replies_carry_the_mark_everywhere(world):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Delta("쓰는 "), Complete(text="도는 답"))
        await env.idle()
        env.fake.auto_turn(sid, Delta("하다가"))  # 완료 없이 끊긴 후속 답
        await env.idle()
        world.clock.advance(10)
        await fill(env, sid, ("채운 답", world.at(-1)))
        await send(env, tid, "다음", ["mira"])
        await env.idle()

        def check(items):
            for m in items:
                if m["text"] in marked or m["id"] in ids:
                    assert m["follow_up"] is True
                else:
                    assert "follow_up" not in m

        marked = {"도는 답", "하다가", "채운 답"}
        listed = await messages(env, tid)
        ids = {m["id"] for m in listed if m["text"] in marked}
        assert len(ids) == 3 and len(listed) == 7
        check(listed)
        sent = [e["data"]["message"] for e in stored_events(env, "message.created", "message.completed")]
        assert {m["id"] for m in sent} == {m["id"] for m in listed}
        check(sent)
    async with world.run() as env:  # 다시 읽어도 같다
        check(await messages(env, tid))


@async_test
async def test_a_steered_message_shows_the_mark_on_the_follow_up_it_joined(world):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        gate = Gate()
        env.fake.auto_turn(sid, Delta("진행"), Wait(gate), Complete(text="반영"))
        await wait_for(lambda: follow_rows(env) and follow_rows(env)[0]["reply_message_id"] is not None)
        sent = await ok_message(env, tid, text="이것도", to=["mira"], mode="steer")
        assert "follow_up" not in sent["message"]
        await wait_for(lambda: bool(env.fake.calls_of("steer")))
        gate.open()
        await env.idle()
        done = [e["data"]["message"] for e in stored_events(env, "message.completed")]
        assert [m.get("follow_up") for m in done] == [None, True, True]


# -- AC22: 깨우기 뒤의 후속 차례 ---------------------------------------------------------------------------------------------
@pytest.mark.parametrize("wake", [True, False])
@async_test
async def test_requests_after_a_wake_are_declined_without_a_card(world, wake):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        if wake:
            env.runtime.store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (base,))
        env.fake.auto_turn(sid, Approval(request_id="a1", offers=("once", "deny")), Question(request_id="q1"),
                           Complete(text="결과"), after=base)
        if not wake:  # 일반 전달 뒤에는 지금처럼 사용자에게 묻는다
            await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
            assert not env.fake.calls_of("respond_approval")
            return
        await env.idle()
        assert [(c["request_id"], c["choice"]) for c in env.fake.calls_of("respond_approval")] == [("a1", "deny")]
        assert [(c["request_id"], any(c["answers"].values())) for c in env.fake.calls_of("answer_question")] == [("q1", False)]
        assert not env.runtime.store.one("SELECT 1 FROM pending")
        assert not stored_events(env, "approval.requested", "question.requested")
        assert await texts(env, tid) == ["첫 답", "결과"]


@async_test
async def test_silent_turn_after_a_wake_leaves_nothing_even_if_it_asked(world):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        env.runtime.store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (base,))
        env.fake.auto_turn(sid, Approval(request_id="a1", offers=("once", "deny")), Complete(text="NO_REPLY"), after=base)
        await env.idle()
        assert not follow_rows(env) and await texts(env, tid) == ["첫 답"]


@pytest.mark.parametrize("error", [HermesError("늦음"), HermesUnavailable("끊김")], ids=["error", "unavailable"])
@async_test
async def test_a_decline_that_fails_does_not_lose_the_answer(world, monkeypatch, error):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        env.runtime.store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (base,))

        def refuse(*args):
            raise error

        monkeypatch.setattr(env.fake, "respond_approval", refuse)
        env.fake.auto_turn(sid, Approval(request_id="a1", cancel_reason="timeout"), Complete(text="결과"), after=base)
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "결과"]
