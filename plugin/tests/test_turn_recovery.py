"""듣지 못한 사이의 차례를 Hermes의 대기 목록·대화 기록과 맞춘다(계약 1.5·2·6절, 수락 기준 AC16~AC19·AC21·AC23의 어댑터 쪽).

재생할 수 없는 끊김은 가짜 게이트웨이의 재생 고리(`session.epoch`)를 바꿔 만든다.
"""

from __future__ import annotations

import asyncio
import threading
import time

import pytest

from fake_gateway import Approve, Complete, Delta, Hold, Tool
from harness import async_test, wait_for as until
from hejo_app import auto_turns
from hejo_app.adapter import GatewayRunner
from hejo_app.auto_turns import finished_turns
from hejo_app.constants import FOLLOW_UP_WATCH_HOURS
from hejo_app.runner import HermesError, SessionRef
from test_auto_turns import Direct, Listener, read, row
from test_turn_admission import collect, open_ref


class Scene:
    """가짜 게이트웨이의 세션 하나와 그것을 듣는 어댑터."""

    def __init__(self, gateway, pool, runner, ref):
        self.gateway, self.pool, self.runner, self.ref = gateway, pool, runner, ref
        self.session, self.listener = gateway.sessions[ref.hermes_session_id], Listener(runner)
        self.kinds: list[str] = []
        self._gates: list[threading.Event] = []
        pool.watch_backoff, original = (0.01,), pool.on_event

        def spy(profile, stored, params):
            original(profile, stored, params)
            self.kinds.append(params["type"])

        pool.on_event = spy

    @classmethod
    async def open(cls, gateway, pool, runner=None):
        runner = runner or GatewayRunner(pool)
        return cls(gateway, pool, runner, await open_ref(runner))

    def gate(self) -> threading.Event:
        return threading.Event()

    async def auto(self, *steps, **kwargs):
        return await asyncio.to_thread(self.gateway.auto_turn, self.session.id, *steps, **kwargs)

    async def typed(self, *steps):
        return await asyncio.to_thread(self.gateway.typed_turn, self.session.id, *steps)

    async def idle(self):
        await until(lambda: not self.session.pumping)

    async def running(self):
        """줄 선 것 없이 하나가 돌고 있다."""
        await until(lambda: self.session.running and not self.session.queue)

    async def gap(self, *during, lost=True):
        """끊고 `during`을 차례로 한 뒤 다시 붙어 맞출 때까지 기다린다. `lost`면 재생할 수 없다."""
        attach, original, ups, downs = threading.Event(), self.pool._attach, self.kinds.count("_recovered"), self.kinds.count("_disconnected")  # noqa: SLF001

        def held(profile):
            attach.wait(5)
            return original(profile)

        self.pool._attach = held  # noqa: SLF001 - 다시 붙는 때를 시험이 정한다
        await asyncio.to_thread(self.gateway.drop_all)
        await until(lambda: self.kinds.count("_disconnected") > downs)
        for step in during:
            await step
        if lost:
            self.session.epoch, self.session.ring = f"restarted-{ups}", []
        self.pool._attach = original  # noqa: SLF001
        attach.set()
        await until(lambda: self.kinds.count("_recovered") > ups)

    async def settle(self):
        """넘어올 것이 있었다면 넘어왔을 만큼 기다린다: 뒤에 낸 자동 차례가 끝까지 도착하면 앞의 것도 모두 왔다."""
        count = len(self.listener.turns)
        await self.auto(Complete("표지"))
        await until(lambda: any(e[-1:] and e[-1].get("text") == "표지" for e in self.listener.events[count:]))
        self.listener.turns, self.listener.events = self.listener.turns[:-1], self.listener.events[:-1]
        self.listener.tasks.pop()

    @property
    def handed(self) -> list[tuple]:
        """넘어온 차례마다 (질문·앞 전달, resumed, 끝, 글). 끝은 정확히 하나여야 한다."""
        out = []
        for turn, events in zip(self.listener.turns, self.listener.events):
            done = [e for e in events if e["type"] == "completed"]
            assert len(done) <= 1
            out.append((turn.after, turn.resumed, *((done[0]["status"], done[0]["text"]) if done else (None, None))))
        return out


def users(session):
    return [r for r in session.messages if r["role"] == "user"]


# -- 끊긴 사이 끝난 차례 ------------------------------------------------------------------------------------------------
@async_test
async def test_answers_missed_while_away_are_handed_once_in_order(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    await collect(s.runner, s.ref, "dlv_1")
    before = time.time()
    await s.gap(s.auto(Tool("terminal", "ls"), Complete("하나")), s.auto(Complete("둘"), kind="internal_notification"),
                s.auto(Complete("셋"), kind=None), s.idle())
    await s.listener.finished(3)
    expected = [("dlv_1", False, "complete", text) for text in ("하나", "둘", "셋")]
    assert s.handed == expected
    times = [turn.at for turn in s.listener.turns]
    assert times == sorted(times) and before <= times[0] <= times[-1] <= time.time()
    for _ in range(3):  # 거듭 끊겨도 다시 넘기지 않는다
        await s.gap()
    await s.gap(s.auto(Complete("넷")), s.idle())
    await s.listener.finished(4)
    await s.settle()
    assert s.handed == [*expected, ("dlv_1", False, "complete", "넷")]


@async_test
async def test_two_turns_that_ended_at_the_same_moment_are_both_handed(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)

    async def same_time():
        for message in s.session.messages:
            message["timestamp"] = int(time.time())

    await collect(s.runner, s.ref, "dlv_1")
    s.session.messages[-1]["timestamp"] -= 10
    s.runner._turns.session("mira", s.session.id).mark -= 10  # noqa: SLF001 - 내 답은 10초 전에 끝났다
    await s.gap(s.auto(Complete("하나")), s.auto(Complete("둘")), s.idle(), same_time())
    await s.listener.finished(2)
    await s.gap()
    await s.settle()
    assert [text for *_, text in s.handed][:2] == ["하나", "둘"] and len({t.at for t in s.listener.turns}) == 1


@async_test
async def test_turns_heard_live_are_not_handed_again_after_a_lost_gap(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Complete("내 답"))
    await s.auto(Complete("먼저 들은 답"))
    await s.listener.finished(1)
    assert (await collect(s.runner, s.ref, "dlv_1"))[-1]["text"] == "내 답"
    await s.auto(Complete("나중 들은 답"))
    await s.listener.finished(2)
    await s.idle()
    for _ in range(2):
        await s.gap()
    await s.settle()
    assert s.handed == [(None, False, "complete", "먼저 들은 답"), ("dlv_1", False, "complete", "나중 들은 답")]


@async_test
async def test_question_whose_listener_left_is_not_handed_by_the_same_process(fake_gateway, gateway_pool):
    """엔진이 이미 닫은 전달이다. 끊긴 사이 끝나도, 듣는 중에 끝나도 넘기지 않는다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, seen = s.gate(), asyncio.Event()
    fake_gateway.script("mira", Delta("하나"), Hold(gate), Complete("버린 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    await asyncio.wait_for(seen.wait(), 5)
    turn.cancel()
    await asyncio.gather(turn, return_exceptions=True)
    await s.gap()
    gate.set()
    await s.idle()
    await s.gap()
    await s.settle()
    assert s.handed == []


@async_test
async def test_text_from_another_screen_and_interrupted_turns_are_not_handed(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)

    async def stop():
        await s.running()
        s.session.interrupted = True
        await s.idle()

    await s.gap(s.typed(Complete("남의 답")), s.idle(), s.auto(Delta("쓰다 만"), Hold(s.gate())), stop(),
                s.auto(Complete("끝난 답")), s.idle())
    await s.listener.finished(1)
    await s.settle()
    assert s.handed == [(None, False, "complete", "끝난 답")]


@async_test
async def test_only_turns_of_the_last_day_are_handed(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)

    async def age():
        for message in s.session.messages[:2]:
            message["timestamp"] -= FOLLOW_UP_WATCH_HOURS * 3600 + 5
        for message in s.session.messages[2:]:
            message["timestamp"] -= FOLLOW_UP_WATCH_HOURS * 3600 - 60

    await s.gap(s.auto(Complete("오래된 답")), s.auto(Complete("하루 안의 답")), s.idle(), age())
    await s.listener.finished(1)
    await s.settle()
    assert [text for *_, text in s.handed] == ["하루 안의 답"]


@async_test
async def test_finished_turns_are_handed_before_the_one_still_running(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await collect(s.runner, s.ref, "dlv_1")
    await s.gap(s.auto(Complete("끝난 답")), s.auto(Delta("중"), Hold(gate), Complete("도는 답")), s.running())
    await s.gap()  # 도는 차례도 두 번 열지 않는다
    gate.set()
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [("dlv_1", False, "complete", "끝난 답"), ("dlv_1", False, "complete", "도는 답")]
    assert [turn.at is None for turn in s.listener.turns] == [False, True]


# -- 새 프로세스 -------------------------------------------------------------------------------------------------------
@async_test
async def test_new_process_finds_ended_and_running_turns_of_a_saved_session(fake_gateway, gateway_pool):
    """HEJO가 다시 시작됐다: 전에 낸 질문은 `resumed`로, 자동 차례는 그대로 넘긴다. 다른 화면의 글은 넘기지 않는다."""
    fake_gateway.add_session("mira", "saved")
    session, gate = fake_gateway.sessions["saved"], threading.Event()

    def put(steps, delivery):
        user = {"content": "일", "display_metadata": {"submission_id": delivery}}
        asyncio.run_coroutine_threadsafe(
            fake_gateway._enqueue(session, steps, {}, user, input_id=delivery, automation=False), fake_gateway._loop).result(5)  # noqa: SLF001

    await asyncio.to_thread(put, [Complete("끝난 질문의 답")], "dlv_old")
    await asyncio.to_thread(fake_gateway.auto_turn, "saved", Complete("끝난 알림의 답"))
    await asyncio.to_thread(fake_gateway.typed_turn, "saved", Complete("남의 답"))
    await asyncio.to_thread(put, [Delta("앞 "), Hold(gate), Delta("뒤"), Complete("도는 질문의 답")], "dlv_run")
    await until(lambda: session.running and not session.queue)
    s = Scene(fake_gateway, gateway_pool, GatewayRunner(gateway_pool), SessionRef("mira", "saved"))
    s.runner.watch_sessions([s.ref])
    await until(lambda: len(s.listener.turns) == 3)
    gate.set()
    await s.listener.finished(3)
    await s.gap()
    await s.settle()
    assert s.handed == [("dlv_old", True, "complete", "끝난 질문의 답"), ("dlv_old", False, "complete", "끝난 알림의 답"),
                        ("dlv_run", True, "complete", "도는 질문의 답")]
    assert [turn.at is None for turn in s.listener.turns] == [False, False, True]


@async_test
async def test_new_session_has_nothing_to_reconcile(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    await collect(s.runner, s.ref, "dlv_1")
    assert s.listener.turns == [] and "_recovered" not in s.kinds and fake_gateway.calls_of("session.resume") == []


# -- 열려 있던 자동 차례 ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("ending,expected", [
    ("complete", ("complete", "전체 답")), ("interrupted", ("interrupted", "쓰다 ")), ("hidden", ("interrupted", "")), ("gone", ("error", "")),
])
@async_test
async def test_open_turn_that_ended_while_away_closes_with_its_own_end(fake_gateway, gateway_pool, ending, expected):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Delta("쓰다 "), Hold(gate), Complete("전체 답"))
    await until(lambda: s.listener.events and len(s.listener.events[0]) == 2)

    async def end():
        if ending in ("interrupted", "hidden"):
            s.session.interrupted = True
        gate.set()
        await s.idle()
        if ending == "hidden":  # Hermes는 답을 쓰기 전에 중단된 차례에 숨긴 빈 행만 남긴다
            s.session.messages[-1].update(content="", display_kind="hidden")
        elif ending == "gone":
            s.session.messages.clear()

    await s.gap(end())
    await s.gap(s.auto(Complete("다음 답")), s.idle())
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [(None, False, *expected), (None, False, "complete", "다음 답")]


@pytest.mark.parametrize("ending", ["ended", "running", "replayed"])
@async_test
async def test_answer_still_arrives_after_a_gap_so_long_that_the_turn_was_closed(fake_gateway, gateway_pool, monkeypatch, ending):
    """오래 끊겨 오류로 닫은 차례라도 다시 붙으면 진짜 답이 새 차례로 한 번 온다."""
    monkeypatch.setattr(auto_turns, "RECOVERY_SECONDS", 0.05)
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Delta("쓰다 "), Hold(gate), Complete("전체 답"))
    await until(lambda: s.listener.events and len(s.listener.events[0]) == 2)

    async def away():
        await s.listener.finished(1)
        if ending != "running":
            gate.set()
            await s.idle()

    await s.gap(away(), lost=ending != "replayed")
    gate.set()
    await s.listener.finished(2)
    await s.gap()
    await s.settle()
    assert s.handed == [(None, False, "error", ""), (None, False, "complete", "전체 답")]


@pytest.mark.parametrize("lost", [True, False])
@async_test
async def test_request_waiting_in_a_turn_closed_by_a_long_gap_comes_back(fake_gateway, gateway_pool, monkeypatch, lost):
    """허락을 기다리는 차례는 새 이벤트를 내지 않는다. 오류로 닫은 뒤 다시 붙으면 허락이 새 차례에 뜨고, 답하면 이어진다."""
    monkeypatch.setattr(auto_turns, "RECOVERY_SECONDS", 0.05)
    s = await Scene.open(fake_gateway, gateway_pool)
    await s.auto(Approve("rm"), Complete("답"))
    await until(lambda: s.listener.events and s.listener.events[0] and s.listener.events[0][-1]["type"] == "approval")
    await s.gap(s.listener.finished(1), lost=lost)
    await until(lambda: len(s.listener.events) == 2 and s.listener.events[1] and s.listener.events[1][-1]["type"] == "approval")
    await asyncio.to_thread(s.runner.respond_approval, s.ref, s.listener.events[1][-1]["request_id"], "once")
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [(None, False, "error", ""), (None, False, "complete", "답")]
    assert [e["type"] for e in s.listener.events[1]].count("approval") == 1


@async_test
async def test_open_turn_and_the_next_one_that_both_ended_while_away_keep_their_own_answers(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate), Complete("열린 답"))
    await until(lambda: s.listener.events)
    await s.auto(Complete("다음 답"))
    gate_open = asyncio.to_thread(gate.set)
    await s.gap(gate_open, s.idle())
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [(None, False, "complete", "열린 답"), (None, False, "complete", "다음 답")]


@async_test
async def test_open_turn_that_is_still_running_goes_on_over_repeated_gaps(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Delta("앞"), Hold(gate), Delta("뒤"), Complete("전체 답"))
    await until(lambda: s.listener.events and len(s.listener.events[0]) == 2)
    for lost in (True, True, False, True):
        await s.gap(lost=lost)
    gate.set()
    await s.listener.finished(1)
    assert s.handed == [(None, False, "complete", "전체 답")]
    assert [e["type"] for e in s.listener.events[0]].count("started") == 1


@pytest.mark.parametrize("raised", ["before", "away"])
@async_test
async def test_request_of_an_auto_turn_is_shown_once_and_can_be_answered(fake_gateway, gateway_pool, raised):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate), Approve("rm x"), Complete("답"))
    await until(lambda: s.listener.events)
    asked = lambda: [e["request_id"] for events in s.listener.events for e in events if e["type"] == "approval"]  # noqa: E731

    async def ask():
        gate.set()
        await until(lambda: s.session.prompts)

    if raised == "before":
        gate.set()
        await until(asked)
    await s.gap(ask())
    await s.gap()
    await until(asked)
    await asyncio.to_thread(s.runner.respond_approval, s.ref, asked()[0], "once")
    await s.listener.finished(1)
    assert len(asked()) == 1 and s.handed == [(None, False, "complete", "답")]


# -- 낡은 스냅숏 --------------------------------------------------------------------------------------------------------
def stale_resume(monkeypatch, gateway, after_snapshot):
    """`session.resume`이 스냅숏을 만든 뒤 `after_snapshot`이 끝나야 응답한다. 그 사이 이벤트는 응답보다 먼저 간다."""
    original = gateway._call  # noqa: SLF001

    async def call(ws, profile, method, params):
        result = await original(ws, profile, method, params)
        if method == "session.resume":
            await after_snapshot()
        return result

    monkeypatch.setattr(gateway, "_call", call)


@async_test
async def test_turns_that_end_or_start_after_the_snapshot_open_and_close_once(fake_gateway, gateway_pool, monkeypatch):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate), Complete("도는 답"))
    await s.auto(Delta("뒤"), Complete("줄 섰던 답"))
    await until(lambda: s.listener.events)

    async def finish_all():
        gate.set()
        await until(lambda: not s.session.pumping)

    stale_resume(monkeypatch, fake_gateway, finish_all)
    await s.gap()
    await s.listener.finished(2)
    await s.gap()
    await s.settle()
    assert s.handed == [(None, False, "complete", "도는 답"), (None, False, "complete", "줄 섰던 답")]


@async_test
async def test_first_attach_with_events_ahead_of_the_response_hands_each_turn_once(fake_gateway, gateway_pool, monkeypatch):
    fake_gateway.add_session("mira", "saved")
    s = Scene(fake_gateway, gateway_pool, GatewayRunner(gateway_pool), SessionRef("mira", "saved"))
    gate = s.gate()
    await s.auto(Complete("끝난 답"))
    await s.auto(Hold(gate), Complete("도는 답"))
    await s.running()

    async def finish_all():
        gate.set()
        await until(lambda: not s.session.pumping)

    stale_resume(monkeypatch, fake_gateway, finish_all)
    s.runner.watch_sessions([s.ref])
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [(None, False, "complete", "끝난 답"), (None, False, "complete", "도는 답")]


# -- 임자: 대기 목록의 행 -------------------------------------------------------------------------------------------------
@async_test
async def test_events_before_the_row_wait_for_it():
    d = Direct()
    d.emit("message.start", "a1")
    d.emit("message.delta", "a1", text="하나")
    d.pending(row("a2", status="queued"))
    assert d.turns == []
    d.pending(row("a1"), row("a2", status="queued"))
    d.emit("message.complete", "a1", text="하나", status="complete")
    d.pending(row("a2", status="queued"))
    assert [e.get("text") for e in await read(d.turns[0])] == [None, "하나", "하나"] and len(d.turns) == 1


def test_turn_without_a_row_is_never_handed():
    d = Direct()
    for text in ("하나", "둘"):
        d.emit("message.start", text)
        d.emit("message.complete", text, text=text, status="complete")
        d.pending()
    assert d.turns == []


def test_question_of_a_former_process_is_handed_as_resumed_only_when_it_starts():
    d = Direct()
    d.submit("dlv_mine", "m1")
    d.pending(row("m0", "dlv_old", "queued"), row("m1", "dlv_mine", "queued"), row("t1", "tui-9", "queued"))
    assert d.turns == []
    for admission, input_id in (("m0", "dlv_old"), ("m1", "dlv_mine"), ("t1", "tui-9")):
        d.start(admission, input_id)
        d.emit("message.complete", admission, text="답", status="complete")
    assert [(t.after, t.resumed, t.at) for t in d.turns] == [("dlv_old", True, None)]


# -- 내 질문 ----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("refused", [False, True])
@async_test
async def test_question_in_a_stuck_queue_is_cancelled_and_closed(fake_gateway, gateway_pool, monkeypatch, refused):
    """멈춘 대기열에 남은 내 질문은 취소하고 오류로 닫는다. 취소하지 못했으면 나중에 실행될 수 있다고 알린다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Complete("실행되면 안 된다"))
    await asyncio.to_thread(fake_gateway.hold_queue, s.session.id)
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.session.queue)
    if refused:
        original = gateway_pool.rpc

        async def rpc(profile, method, params):
            if method == "prompt.cancel":
                raise HermesError("거절")
            return await original(profile, method, params)

        monkeypatch.setattr(gateway_pool, "rpc", rpc)
    async with asyncio.timeout(10):
        await s.gap()
        events = await turn
    assert (events[-1]["type"], events[-1]["status"], events[-1]["text"]) == ("completed", "error", "")
    assert ("나중에 실행될 수 있습니다" in events[-1]["error"]) is refused
    assert bool(s.session.queue) is refused and s.listener.turns == []
    if not refused:
        await asyncio.to_thread(fake_gateway.hold_queue, s.session.id, False)
        fake_gateway.script("mira", Complete("다음 답"))
        assert (await collect(s.runner, s.ref, "dlv_2"))[-1]["text"] == "다음 답"


@pytest.mark.parametrize("stopped", [False, True])
@async_test
async def test_my_question_keeps_its_own_end_over_repeated_gaps(fake_gateway, gateway_pool, monkeypatch, stopped):
    monkeypatch.setattr("hejo_app.adapter.RECONNECT_BACKOFF_SECONDS", (0.01,))
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, seen = s.gate(), asyncio.Event()
    fake_gateway.script("mira", Delta("앞"), Hold(gate), Complete("내 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))

    async def end():
        s.session.interrupted = stopped
        gate.set()
        await s.idle()

    async with asyncio.timeout(10):
        await seen.wait()
        await s.gap()
        await s.gap()
        await s.gap(s.auto(Complete("알림 답")), end())
        events = await turn
    assert [(e["status"], e["text"]) for e in events if e["type"] == "completed"] == [("interrupted", "앞") if stopped else ("complete", "내 답")]
    await s.listener.finished(1)
    await s.settle()
    assert s.handed == [("dlv_1", False, "complete", "알림 답")]


@async_test
async def test_request_of_my_question_raised_while_away_is_shown_once(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, events = s.gate(), []
    fake_gateway.script("mira", Delta("앞"), Hold(gate), Approve("rm x"), Complete("답"))

    async def ask():
        from hejo_app.runner import TurnRequest
        async for event in s.runner.run_turn(TurnRequest(s.ref, "dlv_1", "일")):
            events.append(event)
            if event["type"] == "approval":
                await asyncio.to_thread(s.runner.respond_approval, s.ref, event["request_id"], "once")

    async def raise_it():
        gate.set()
        await until(lambda: s.session.prompts)

    async with asyncio.timeout(10):
        turn = asyncio.create_task(ask())
        await until(lambda: any(e["type"] == "delta" for e in events))
        await s.gap(raise_it())
        await turn
    assert [e["type"] for e in events].count("approval") == 1 and events[-1]["text"] == "답"


# -- 중단 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("behind", [False, True])
@async_test
async def test_interrupt_before_the_receipt_cancels_the_question(fake_gateway, gateway_pool, monkeypatch, behind):
    """제출의 응답을 기다리는 중에 중단했다. 접수번호를 받자마자 취소하고, 앞에서 도는 차례도 멈춘다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    release, original = asyncio.Event(), fake_gateway._call  # noqa: SLF001
    if behind:
        await s.auto(Delta("앞 차례"), Hold(s.gate()))
        await until(lambda: s.listener.events)
    fake_gateway.script("mira", Delta("시작"), Hold(s.gate()), Complete("끝까지 감"))

    async def call(ws, profile, method, params):
        result = await original(ws, profile, method, params)
        if method == "prompt.submit":
            await until(release.is_set)
        return result

    monkeypatch.setattr(fake_gateway, "_call", call)
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await until(lambda: fake_gateway.calls_of("prompt.submit"))
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        assert fake_gateway.calls_of("prompt.cancel") == []
        release.set()
        events = await turn
    assert events[-1]["status"] == "interrupted" and len(fake_gateway.calls_of("prompt.cancel")) == 1
    assert [status for _, _, status, _ in s.handed] == (["interrupted"] if behind else [])


@async_test
async def test_interrupt_before_the_question_is_sent_cancels_it(fake_gateway, gateway_pool, monkeypatch):
    """세션을 준비하는 중에 중단했다. 접수되자마자 취소한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    waiting, release, original = asyncio.Event(), threading.Event(), gateway_pool.subscribe
    loop = asyncio.get_running_loop()
    fake_gateway.script("mira", Delta("시작"), Hold(s.gate()), Complete("끝까지 감"))

    async def subscribe(*args):
        result = await original(*args)
        loop.call_soon_threadsafe(waiting.set)
        await asyncio.to_thread(release.wait, 5)
        return result

    monkeypatch.setattr(gateway_pool, "subscribe", subscribe)
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await waiting.wait()
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        release.set()
        events = await turn
    assert events[-1]["status"] == "interrupted" and len(fake_gateway.calls_of("prompt.cancel")) == 1


@async_test
async def test_snapshot_from_before_the_question_does_not_end_it(fake_gateway, gateway_pool, monkeypatch):
    """질문을 내기 직전에 끊겼고 다른 호출이 먼저 다시 이었다. 그때의 기록에 이 질문이 없다고 오류로 닫지 않는다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, original = s.gate(), s.runner._submit  # noqa: SLF001
    fake_gateway.script("mira", Delta("쓰는 "), Hold(gate), Complete("내 답"))

    async def submit(profile, stored, state, *args):
        s.session.epoch, s.session.ring = "restarted", []
        await asyncio.to_thread(fake_gateway.drop_all)
        while state.subscribed:
            await asyncio.sleep(0.01)
        await gateway_pool.ensure_session(profile, stored)
        assert state.missed is not None
        return await original(profile, stored, state, *args)

    monkeypatch.setattr(s.runner, "_submit", submit)
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await s.running()
        await asyncio.sleep(0.8)  # 다시 잇기 전 대기(0.5초)가 지난 뒤에 끝낸다
        gate.set()
        events = await turn
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "내 답")


# -- 보안 입력·금고가 보는 이벤트 -----------------------------------------------------------------------------------------
@async_test
async def test_secure_input_watches_from_the_moment_the_turn_starts_listening(fake_gateway, gateway_pool, monkeypatch):
    """구독과 같은 연결 스레드에서 만들어, 구독 뒤의 이벤트를 하나도 놓치지 않는다."""
    made = []

    class Watching:
        def __init__(self, profile, stored, delivery, state):
            self.thread, self.first, self.seen = threading.current_thread(), state.last_seq, []
            made.append(self)

        def observe(self, params):
            self.seen.append(params.get("seq"))
            return params

        def confirm(self, *args):
            pass

        dispatch = confirm

        def close(self):
            pass

    monkeypatch.setattr("hejo_app.head.secure_input_relay.SecureInputTurn", Watching)
    s = await Scene.open(fake_gateway, gateway_pool)
    s.runner.secure_input_listener = lambda *args: None
    await s.auto(*[Delta(str(n)) for n in range(200)], Complete("앞"))
    await collect(s.runner, s.ref, "dlv_1")
    (watching,) = made
    assert watching.thread is gateway_pool._thread  # noqa: SLF001
    assert watching.seen == list(range(watching.first + 1, watching.first + 1 + len(watching.seen)))


@async_test
async def test_vault_completion_never_sees_another_admission(fake_gateway, gateway_pool, monkeypatch):
    from hejo_app.head.vault_relay import VaultCompletion

    seen, original = [], VaultCompletion.observe

    def observe(self, params):
        seen.append(params.get("admission_id"))
        return original(self, params)

    monkeypatch.setattr(VaultCompletion, "observe", observe)
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    fake_gateway.script("mira", Complete("내 답"))
    ahead = await s.auto(Hold(gate), Delta("앞"), Complete("앞 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.session.queue)
    gate.set()
    assert (await turn)[-1]["text"] == "내 답"
    assert seen and ahead not in seen


# -- 기록에서 끝난 차례 뽑기(순수 함수) -------------------------------------------------------------------------------------
def user(delivery=None, kind=None, key="m", **extra):
    return {"role": "user", "content": "글", "message_id": key, "display_kind": kind, "display_metadata": {"submission_id": delivery}, "timestamp": 1.0, **extra}


def reply(text, at=2.0, reason="stop", **extra):
    return {"role": "assistant", "content": text, "finish_reason": reason, "timestamp": at, **extra}


def test_finished_turns_read_owner_answer_and_end():
    turns = finished_turns({"messages": [
        user("dlv_1"), reply("중간", 2.0, "tool_calls"), {"role": "tool", "content": "{}"}, user(kind="steer", key=None),
        reply("쓰다 만 글", 2.5, None), user(key=None), reply("답 1", 3),  # 다른 화면에서 끼워 넣은 글과 고쳐 쓴 글은 같은 차례다
        user("req-1", "process_complete"), reply("알림 답", 4.0),
        user("dlv_1", display_metadata={"submission_id": "dlv_1", "model_only": True}),  # 압축이 만든 사본
        reply("[CONTEXT COMPACTION — REFERENCE ONLY] 요약", 4.5, None),  # 압축이 만든 요약
        reply("[PRIOR CONTEXT — for reference only; not a new message]\n앞 답과 요약", 4.6),
        user(), reply("남의 답", 5.0),
        user(kind="process_complete"), reply("", 6.0, "interrupted", display_kind="hidden"),
        user(kind="process_complete"), reply("실패 알림", 7.0, display_kind="failed_turn"),
        user("dlv_2"),
    ]})
    assert [(t.delivery, t.auto, t.after, t.status, t.text, t.at) for t in turns] == [
        ("dlv_1", False, None, "complete", "답 1", 3.0), (None, True, "dlv_1", "complete", "알림 답", 4.0),
        (None, False, "dlv_1", "complete", "남의 답", 5.0), (None, True, "dlv_1", "interrupted", "", 6.0),
        (None, True, "dlv_1", "error", "", 7.0), ("dlv_2", False, "dlv_1", "error", "", None)]


@pytest.mark.parametrize("status,mine", [("started", False), ("unknown", False), ("queued", True)])
def test_running_turn_is_not_finished(status, mine):
    messages = [user("dlv_1", key="m1"), reply("답", 2.0), user(kind="x", key="알림 1"), reply("쓰는 중", 3.0)]

    def texts(*rows):
        return [t.text for t in finished_turns({"messages": messages, "pending": list(rows)})]

    assert texts(row("a1", "알림 1", status)) == ["답"] + ["쓰는 중"] * mine
    assert texts(row("m1", "dlv_1", status)) == ["답"] * mine + ["쓰는 중"]
    assert texts(row("a2", "알림 2", status)) == ["답", "쓰는 중"]  # 막 시작해 아직 기록이 없는 차례 때문에 앞 차례를 빼지 않는다


@pytest.mark.parametrize("snapshot", [
    {}, {"messages": None}, {"messages": "글"}, {"messages": [None, 3, "x", {}, {"role": "assistant", "content": "앞이 없는 답"}]},
    {"messages": [], "pending": "x"}, {"messages": [], "pending": [None, {"admission_id": 3}]},
])
def test_odd_snapshots_have_no_finished_turns(snapshot):
    assert finished_turns(snapshot) == []


@async_test
async def test_open_turn_without_a_record_does_not_take_the_next_answer():
    d = Direct()
    d.emit("message.start", "a1")
    d.pending(row("a1", "알림 1", automation=True))
    d.cut()
    now = time.time()
    d.rejoin(user(kind="x", key="알림 2"), reply("다음 답", now))
    first, second = [(await read(turn))[-1] for turn in d.turns]
    assert (first["status"], first["text"], second["status"], second["text"]) == ("error", "", "complete", "다음 답")


def test_answer_without_text_or_time_is_not_an_answer():
    turns = finished_turns({"messages": [user(kind="x", display_metadata="x"), reply([{"type": "text"}], "3"), user(kind="x"), reply("답", True)]})
    assert [(t.status, t.at) for t in turns] == [("error", None), ("complete", None)]
