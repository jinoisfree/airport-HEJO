"""놓친 후속 답(계약 6절 **놓친 답 채우기**·**재시작**·**제한**, 5절 `follow_up`): AC14·AC15·AC20·AC22.

다시 시작은 같은 DB·가짜 Hermes·시계로 실행 환경을 새로 만드는 것이다. 돌던 내 질문은 이어 듣고(`test_recovery.py`) 돌던 후속 답은 다음
시작의 `recover()`가 닫는다. 연결 계층은 다시 붙을 때마다 기록에 있는 자동 차례를 모두 다시 넘길 수 있다고 본다.
"""

from __future__ import annotations

import asyncio

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, Raise, Wait
from harness import TestClock, async_test, make_env, messages, new_topic, run_counts, send, wait_for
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


async def texts(env, tid) -> list[str]:
    return [m["text"] for m in await agent_replies(env, tid)]


async def ask(env, tid, *steps) -> tuple[str, Gate]:
    """Hermes에서 도는 중인 내 질문. 문을 열면 이어진 답으로 끝난다."""
    gate = Gate()
    env.fake.script("mira", *steps, Wait(gate), Complete(text="이어진 답"))
    mine = (await ok_message(env, tid, text="둘째", to=["mira"]))["deliveries"][0]["id"]
    await wait_running(env, mine)
    if steps:
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT text FROM messages WHERE delivery_id = ?", (mine,)))
    return mine, gate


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
@pytest.mark.parametrize("input_id", [None, "sample-window-input"])
@async_test
async def test_answers_older_than_the_watch_window_are_not_filled(world, offset, shown, input_id):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        world.clock.advance(3 * DAY)
        env.fake.auto_turn(sid, Complete(text="오래된 답"), at=world.at(offset), input_id=input_id)
        await env.idle()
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


@async_test
async def test_input_with_proven_origin_can_complete_in_the_same_second_as_its_origin(world):
    source = "sample-same-second-as-origin"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        assert env.runtime.store.scalar("SELECT finished_at FROM deliveries WHERE id=?", (base,)) == world.ts()
        ended = world.at(0.5)

    for _ in range(2):
        world.clock.advance(10)
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete(text="같은 초 자동 답"), after=base, at=ended, input_id=source)
            env.runtime.ensure_background()
            await env.idle()
            assert await texts(env, tid) == ["첫 답", "같은 초 자동 답"]
            (auto,) = follow_rows(env)
            assert auto["follow_up_of"] == base and auto["state"] == "done"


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


@pytest.mark.parametrize("replay", ["live", "history"])
@async_test
async def test_matching_input_is_private_and_skipped_after_restart_even_with_a_different_base(world, replay):
    source = "sample-automatic-input"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Complete(text="자동 답"), after=base, input_id=source)
        await env.idle()
        (automatic,) = follow_rows(env)
        mid = automatic["reply_message_id"]
        saved = env.runtime.store.one("SELECT state, follow_input_id FROM messages WHERE id=?", (mid,))
        assert tuple(saved) == ("completed", source)
        public = await messages(env, tid)
        assert all("follow_input_id" not in message and source not in str(message) for message in public)
        assert all(source not in str(event) for event in stored_events(env, "message.created", "message.completed"))
        world.clock.advance(10)
        env.fake.script("mira", Complete(text="후속 질문 답"))
        later = (await ok_message(env, tid, text="후속 질문", to=["mira"]))["deliveries"][0]["id"]
        await env.idle()

    world.clock.advance(10)
    async with world.run() as env:
        at = world.at(-1) if replay == "history" else None
        env.fake.auto_turn(sid, Complete(text="늦게 재생된 답"), after=later, at=at, input_id=source)
        env.runtime.ensure_background()
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "자동 답", "후속 질문 답"]
        assert [(row["reply_message_id"], row["follow_up_of"]) for row in follow_rows(env)] == [(mid, base)]


@pytest.mark.parametrize("first_input", ["sample-first-input", None], ids=["keyed", "legacy"])
@pytest.mark.parametrize("later_answer", ["none", "with-origin", "without-origin"])
@async_test
async def test_new_automatic_input_at_the_same_time_as_a_saved_input_is_recovered(world, first_input, later_answer):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        ended = world.at()
        env.fake.auto_turn(sid, Complete(text="앞 자동 답"), after=base, at=ended, input_id=first_input)
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "앞 자동 답"]
        if later_answer != "none":
            world.clock.advance(10)
            env.fake.script("mira", Complete(text="나중 일반 답"))
            await ok_message(env, tid, text="나중 지시", to=["mira"])
            await env.idle()
        expected = await texts(env, tid)

    after = None if later_answer == "without-origin" else base
    recovered = first_input is not None and after is not None
    if recovered:
        expected.append("뒤 자동 답")

    for _ in range(2):
        world.clock.advance(10)
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete(text="앞 자동 답"), after=base, at=ended, input_id=first_input)
            env.fake.auto_turn(sid, Complete(text="뒤 자동 답"), after=after, at=ended, input_id="sample-second-input")
            env.runtime.ensure_background()
            await env.idle()
            assert await texts(env, tid) == expected
            assert len(follow_rows(env)) == 1 + int(recovered)


@async_test
async def test_same_input_in_different_sessions_remains_independent(world):
    source = "sample-shared-input"
    async with world.run() as env:
        _, tid = await new_topic(env, ("mira", "nova"))
        first_base = (await send(env, tid, "첫 질문", ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        first_session = env.fake.calls_of("run_turn")[-1]["session"]
        second_base = (await send(env, tid, "둘째 질문", ["nova"]))["deliveries"][0]["id"]
        await env.idle()
        second_session = env.fake.calls_of("run_turn")[-1]["session"]
        world.clock.advance(10)
        env.fake.auto_turn(first_session, Complete(text="첫 자동 답"), after=first_base, input_id=source)
        await env.idle()

    world.clock.advance(10)
    async with world.run() as env:
        env.fake.auto_turn(second_session, Complete(text="둘째 자동 답"), after=second_base, at=world.at(-1), input_id=source)
        env.runtime.ensure_background()
        await env.idle()
        replies = await agent_replies(env, tid)
        assert [message["text"] for message in replies if message.get("follow_up")] == ["첫 자동 답", "둘째 자동 답"]
        saved = env.runtime.store.all(
            "SELECT d.topic_session, d.follow_up_of FROM messages m JOIN deliveries d ON d.reply_message_id=m.id "
            "WHERE m.topic_id=? AND m.follow_input_id=?", (tid, source))
        assert {row["follow_up_of"] for row in saved} == {first_base, second_base}
        assert len({row["topic_session"] for row in saved}) == 2


@async_test
async def test_failed_completion_transaction_does_not_block_recovery_of_the_same_input(world):
    source = "sample-write-retry"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.runtime.store.run(
            "CREATE TEMP TRIGGER abort_follow_completion BEFORE UPDATE OF state ON deliveries "
            "WHEN NEW.follow_up_of IS NOT NULL AND NEW.state='done' "
            "BEGIN SELECT RAISE(ABORT, 'test completion rollback'); END")
        env.fake.auto_turn(sid, Delta("쓰는 중"), Complete(text="자동 답"), after=base, input_id=source)
        await env.idle()
        (failed,) = follow_rows(env)
        assert failed["state"] == "failed"
        assert env.runtime.store.scalar("SELECT state FROM messages WHERE id=?", (failed["reply_message_id"],)) == "failed"
        assert not any(event["data"]["message"]["state"] == "completed" and event["data"]["message"]["id"] == failed["reply_message_id"]
                       for event in stored_events(env, "message.completed"))

    world.clock.advance(20)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text="자동 답"), after=base, at=world.at(-15), input_id=source)
        env.runtime.ensure_background()
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "쓰는 중", "자동 답"]
        saved = env.runtime.store.all("SELECT text FROM messages WHERE follow_input_id=? AND state='completed'", (source,))
        assert [row["text"] for row in saved] == ["자동 답"]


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


@pytest.mark.parametrize("restart", [False, True])
@async_test
async def test_new_question_is_saved_while_an_earlier_reply_is_being_recovered(world, monkeypatch, restart):
    answer = Gate()

    def recover_reply(env):
        env.fake.auto_turn(sid, Complete(text="복구 답"), after=base, at=ended, input_id="sample-recovered")

    def completed(env):
        return [event["data"]["message"]["text"] for event in stored_events(env, "message.completed")]

    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(100)
        ended = world.at(-50)
        reading, release = asyncio.Event(), asyncio.Event()

        async def files(delivery, text):
            if text == "복구 답":
                reading.set()
                await release.wait()
            return {}

        monkeypatch.setattr(env.runtime.engine, "_saves_artifacts", lambda delivery: True)
        monkeypatch.setattr(env.runtime.engine, "_artifact_files", files)
        recover_reply(env)
        await asyncio.wait_for(reading.wait(), 5)
        env.fake.script("mira", Wait(answer), Complete(text="새 지시 답"))
        sent = await ok_message(env, tid, text="새 지시", to=["mira"])
        new = sent["deliveries"][0]["id"]
        assert sent["message"]["text"] == "새 지시"
        assert delivery_state(env, new) == "queued" and completed(env) == ["첫 답"]
        if not restart:
            release.set()
            await wait_for(lambda: completed(env) == ["첫 답", "복구 답"])
            answer.open()
            await env.idle()
            assert completed(env) == ["첫 답", "복구 답", "새 지시 답"]
            assert run_counts(env) == [1, 1]
            return

    async with world.run() as env:
        recover_reply(env)
        env.runtime.ensure_background()
        await wait_for(lambda: completed(env) == ["첫 답", "복구 답"])
        answer.open()
        await env.idle()
        assert delivery_state(env, new) == "done"
        assert completed(env) == ["첫 답", "복구 답", "새 지시 답"]
        assert [(row["follow_up_of"], row["state"]) for row in follow_rows(env)] == [(base, "done")]
        assert run_counts(env) == [1, 1]

    async with world.run() as env:
        recover_reply(env)
        env.runtime.ensure_background()
        await env.idle()
        assert completed(env) == ["첫 답", "복구 답", "새 지시 답"]
        assert run_counts(env) == [1, 1]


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
@async_test
async def test_question_that_ended_while_off_gets_its_answer_and_the_next_auto_turn_once(world):
    async with world.run() as env:
        tid, first, sid = await answered(env)
        world.clock.advance(10)
        mine, gate = await ask(env, tid, Delta("쓰다가"))
    gate.open()
    ended = world.at(30)
    world.clock.advance(100)
    for _ in range(3):
        async with world.run() as env:
            assert [r.hermes_session_id for r in world.fake.watched[-1]] == [sid]
            await env.idle()
            env.fake.auto_turn(sid, Complete(text="첫 답"), after=first, at=world.at(-1000))
            env.fake.auto_turn(sid, Complete(text="그 뒤 자동 답"), after=mine, at=ended)
            await env.idle()
            replies = await agent_replies(env, tid)
            assert [(m["text"], m["state"]) for m in replies] == [
                ("첫 답", "completed"), ("이어진 답", "completed"), ("그 뒤 자동 답", "completed")]
            assert [r["follow_up_of"] for r in follow_rows(env)] == [mine]
            assert "follow_up" not in replies[1] and replies[2]["follow_up"] is True
            assert run_counts(env) == [1, 1]
        world.clock.advance(100)


@async_test
async def test_follow_up_cut_by_a_restart_is_filled_as_a_new_reply(world):
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Delta("하다가"), Wait(Gate()), after=base)
        await wait_for(lambda: follow_rows(env) and follow_rows(env)[0]["reply_message_id"] is not None)
    ended = world.at(5)
    world.clock.advance(100)
    for _ in range(2):
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete(text="하다가 끝"), after=base, at=ended)
            await env.idle()
            assert [(m["text"], m["state"]) for m in (await agent_replies(env, tid))[1:]] == [
                ("하다가", "cancelled"), ("하다가 끝", "completed")]
        world.clock.advance(10)


@async_test
async def test_question_the_user_stopped_is_not_heard_again(world):
    async with world.run() as env:
        tid, _, _ = await answered(env)
        world.clock.advance(10)
        await ask(env, tid, Delta("하다가"))
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
    world.clock.advance(100)
    async with world.run() as env:
        await env.idle()
        assert await texts(env, tid) == ["첫 답", "하다가"] and not follow_rows(env)
        assert not env.fake.calls_of("resume_turn") and run_counts(env) == [1, 1]


@async_test
async def test_stopped_automatic_answer_is_not_reopened_by_a_late_completion(world):
    source = "sample-stopped-input"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Delta("하다가"), Wait(Gate()), after=base, input_id=source)
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='하다가'"))
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
        (stopped,) = follow_rows(env)
        assert stopped["state"] == "failed" and stopped["error_code"] == "interrupted"

    world.clock.advance(20)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text="늦은 완료"), after=base, at=world.at(-10), input_id=source)
        env.runtime.ensure_background()
        await env.idle()
        assert [(message["state"], message["text"]) for message in await agent_replies(env, tid)] == [
            ("completed", "첫 답"), ("cancelled", "하다가")]
        assert [row["id"] for row in follow_rows(env)] == [stopped["id"]]
        assert run_counts(env) == [1]


@async_test
async def test_stopped_automatic_turn_without_a_message_is_not_reopened_after_restart(world):
    source = "sample-stopped-before-text"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        env.fake.auto_turn(sid, Wait(Gate()), after=base, input_id=source)
        automatic = await row_made(env)
        assert automatic["state"] == "running" and automatic["reply_message_id"] is None
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
        assert len(env.fake.calls_of("interrupt")) == 1
        assert follow_rows(env) == [] and await texts(env, tid) == ["첫 답"]

    world.clock.advance(20)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text="늦은 완료"), after=base, at=world.at(-10), input_id=source)
        env.runtime.ensure_background()
        await env.idle()
        assert await texts(env, tid) == ["첫 답"]
        assert follow_rows(env) == [] and run_counts(env) == [1]


@async_test
async def test_question_heard_again_does_not_hide_a_missed_answer(world):
    """꺼진 사이 끝난 내 질문과 줄 서 있다 새로 보낸 질문이 먼저 끝나도, 그 전에 끝난 자동 차례의 답은 채워진다."""
    async with world.run() as env:
        tid, first, sid = await answered(env)
        world.clock.advance(10)
        _, gate = await ask(env, tid)
        missed = world.at(5)
        world.clock.advance(20)
        queued = (await send(env, tid, "셋째", ["mira"]))["deliveries"][0]["id"]
        assert delivery_state(env, queued) == "queued"
    gate.open()
    world.clock.advance(100)
    for _ in range(2):
        async with world.run() as env:
            await env.idle()
            env.fake.auto_turn(sid, Complete(text="놓친 자동 답"), after=first, at=missed)
            await env.idle()
            assert await texts(env, tid) == ["첫 답", "이어진 답", "mira의 답: 셋째", "놓친 자동 답"]
            assert [r["follow_up_of"] for r in follow_rows(env)] == [first] and run_counts(env) == [1, 1, 1]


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
        assert [m.get("follow_up") for m in done if m["state"] == "completed"] == [None, True, True]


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


@async_test
async def test_missed_answer_hides_internal_title_without_renaming(world):
    async with world.run() as env:
        tid, _, sid = await answered(env)
        title = env.runtime.service.get_topic(tid)["title"]
    world.clock.advance(600)
    async with world.run() as env:
        await fill(env, sid, ("[[주제: {G0} 터미널 명령 실행]]\n명령을 마쳤습니다.", world.at(-100)))
        assert await texts(env, tid) == ["첫 답", "명령을 마쳤습니다."]
        assert env.runtime.service.get_topic(tid)["title"] == title


@async_test
async def test_interrupted_split_follow_up_uses_its_own_history_row(world):
    from test_reply_bubbles import correct

    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        gate = Gate()
        env.fake.auto_turn(sid, Delta("보고 중"), Wait(gate), Delta("확인 중"), Wait(Gate()),
                           after=base, input_id="auto-one")
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='보고 중'"))
        await correct(env, tid, "언제 끝나?")
        gate.open()
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='확인 중'"))
        mid = (await messages(env, tid))[-1]["id"]
    ended = world.at(5)
    world.clock.advance(100)
    for _ in range(2):
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete("보고 중\n\n\n확인 중입니다."), after=base, at=ended, input_id="auto-one")
            env.fake.auto_turn(sid, Complete("다른 보고"), after=base, at=ended + 1, input_id="auto-two")
            await env.idle()
            rows = await messages(env, tid)
            assert [m["text"] for m in rows[2:]] == ["보고 중", "언제 끝나?", "확인 중입니다.", "다른 보고"]
            assert rows[-2]["id"] == mid and rows[-2]["state"] == "completed"
            assert env.runtime.store.scalar("SELECT follow_input_id FROM messages WHERE id=?", (mid,)) == "auto-one"
            assert not env.runtime.store.scalar("SELECT 1 FROM deliveries WHERE state!='done'")
        world.clock.advance(10)


@async_test
async def test_legacy_completed_split_is_not_replayed_when_only_its_earlier_part_has_the_input(world):
    from test_reply_bubbles import correct

    source = "sample-legacy-split-input"
    async with world.run() as env:
        tid, base, sid = await answered(env)
        world.clock.advance(10)
        resume = Gate()
        env.fake.auto_turn(sid, Delta("먼저"), Wait(resume), Delta("완료"), Complete("먼저\n\n\n완료"),
                           after=base, input_id=source)
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE text='먼저'"))
        await correct(env, tid, "지금 상태는?")
        resume.open()
        await env.idle()
        (saved,) = follow_rows(env)
        assert saved["state"] == "done"
        ended = world.at()
        assert env.runtime.store.scalar("SELECT follow_input_id FROM messages WHERE reply_part_of=?", (saved["id"],)) == source
        env.runtime.store.run("UPDATE messages SET follow_input_id=NULL WHERE id=?", (saved["reply_message_id"],))
        world.clock.advance(10)
        env.fake.script("mira", Complete(text="새 질문의 답"))
        latest = (await ok_message(env, tid, text="새 질문", to=["mira"]))["deliveries"][0]["id"]
        await env.idle()
        before = await texts(env, tid)

    world.clock.advance(10)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text="뒤늦은 재생"), after=latest, at=world.at(-1), input_id=source)
        env.fake.auto_turn(sid, Complete(text="같은 초 새 자동 답"), after=base, at=ended, input_id="sample-new-split-input")
        env.runtime.ensure_background()
        await env.idle()
        assert await texts(env, tid) == before + ["같은 초 새 자동 답"]
        kept, added = follow_rows(env)
        assert kept["id"] == saved["id"] and added["follow_up_of"] == base
