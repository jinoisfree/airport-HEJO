"""듣지 못한 사이의 차례를 Hermes의 대기 목록·대화 기록과 맞춘다(계약 1.5·2·6절, 수락 기준 AC16~AC19·AC21·AC23의 어댑터 쪽).

재생할 수 없는 끊김은 가짜 게이트웨이의 재생 고리(`session.epoch`)를 바꿔 만든다.
"""

from __future__ import annotations

import asyncio
import threading
import time

import pytest

from fake_gateway import Approve, Complete, Delta, Hold, Refusal, Tool
from harness import async_test, wait_for as until
from hejo_app import auto_turns
from hejo_app.adapter import GatewayRunner
from hejo_app.auto_turns import finished_turns
from hejo_app.constants import FOLLOW_UP_WATCH_HOURS
from hejo_app.hermes_gateway import GatewayPool, HermesCompat, RpcError
from hejo_app.runner import HermesError, HermesUnavailable, NotSubmitted, RunnerAttachment, SessionRef, TurnRequest
from test_auto_turns import Direct, Listener, read, row
from test_turn_admission import collect, open_ref

CRASHED = "Hermes가 갑자기 꺼져 작업을 끝내지 못했습니다"
BLOCKED = "다른 화면의 멈춘 작업 때문에 보내지 못했습니다"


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

    def shut(self) -> threading.Event:
        """돌려준 것을 `set()`할 때까지 다시 붙지 못하게 한다(붙기 응답이 늦다)."""
        attach, original = threading.Event(), self.pool._attach  # noqa: SLF001
        self.pool._attach = lambda profile: attach.wait(10) and original(profile)  # noqa: SLF001
        return attach

    def admission(self, delivery="dlv_1"):
        """어댑터가 아는 그 전달의 접수번호."""
        own = self.runner._turns.session("mira", self.session.id).issued.get(delivery)  # noqa: SLF001
        return own and own.admission

    async def settled(self, admission):
        """다른 화면이나 Hermes가 그 결과 모름을 풀어 줄이 다시 돈다."""
        async def go():
            self.gateway._settle(self.session, admission, "interrupted")  # noqa: SLF001
            await self.gateway._publish_pending(self.session)  # noqa: SLF001
            self.gateway._schedule(self.session)  # noqa: SLF001

        await asyncio.wrap_future(asyncio.run_coroutine_threadsafe(go(), self.gateway._loop))  # noqa: SLF001

    @property
    def handed(self) -> list[tuple]:
        """넘어온 차례마다 (앞 전달, 끝, 글). 끝은 정확히 하나여야 한다."""
        out = []
        for turn, events in zip(self.listener.turns, self.listener.events):
            done = [e for e in events if e["type"] == "completed"]
            assert len(done) <= 1
            out.append((turn.after, *((done[0]["status"], done[0]["text"]) if done else (None, None))))
        return out


@pytest.fixture(autouse=True)
def quick(monkeypatch):
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.01,))


def runs(session, delivery="dlv_1"):
    """Hermes가 그 글을 실행한 횟수."""
    return sum((r.get("display_metadata") or {}).get("submission_id") == delivery for r in session.messages if r["role"] == "user")


def ends(events):
    return [(e["status"], e["text"], e["error"]) for e in events if e["type"] == "completed"]


# -- 끊긴 사이 끝난 차례 ------------------------------------------------------------------------------------------------
@async_test
async def test_answers_missed_while_away_are_handed_once_in_order(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    await collect(s.runner, s.ref, "dlv_1")
    before = time.time()
    await s.gap(s.auto(Tool("terminal", "ls"), Complete("하나")), s.auto(Complete("둘"), kind="internal_notification"),
                s.auto(Complete("셋"), kind=None), s.idle())
    await s.listener.finished(3)
    expected = [("dlv_1", "complete", text) for text in ("하나", "둘", "셋")]
    assert s.handed == expected
    times = [turn.at for turn in s.listener.turns]
    assert times == sorted(times) and before <= times[0] <= times[-1] <= time.time()
    for _ in range(3):  # 거듭 끊겨도 다시 넘기지 않는다
        await s.gap()
    await s.gap(s.auto(Complete("넷")), s.idle())
    await s.listener.finished(4)
    await s.settle()
    assert s.handed == [*expected, ("dlv_1", "complete", "넷")]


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
    assert s.handed == [(None, "complete", "먼저 들은 답"), ("dlv_1", "complete", "나중 들은 답")]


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
    assert s.handed == [(None, "complete", "끝난 답")]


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
    assert s.handed == [("dlv_1", "complete", "끝난 답"), ("dlv_1", "complete", "도는 답")]
    assert [turn.at is None for turn in s.listener.turns] == [False, True]


# -- 새 프로세스 -------------------------------------------------------------------------------------------------------
@async_test
async def test_new_process_finds_ended_auto_turns_of_a_saved_session_but_not_its_own_questions(fake_gateway, gateway_pool):
    """HEJO가 다시 시작됐다: 자동 차례만 넘긴다. 전에 낸 질문은 끝났든 돌든 `run_turn`이 이어 듣고, 다른 화면의 글은 넘기지 않는다."""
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
    await s.listener.finished(1)
    gate.set()
    await s.idle()
    await s.gap()
    await s.auto(Complete("도는 질문 뒤의 알림"))
    await s.listener.finished(2)
    await s.settle()
    assert s.handed == [("dlv_old", "complete", "끝난 알림의 답"), ("dlv_run", "complete", "도는 질문 뒤의 알림")]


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
    assert s.handed == [(None, *expected), (None, "complete", "다음 답")]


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
    assert s.handed == [(None, "error", ""), (None, "complete", "전체 답")]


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
    assert s.handed == [(None, "error", ""), (None, "complete", "답")]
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
    assert s.handed == [(None, "complete", "열린 답"), (None, "complete", "다음 답")]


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
    assert s.handed == [(None, "complete", "전체 답")]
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
    assert len(asked()) == 1 and s.handed == [(None, "complete", "답")]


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
    assert s.handed == [(None, "complete", "도는 답"), (None, "complete", "줄 섰던 답")]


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
    assert s.handed == [(None, "complete", "끝난 답"), (None, "complete", "도는 답")]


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


def test_question_of_a_former_process_is_never_handed_but_is_what_the_next_auto_turn_follows():
    d = Direct()
    d.submit("dlv_mine", "m1")
    d.pending(row("m0", "dlv_old", "queued"), row("m1", "dlv_mine", "queued"), row("t1", "tui-9", "queued"))
    assert d.turns == []
    for admission, input_id in (("m0", "dlv_old"), ("m1", "dlv_mine"), ("t1", "tui-9")):
        d.start(admission, input_id)
        d.emit("message.complete", admission, text="답", status="complete")
    assert d.turns == []
    d.start("m2", "dlv_older")
    d.start("a1")
    assert [(t.after, t.at) for t in d.turns] == [("dlv_older", None)]


# -- 내 질문 ----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("connected", [False, True])
@pytest.mark.parametrize("refused", [False, True])
@async_test
async def test_question_in_a_stuck_queue_is_closed_only_when_its_cancel_is_confirmed(fake_gateway, gateway_pool, refused, connected):
    """앞 차례가 도는 동안 다른 화면이 대기열을 멈췄다. 거기 남은 내 질문은 취소를 확인한 때만 실패로 닫는다. 확인하지 못하면 닫지 않고
    되풀이한다(닫으면 나중에 실행된다)."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate))
    await s.running()
    fake_gateway.script("mira", Complete("실행되면 안 된다"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.admission() and s.session.queue)
    for _ in range(5 if refused else 0):
        fake_gateway.trouble("prompt.cancel", "storage_unavailable")
    async with asyncio.timeout(10):
        held = asyncio.to_thread(fake_gateway.hold_queue, s.session.id)
        await (held if connected else s.gap(held))
        if refused:
            await until(lambda: len(fake_gateway.calls_of("prompt.cancel")) == 5)
            assert not turn.done() and s.session.queue
        events = await turn
        assert ends(events) == [("error", "", BLOCKED)] and not s.session.queue
        gate.set()
        await asyncio.to_thread(fake_gateway.hold_queue, s.session.id, False)
        fake_gateway.script("mira", Complete("다음 답"))
        assert (await collect(s.runner, s.ref, "dlv_2"))[-1]["text"] == "다음 답"
    assert (runs(s.session), runs(s.session, "dlv_2")) == (0, 1)


@pytest.mark.parametrize("stopped", [False, True])
@async_test
async def test_my_question_keeps_its_own_end_over_repeated_gaps(fake_gateway, gateway_pool, stopped):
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
    assert s.handed == [("dlv_1", "complete", "알림 답")]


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


# -- 다시 시작한 뒤 이어 듣기 --------------------------------------------------------------------------------------------
@pytest.fixture
def restart(fake_gateway):
    """HEJO가 꺼졌다 켜졌다: 듣던 턴과 연결을 버리고 같은 세션을 새 프로세스로 연다."""
    pools = []

    async def again(scene, turn=None):
        if turn is not None:
            turn.cancel()
            await asyncio.gather(turn, return_exceptions=True)
        await asyncio.to_thread(scene.pool.close)
        pools.append(GatewayPool(attach=fake_gateway.attach, compat=HermesCompat()))
        return Scene(fake_gateway, pools[-1], GatewayRunner(pools[-1]), scene.ref)

    yield again
    for pool in pools:
        pool.close()


async def deliver(scene, delivery="dlv_1", **request):
    """엔진이 하는 대로: 이어 듣고, Hermes가 받은 적이 없을 때만 같은 번호로 보낸다."""
    try:
        return await collect(scene.runner, scene.ref, delivery, resumed=True)
    except NotSubmitted:
        return await collect(scene.runner, scene.ref, delivery, **request)


@pytest.mark.parametrize("times", [1, 3])
@pytest.mark.parametrize("when", ["running", "ended", "queued"])
@async_test
async def test_question_is_heard_to_its_own_end_after_restarts(fake_gateway, gateway_pool, restart, when, times):
    s = await Scene.open(fake_gateway, gateway_pool)
    ahead, gate = s.gate(), s.gate()
    if when == "queued":
        await s.auto(Hold(ahead), Complete("앞 알림"))
        await s.running()
    fake_gateway.script("mira", Delta("앞 "), Hold(gate), Delta("뒤"), Complete("앞 뒤"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(20):
        await until(lambda: s.session.queue if when == "queued" else runs(s.session))
        if when == "ended":
            gate.set()
            await s.idle()
        for _ in range(times):
            s = await restart(s, turn)
            s.runner.watch_sessions([s.ref])
            turn = asyncio.create_task(deliver(s))
            await until(lambda: turn.done() or s.admission())
        assert turn.done() is (when == "ended")
        ahead.set()
        gate.set()
        events = await turn
        await s.settle()
    assert ends(events) == [("complete", "앞 뒤", None)] and "알림" not in str(events)
    assert runs(s.session) == len(fake_gateway.calls_of("prompt.submit")) == 1
    assert s.handed == ([(None, "complete", "앞 알림")] if when == "queued" else [])


@pytest.mark.parametrize("sent", [True, False])
@async_test
async def test_restarted_process_waits_for_a_gateway_that_comes_up_late(fake_gateway, gateway_pool, restart, sent):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, turn = s.gate(), None
    fake_gateway.script("mira", Hold(gate), Complete("답", total=70))
    if sent:
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await until(lambda: runs(s.session))
    s = await restart(s, turn)
    fake_gateway.attach_fail, tried = True, fake_gateway.attach_count
    turn = asyncio.create_task(deliver(s))
    async with asyncio.timeout(10):
        await until(lambda: fake_gateway.attach_count > tried + 10)
        assert not turn.done()
        fake_gateway.attach_fail = False
        gate.set()
        events = await turn
    assert ends(events) == [("complete", "답", None)]
    assert runs(s.session) == len(fake_gateway.calls_of("prompt.submit")) == 1
    # 처음 보내는 글은 새 프로세스에서도 토큰을 재고 도구 진행 모드를 둔다
    assert events[-1]["tokens"] == (None if sent else 70)
    assert len(fake_gateway.calls_of("config.set")) == (1 if sent else 2)


@async_test
async def test_open_request_is_shown_again_after_a_restart_and_can_be_answered(fake_gateway, gateway_pool, restart):
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Approve("rm x"), Complete("답"))
    turn, events = asyncio.create_task(collect(s.runner, s.ref, "dlv_1")), []
    await until(lambda: s.session.prompts)
    s = await restart(s, turn)
    async with asyncio.timeout(10):
        async for event in s.runner.run_turn(TurnRequest(s.ref, "dlv_1", "일", resumed=True)):
            events.append(event)
            if event["type"] == "approval":
                await asyncio.to_thread(s.runner.respond_approval, s.ref, event["request_id"], "once")
    assert [e["request_id"] for e in events if e["type"] == "approval"] == list(s.session.prompts)
    assert ends(events) == [("complete", "답", None)] and runs(s.session) == 1


@pytest.mark.parametrize("queued", [False, True])
@async_test
async def test_interrupt_after_a_restart_stops_the_question(fake_gateway, gateway_pool, restart, queued):
    s = await Scene.open(fake_gateway, gateway_pool)
    if queued:
        await s.auto(Hold(s.gate()))
        await s.running()
    fake_gateway.script("mira", Delta("쓰다 만"), Hold(s.gate()))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.session.queue if queued else runs(s.session))
    s = await restart(s, turn)
    turn = asyncio.create_task(deliver(s))
    async with asyncio.timeout(10):
        await until(s.admission)
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        events = await turn
        await s.idle()
    assert [status for status, _, _ in ends(events)] == ["interrupted"] and runs(s.session) == (0 if queued else 1)


@pytest.mark.parametrize("change", [None, "context", "file"])
@pytest.mark.parametrize("late", ["before", "after"])
@async_test
async def test_submission_that_arrives_only_after_the_restart_runs_once(fake_gateway, gateway_pool, restart, tmp_path, change, late):
    """접수를 보낸 직후 꺼졌고, 새 프로세스가 붙은 뒤에야 그 접수가 도착한다. 그새 맥락이나 첨부 이름이 달라져도 두 번 실행하지 않는다."""
    (tmp_path / "a.txt").write_text("내용")
    request = {"context_block": "맥락", "attachments": (RunnerAttachment("file", "a.txt", "text/plain", str(tmp_path / "a.txt")),)}
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.trouble("prompt.submit")  # 게이트웨이에 닿기 전에 끊긴다
    fake_gateway.attach_fail = True
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", **request))
    await until(lambda: fake_gateway.calls_of("prompt.submit"))
    s = await restart(s, turn)
    fake_gateway.attach_fail = False
    sent, = fake_gateway.calls_of("prompt.submit")
    fake_gateway.script("mira", Delta("답"), Complete("답"))
    async with asyncio.timeout(10):
        with pytest.raises(NotSubmitted):
            await collect(s.runner, s.ref, "dlv_1", resumed=True)
        if change == "context":
            request["context_block"] = "그새 늘어난 맥락"
        elif change == "file":
            fake_gateway.upload_results["file.attach"] = {"attached": True, "ref_text": "@file:/fake/a_2.txt"}
        if late == "before":
            await asyncio.to_thread(fake_gateway.submit_late, s.session.id, sent)
        events = await collect(s.runner, s.ref, "dlv_1", **request)
        if late == "after":
            try:
                assert (await asyncio.to_thread(fake_gateway.submit_late, s.session.id, sent))["status"] == "terminal" and change is None
            except Refusal as refusal:
                assert refusal.reason == "admission_conflict" and change is not None
        await s.idle()
    assert ends(events) == [("complete", "답", None)] and runs(s.session) == 1


@pytest.mark.parametrize("changed", [False, True])
@async_test
async def test_number_cancelled_before_it_started_is_closed_once(fake_gateway, gateway_pool, restart, changed):
    """시작 전에 취소된 번호는 기록에 없어 받은 적이 없는 것처럼 보인다. 다시 보내면 끝난 번호라고 하므로 실패로 닫고 되풀이하지 않는다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate))
    await s.running()
    fake_gateway.script("mira", Complete("실행되면 안 된다"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.session.queue)
    s = await restart(s, turn)
    await asyncio.to_thread(fake_gateway.cancel_queued, s.session.id, s.session.queue[0][0])
    async with asyncio.timeout(10):
        events = await deliver(s, context_block="그새 늘어난 맥락" if changed else None)
        gate.set()
        assert (await collect(s.runner, s.ref, "dlv_2"))[-1]["status"] == "complete"
    assert ends(events) == [("error", "", "다시 붙은 뒤 턴의 끝을 찾지 못했습니다.")]
    assert (runs(s.session), runs(s.session, "dlv_2")) == (0, 1)
    assert [c["submission_id"] for c in fake_gateway.calls_of("prompt.submit")] == ["dlv_1", "dlv_1", "dlv_2"]


@pytest.mark.parametrize("restarted", [False, True])
@pytest.mark.parametrize("gone,error", [
    ("worker", "직원이 Hermes에서 지워져 답을 받을 수 없습니다."), ("session", "이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요."),
])
@async_test
async def test_question_is_closed_when_its_worker_or_session_was_deleted(fake_gateway, gateway_pool, restart, restarted, gone, error):
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, seen = s.gate(), asyncio.Event()
    fake_gateway.script("mira", Delta("쓰다 만"), Hold(gate))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await seen.wait()
        if restarted:
            s = await restart(s, turn)
        if gone == "worker":
            del fake_gateway.profiles["mira"]
            fake_gateway.attach_fail = {"mira"}
        else:
            del fake_gateway.sessions[s.session.id]
        if restarted:
            turn = asyncio.create_task(deliver(s))
        else:
            await asyncio.to_thread(fake_gateway.drop_all)
        assert ends(await turn) == [("error", "", error)]
        with pytest.raises((HermesUnavailable, HermesError)):  # 다음 글도 기다리지 않는다
            await collect(s.runner, s.ref, "dlv_2")
    gate.set()


# -- 접수됐는지 모를 때 --------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("ended", [False, True])
@pytest.mark.parametrize("lost", [False, True])
@async_test
async def test_question_whose_receipt_was_lost_is_found_and_not_sent_again(fake_gateway, gateway_pool, tmp_path, lost, ended):
    (tmp_path / "a.txt").write_text("내용")
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, attach = s.gate(), s.shut()
    fake_gateway.script("mira", Delta("앞"), Hold(gate), Complete("답"))
    fake_gateway.trouble("prompt.submit", after=True)
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", attachments=(
        RunnerAttachment("file", "a.txt", "text/plain", str(tmp_path / "a.txt")),)))
    async with asyncio.timeout(10):
        await until(lambda: runs(s.session) and "_disconnected" in s.kinds)
        if ended:
            gate.set()
            await s.idle()
        if lost:
            s.session.epoch, s.session.ring = "restarted", []
        attach.set()
        await until(lambda: turn.done() or s.admission())
        gate.set()
        events = await turn
    assert ends(events) == [("complete", "답", None)] and runs(s.session) == 1
    assert len(fake_gateway.calls_of("prompt.submit")) == len(fake_gateway.calls_of("file.attach")) == 1


@pytest.mark.parametrize("after", [False, True])
@pytest.mark.parametrize("refusal", [
    None, Refusal(4001, "storage_unavailable"), Refusal(5001, "storage_unavailable"), Refusal(-32603, "internal error"),
    Refusal(4001, "runtime_draining"), Refusal(4001, "runtime_retired"), Refusal(4001, "permission_denied", {"field": "subscription"}),
], ids=lambda refusal: refusal and f"{refusal.code}-{refusal.reason}")
@async_test
async def test_submission_in_doubt_ends_with_one_run_of_the_same_content(fake_gateway, gateway_pool, tmp_path, refusal, after):
    (tmp_path / "a.txt").write_text("내용")
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Delta("답"), Complete("답"))
    fake_gateway.troubles["prompt.submit"] = [(refusal, after)] * 3
    async with asyncio.timeout(10):
        events = await collect(s.runner, s.ref, "dlv_1", attachments=(RunnerAttachment("file", "a.txt", "text/plain", str(tmp_path / "a.txt")),))
        await s.idle()
    sent = fake_gateway.calls_of("prompt.submit")
    assert ends(events) == [("complete", "답", None)] and runs(s.session) == 1
    assert sent == [sent[0]] * (1 if after else 4) and len(fake_gateway.calls_of("file.attach")) == 1


@pytest.mark.parametrize("again", [False, True])
@pytest.mark.parametrize("reason", ["queue_full", "invalid_params", "permission_denied"])
@async_test
async def test_refused_submission_fails_at_once(fake_gateway, gateway_pool, reason, again):
    s = await Scene.open(fake_gateway, gateway_pool)
    if again:
        fake_gateway.trouble("prompt.submit")  # 처음 것은 닿지 않았고 다시 접수한 것이 거절된다
    fake_gateway.trouble("prompt.submit", reason)
    async with asyncio.timeout(10):
        with pytest.raises(RpcError, match=reason):
            await collect(s.runner, s.ref, "dlv_1")
    assert len(fake_gateway.calls_of("prompt.submit")) == 1 + again and runs(s.session) == 0


@pytest.mark.parametrize("stopped", [False, True])
@pytest.mark.parametrize("trouble", ["cut", "lost", "busy"])
@async_test
async def test_question_without_a_receipt_behind_an_auto_turn_keeps_its_own_end(fake_gateway, gateway_pool, trouble, stopped):
    """앞에서 도는 자동 차례의 완료를 내 답으로 받지 않고, 중단하면 Hermes에 줄 선 접수도 취소한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, attach = s.gate(), s.shut()
    await s.auto(Delta("알림"), Hold(gate), Complete("알림 답"))
    await until(lambda: s.listener.events)
    fake_gateway.script("mira", Complete("내 답"))
    fake_gateway.trouble("prompt.submit", "storage_unavailable" if trouble == "busy" else None, after=True)
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        await until(lambda: s.session.queue)
        if trouble == "lost":
            await until(lambda: "_disconnected" in s.kinds)
            s.session.epoch, s.session.ring = "restarted", []
        attach.set()
        await until(s.admission)
        if stopped:
            await asyncio.to_thread(s.runner.interrupt, s.ref)
        else:
            gate.set()
        events = await turn
        await s.idle()
    assert "알림" not in str(events) and len(fake_gateway.calls_of("prompt.submit")) == 1
    assert ends(events) == [("interrupted", "", None) if stopped else ("complete", "내 답", None)]
    assert (runs(s.session), len(fake_gateway.calls_of("prompt.cancel"))) == ((0, 1) if stopped else (1, 0))


@async_test
async def test_events_that_came_before_the_number_was_known_are_judged_after_it(fake_gateway, gateway_pool, monkeypatch):
    """연결은 살아 있고 영수증만 잃었다. 번호를 찾기 전에 온 앞 차례의 완료와 내 이벤트가 한꺼번에 쌓여 있어도 섞이지 않는다."""
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.3,))
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Delta("알림"), Hold(gate), Complete("알림 답", total=30))
    await until(lambda: s.listener.events)
    fake_gateway.script("mira", Delta("내 "), Complete("내 답", total=100))
    fake_gateway.trouble("prompt.submit", "storage_unavailable", after=True)
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        await until(lambda: s.session.queue)
        gate.set()
        await s.idle()
        assert not turn.done()
        events = await turn
    assert [e["type"] for e in events] == ["started", "delta", "usage", "completed"]
    assert (ends(events), events[-1]["tokens"]) == ([("complete", "내 답", None)], 70)


@async_test
async def test_ten_disconnects_run_the_question_once(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    gates, attached = [s.gate() for _ in range(10)], fake_gateway.attach_count
    fake_gateway.script("mira", *[step for n, gate in enumerate(gates) for step in (Delta(str(n)), Hold(gate))], Complete("끝"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(20):
        for n, gate in enumerate(gates):
            await until(lambda: s.kinds.count("message.delta") > n)
            await s.gap(lost=n % 2 == 1)
            gate.set()
        events = await turn
    assert "".join(e["text"] for e in events if e["type"] == "delta") == "0123456789"
    assert ends(events) == [("complete", "끝", None)] and fake_gateway.attach_count == attached + 10
    assert runs(s.session) == len(fake_gateway.calls_of("prompt.submit")) == 1


@pytest.mark.parametrize("sent", [True, False])
@async_test
async def test_memory_work_of_the_head_ends_at_once_when_the_connection_drops(fake_gateway, gateway_pool, monkeypatch, sent):
    """정리의 차례는 중단 단추가 없다. 기다리지 않고 끝내야 부른 쪽이 나중에 다시 한다."""
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (600.0,))
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, seen = s.gate(), asyncio.Event()
    fake_gateway.script("mira", Delta("쓰다 만"), Hold(gate))
    if not sent:
        fake_gateway.trouble("prompt.submit", after=True)
    turn = asyncio.create_task(collect(s.runner, s.ref, "head-maint-1", seen))
    async with asyncio.timeout(2):
        if sent:
            await seen.wait()
            await asyncio.to_thread(fake_gateway.drop_all)
        with pytest.raises(HermesUnavailable):
            await turn
    gate.set()
    assert len(fake_gateway.calls_of("prompt.submit")) == 1


# -- 결과 모름 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("restarted", [False, True])
@async_test
async def test_question_lost_in_a_crash_is_closed_and_the_next_one_runs(fake_gateway, gateway_pool, restart, restarted):
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Delta("쓰다 만"), Hold(s.gate()))
    turn, seen = None, asyncio.Event()
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await seen.wait()
        if restarted:
            s = await restart(s, turn)
        await asyncio.to_thread(fake_gateway.crash)
        if restarted:
            turn = asyncio.create_task(deliver(s))
        events = await turn
        fake_gateway.script("mira", Complete("다음 답"))
        assert (await collect(s.runner, s.ref, "dlv_2"))[-1]["text"] == "다음 답"
    assert ends(events) == [("error", "", CRASHED)]
    assert (runs(s.session), runs(s.session, "dlv_2")) == (1, 1)
    solved, = fake_gateway.calls_of("prompt.resolve_unknown")
    assert solved["execution_generation"] == 1 and fake_gateway.violations == []


@async_test
async def test_lost_question_nobody_hears_does_not_block_the_next_one(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Hold(s.gate()))
    fake_gateway.script("mira", Complete("다음 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: runs(s.session))
    turn.cancel()
    await asyncio.gather(turn, return_exceptions=True)
    await asyncio.to_thread(fake_gateway.crash)
    async with asyncio.timeout(10):
        assert (await collect(s.runner, s.ref, "dlv_2"))[-1]["text"] == "다음 답"
    assert (runs(s.session), runs(s.session, "dlv_2")) == (1, 1)


@async_test
async def test_question_is_not_sent_behind_another_screens_lost_turn(fake_gateway, gateway_pool):
    s = await Scene.open(fake_gateway, gateway_pool)
    await s.typed(Hold(s.gate()))
    await s.running()
    await asyncio.to_thread(fake_gateway.crash)
    async with asyncio.timeout(10):
        with pytest.raises(HermesError, match="다른 화면의 멈춘 작업 때문에 보내지 못했습니다"):
            await collect(s.runner, s.ref, "dlv_1")
    assert fake_gateway.calls_of("prompt.submit") == fake_gateway.calls_of("prompt.resolve_unknown") == []  # 남의 것은 풀지 않는다


@pytest.mark.parametrize("connected", [False, True])
@pytest.mark.parametrize("refused", [False, True])
@async_test
async def test_question_blocked_by_another_screens_lost_turn_never_runs_after_it_is_closed(fake_gateway, gateway_pool, refused, connected):
    s = await Scene.open(fake_gateway, gateway_pool)
    other = await s.typed(Hold(s.gate()))
    await s.running()
    fake_gateway.script("mira", Complete("내 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.admission() and s.session.queue)
    if refused:
        fake_gateway.troubles["prompt.cancel"] = [(Refusal(4001, "storage_unavailable"), False)] * 1000
    async with asyncio.timeout(10):
        await asyncio.to_thread(fake_gateway.crash, connected=connected)
        if refused:  # 취소를 확인하지 못했으면 닫지 않는다. 줄이 풀리면 그 답을 받는다
            await until(lambda: len(fake_gateway.calls_of("prompt.cancel")) > 3)
            assert not turn.done()
            await s.settled(other)
            assert ends(await turn) == [("complete", "내 답", None)]
        else:
            assert ends(await turn) == [("error", "", BLOCKED)]
            await s.settled(other)
            await s.idle()
    assert runs(s.session) == refused and fake_gateway.calls_of("prompt.resolve_unknown") == []


@pytest.mark.parametrize("connected", [False, True])
@async_test
async def test_question_waits_behind_an_auto_turn_lost_in_a_crash(fake_gateway, gateway_pool, connected):
    """자동 차례의 결과 모름은 Hermes가 스스로 정리한다. 내 질문은 줄에 그대로 두고 기다린다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    auto = await s.auto(Hold(s.gate()))
    await s.running()
    fake_gateway.script("mira", Complete("내 답"))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    await until(lambda: s.admission() and s.session.queue)
    async with asyncio.timeout(10):
        await asyncio.to_thread(fake_gateway.crash, connected=connected)
        await until(lambda: s.kinds[-1:] == ["session.info"] if connected else "_recovered" in s.kinds)
        await s.settled(auto)
        assert ends(await turn) == [("complete", "내 답", None)]
    assert fake_gateway.calls_of("prompt.cancel") == fake_gateway.calls_of("prompt.resolve_unknown") == []


@pytest.mark.parametrize("answered", [False, True])
@async_test
async def test_question_whose_end_hermes_lost_while_connected(fake_gateway, gateway_pool, monkeypatch, answered):
    """연결은 살아 있는데 Hermes가 끝을 적지 못했다. 완료 이벤트가 오지 않으므로 풀고 기록을 다시 본다. 풀 때 답이 적히기도 한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    original, seen = fake_gateway._call, asyncio.Event()  # noqa: SLF001
    fake_gateway.script("mira", Delta("앞"), Hold(s.gate()))

    async def call(ws, profile, method, params):
        result = await original(ws, profile, method, params)
        if method == "prompt.resolve_unknown" and answered:
            fake_gateway._record(s.session, "assistant", content="남아 있던 답", finish_reason="stop")  # noqa: SLF001
        return result

    monkeypatch.setattr(fake_gateway, "_call", call)
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await seen.wait()
        await asyncio.to_thread(fake_gateway.crash, connected=True)
        events = await turn
    assert ends(events) == [("complete", "남아 있던 답", None) if answered else ("error", "", CRASHED)]
    assert runs(s.session) == len(fake_gateway.calls_of("prompt.resolve_unknown")) == 1


# -- 중단 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("where", ["attach", "resume", "refused", "restarted"])
@async_test
async def test_interrupt_while_rejoining_does_not_wait_for_hermes(fake_gateway, gateway_pool, restart, monkeypatch, where):
    """붙기 응답이 늦거나, 붙은 뒤 `session.resume`의 응답이 오지 않거나, 붙지 못하는 동안에도 중단은 바로 돌아온다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate, seen = s.gate(), asyncio.Event()
    fake_gateway.script("mira", Delta("쓰다 만"), Hold(gate))
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await seen.wait()
        if where == "restarted":
            s = await restart(s, turn)
        attach, resumes = s.shut() if where in ("attach", "restarted") else s.gate(), len(fake_gateway.calls_of("session.resume"))
        if where == "resume":
            stale_resume(monkeypatch, fake_gateway, lambda: until(attach.is_set))
        fake_gateway.attach_fail = where == "refused"
        if where == "restarted":
            turn = asyncio.create_task(deliver(s))
        else:
            await asyncio.to_thread(fake_gateway.drop_all)
        if where == "resume":
            await until(lambda: len(fake_gateway.calls_of("session.resume")) > resumes)
        elif where == "refused":
            await until(lambda: fake_gateway.attach_count > 5)
        else:
            await until(lambda: "mira" in s.pool._locks and s.pool._locks["mira"].locked())  # noqa: SLF001
        started = time.monotonic()
        with pytest.raises(HermesUnavailable):
            await asyncio.to_thread(s.runner.interrupt, s.ref)
        turn.cancel()  # 엔진은 전달을 닫고 듣기를 그만둔다. 그래야 다음 글이 풀린다
        await asyncio.gather(turn, return_exceptions=True)
        assert time.monotonic() - started < 1
    assert fake_gateway.calls_of("session.interrupt") == fake_gateway.calls_of("prompt.cancel") == []
    attach.set()
    gate.set()


@pytest.mark.parametrize("mine", [False, True])
@async_test
async def test_interrupt_does_not_wait_for_events_missed_on_a_live_connection(fake_gateway, gateway_pool, monkeypatch, mine):
    """연결은 살아 있고 놓친 이벤트를 잇는 응답만 늦다. 내 질문이 돌든 자동 차례가 돌든 중단은 바로 돌아온다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    release, original = asyncio.Event(), fake_gateway._call  # noqa: SLF001

    async def call(ws, profile, method, params):
        if method == "session.events.since":
            await until(release.is_set)
        return await original(ws, profile, method, params)

    if mine:
        fake_gateway.trouble("prompt.submit", "storage_unavailable")
        fake_gateway.script("mira", Complete("답"))
        monkeypatch.setattr(fake_gateway, "_call", call)
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    else:
        await s.auto(Delta("알림"), Hold(s.gate()))
        await until(lambda: s.listener.events and s.listener.events[0])
        monkeypatch.setattr(fake_gateway, "_call", call)
        turn = None
        await asyncio.to_thread(fake_gateway.drop_all)
    async with asyncio.timeout(10):
        await until(lambda: s.pool._states[("mira", s.session.id)].gate.locked())  # noqa: SLF001
        started = time.monotonic()
        with pytest.raises(HermesUnavailable):
            await asyncio.to_thread(s.runner.interrupt, s.ref)
        assert time.monotonic() - started < 1
        release.set()
        if mine:
            assert ends(await turn) == [("complete", "답", None)]


@async_test
async def test_interrupted_question_that_never_arrived_is_not_sent_again(fake_gateway, gateway_pool):
    """접수가 계속 거절되는 동안 중단했다. 다시 보내지 않고 끝나 다음 글이 풀린다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.troubles["prompt.submit"] = [(Refusal(4001, "storage_unavailable"), False)] * 1000
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        await until(lambda: len(fake_gateway.calls_of("prompt.submit")) > 1)
        while True:  # 놓친 이벤트를 잇는 순간이면 닿지 않는 것으로 답한다
            try:
                await asyncio.to_thread(s.runner.interrupt, s.ref)
                break
            except HermesUnavailable:
                continue
        assert ends(await turn) == [("interrupted", "", None)]
        sent = len(fake_gateway.calls_of("prompt.submit"))
        fake_gateway.troubles.clear()
        fake_gateway.script("mira", Complete("다음 답"))
        assert ends(await collect(s.runner, s.ref, "dlv_2")) == [("complete", "다음 답", None)]
    assert len(fake_gateway.calls_of("prompt.submit")) == sent + 1 and runs(s.session) == 0


@pytest.mark.parametrize("sent", ["never", "queued", "lost"])
@async_test
async def test_interrupted_question_ends_even_if_its_record_cannot_be_read(fake_gateway, gateway_pool, sent):
    """접수됐는지 모르거나 끝을 모르는 글을 중단했는데 대화 기록이 계속 읽히지 않는다. 기다리지 않고 끝나고, 줄에 남은 것은 취소한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    unread = [(Refusal(4001, "storage_unavailable"), False)] * 1000
    if sent == "lost":
        fake_gateway.script("mira", Delta("앞"), Hold(s.gate()))
    else:
        if sent == "queued":
            await s.auto(Hold(s.gate()))
            await s.running()
        fake_gateway.trouble("prompt.submit", "storage_unavailable", after=sent == "queued")
    seen = asyncio.Event()
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await (seen.wait() if sent == "lost" else until(lambda: fake_gateway.calls_of("prompt.submit")))
        fake_gateway.troubles["session.resume"] = unread
        if sent == "lost":
            await asyncio.to_thread(fake_gateway.crash, connected=True)
        tries = len(fake_gateway.calls_of("session.resume"))
        await until(lambda: len(fake_gateway.calls_of("session.resume")) > tries + 2)
        assert not turn.done()
        while True:  # 놓친 이벤트를 잇는 순간이면 닿지 않는 것으로 답한다
            try:
                await asyncio.to_thread(s.runner.interrupt, s.ref)
                break
            except HermesUnavailable:
                continue
        assert ends(await turn) == [("interrupted", "", None)]
    assert runs(s.session) == (sent == "lost") and s.session.queue == []
    assert len(fake_gateway.calls_of("prompt.cancel")) == (sent == "queued")


@async_test
async def test_interrupt_fails_while_a_question_seen_in_the_queue_cannot_be_cancelled(fake_gateway, gateway_pool):
    """영수증을 잃은 글이 줄에 보이는데 취소가 거절된다. 중단했다고 하면 나중에 실행되므로 중단이 실패하고, 전달은 그 답을 받는다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    gate = s.gate()
    await s.auto(Hold(gate))
    await s.running()
    fake_gateway.script("mira", Complete("내 답"))
    fake_gateway.troubles["session.resume"] = [(Refusal(4001, "storage_unavailable"), False)] * 1000
    fake_gateway.trouble("prompt.submit", "storage_unavailable", after=True)
    fake_gateway.trouble("prompt.cancel", "storage_unavailable")
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        await until(lambda: s.session.queue and fake_gateway.calls_of("session.resume"))
        with pytest.raises(HermesError):
            await asyncio.to_thread(s.runner.interrupt, s.ref)
        assert not turn.done()
        fake_gateway.troubles.clear()
        gate.set()
        assert ends(await turn) == [("complete", "내 답", None)]


@pytest.mark.parametrize("trouble", ["unread", "read", "receipt"])
@async_test
async def test_question_stopped_before_its_receipt_ends_only_after_its_cancel_is_confirmed(fake_gateway, gateway_pool, monkeypatch, trouble):
    """영수증을 기다리다 중단에 성공했는데 뒤늦게 줄에 선 그 글의 취소가 거절된다. 영수증을 잃었든 받았든, 기록이 읽히든 아니든 취소를
    확인한 뒤에 끝난다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    release, original = asyncio.Event(), fake_gateway._call  # noqa: SLF001
    await s.auto(Hold(s.gate()))
    await s.running()

    async def call(ws, profile, method, params):
        if method == "session.interrupt":  # 도는 차례가 남아 줄이 그대로인 때를 본다
            return {"status": "interrupted"}
        if method == "prompt.submit":
            await until(release.is_set)
            receipt = await original(ws, profile, method, params)
            if trouble != "receipt":
                raise Refusal(4001, "storage_unavailable")
            return receipt
        return await original(ws, profile, method, params)

    monkeypatch.setattr(fake_gateway, "_call", call)
    fake_gateway.troubles["session.resume"] = [(Refusal(4001, "storage_unavailable"), False)] * {"unread": 1000, "read": 1, "receipt": 0}[trouble]
    fake_gateway.troubles["prompt.cancel"] = [(Refusal(4001, "storage_unavailable"), False)] * 6
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        await until(lambda: fake_gateway.calls_of("prompt.submit"))
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        release.set()
        assert ends(await turn) == [("interrupted", "", None)]
    assert len(fake_gateway.calls_of("prompt.cancel")) == 7 and s.session.queue == [] and runs(s.session) == 0


@pytest.mark.parametrize("read", [False, True])
@async_test
async def test_question_goes_on_when_its_interrupt_is_refused(fake_gateway, gateway_pool, monkeypatch, read):
    """접수됐는지 확인하는 동안 중단을 눌렀고 그 응답이 늦다가 거절됐다. 응답을 기다리는 사이 중단된 것으로 닫지도, 다시 접수하지도 않는다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    release, original = asyncio.Event(), fake_gateway._call  # noqa: SLF001

    async def call(ws, profile, method, params):
        if method == "session.interrupt":
            await until(release.is_set)
            raise Refusal(4001, "storage_unavailable")
        return await original(ws, profile, method, params)

    monkeypatch.setattr(fake_gateway, "_call", call)
    fake_gateway.script("mira", Complete("내 답"))
    fake_gateway.trouble("prompt.submit", "storage_unavailable")
    fake_gateway.troubles["session.resume"] = [(Refusal(4001, "storage_unavailable"), False)] * 1000
    turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
    async with asyncio.timeout(10):
        # 첫 제출이 거절되기 전에 troubles를 비우면 실제로 접수된 글을 취소하게 된다.
        await until(lambda: fake_gateway.calls_of("prompt.submit"))
        while not fake_gateway.calls_of("session.interrupt"):  # 놓친 이벤트를 잇는 순간이면 닿지 않는 것으로 답한다
            stopping = asyncio.create_task(asyncio.to_thread(s.runner.interrupt, s.ref))
            await until(lambda: stopping.done() or fake_gateway.calls_of("session.interrupt"))
        if read:
            fake_gateway.troubles.clear()
        tries = len(fake_gateway.calls_of("session.resume"))
        await until(lambda: turn.done() or len(fake_gateway.calls_of("session.resume")) > tries + 2)
        assert not turn.done() and len(fake_gateway.calls_of("prompt.submit")) == 1
        release.set()
        with pytest.raises(HermesError):
            await stopping
        fake_gateway.troubles.clear()
        assert ends(await turn) == [("complete", "내 답", None)]


@async_test
async def test_interrupt_before_a_receipt_that_is_then_lost_still_cancels(fake_gateway, gateway_pool, monkeypatch):
    """영수증을 기다리다 중단했는데 그 영수증을 잃었다. 다시 붙어 번호를 찾자마자 취소한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    release, original = asyncio.Event(), fake_gateway._call  # noqa: SLF001
    await s.auto(Delta("앞 차례"), Hold(s.gate()))
    await until(lambda: s.listener.events)
    fake_gateway.script("mira", Delta("시작"), Hold(s.gate()), Complete("끝까지 감"))

    async def call(ws, profile, method, params):
        result = await original(ws, profile, method, params)
        if method == "prompt.submit":
            await until(release.is_set)
            await ws.close()
        return result

    monkeypatch.setattr(fake_gateway, "_call", call)
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await until(lambda: s.session.queue)
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        release.set()
        events = await turn
    assert events[-1]["status"] == "interrupted" and len(fake_gateway.calls_of("prompt.cancel")) == 1


def delay_receipt(gateway, monkeypatch, *, delay_submit=False):
    """제출 처리와 접수 응답을 따로 풀어 실행과 중단의 순서를 정한다."""
    submit, receipt = threading.Event(), threading.Event()
    original = gateway._call  # noqa: SLF001

    async def call(ws, profile, method, params):
        if method == "prompt.submit" and delay_submit:
            await until(submit.is_set)
        result = await original(ws, profile, method, params)
        if method == "prompt.submit":
            await until(receipt.is_set)
        return result

    monkeypatch.setattr(gateway, "_call", call)
    return submit, receipt


@pytest.mark.parametrize("stop_first", [False, True], ids=["started-first", "stopped-first"])
@async_test
async def test_question_starts_before_receipt(fake_gateway, gateway_pool, monkeypatch, stop_first):
    """이미 실행을 봤으면 실행 세대로 멈추고, 중단 뒤 실행됐으면 접수번호를 받자마자 취소한다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    fake_gateway.script("mira", Delta("시작"), Hold(s.gate()), Complete("끝까지 감"))
    submit, receipt = delay_receipt(fake_gateway, monkeypatch, delay_submit=stop_first)
    state = s.runner._turns.session("mira", s.session.id)  # noqa: SLF001
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        if stop_first:
            await until(lambda: fake_gateway.calls_of("prompt.submit"))
            await asyncio.to_thread(s.runner.interrupt, s.ref)
            submit.set()
        await until(lambda: s.admission() in state.past)
        if not stop_first:
            await asyncio.to_thread(s.runner.interrupt, s.ref)
        assert len(fake_gateway.calls_of("session.interrupt")) == 1
        assert not fake_gateway.calls_of("prompt.cancel")
        receipt.set()
        events = await turn
    assert len(fake_gateway.calls_of("prompt.cancel")) == (1 if stop_first else 0)
    assert events[-1]["status"] == "interrupted" and runs(s.session) == 1 and not s.session.running
    assert s.handed == []


@pytest.mark.parametrize("late_finish", [False, True], ids=["True", "late-finish"])
@async_test
async def test_interrupt_before_the_receipt_cancels_the_question(fake_gateway, gateway_pool, monkeypatch, late_finish):
    """접수 응답 전에 줄에 보이는 글을 바로 취소하고 앞에서 도는 차례도 멈춘다."""
    s = await Scene.open(fake_gateway, gateway_pool)
    _, receipt = delay_receipt(fake_gateway, monkeypatch)
    cancelled = threading.Event()
    if late_finish:
        finish = fake_gateway._finish  # noqa: SLF001

        async def delayed_finish(*args, **kwargs):
            # 중단 응답은 먼저 오고 앞 차례의 완료는 내 글의 취소가 끝난 뒤에 온다.
            await until(cancelled.is_set)
            await finish(*args, **kwargs)

        monkeypatch.setattr(fake_gateway, "_finish", delayed_finish)
    await s.auto(Delta("앞 차례"), Hold(s.gate()))
    await until(lambda: s.listener.events)
    fake_gateway.script("mira", Delta("시작"), Hold(s.gate()), Complete("끝까지 감"))
    state = s.runner._turns.session("mira", s.session.id)  # noqa: SLF001
    async with asyncio.timeout(10):
        turn = asyncio.create_task(collect(s.runner, s.ref, "dlv_1"))
        await until(lambda: state.queued("dlv_1"))
        await asyncio.to_thread(s.runner.interrupt, s.ref)
        assert len(fake_gateway.calls_of("prompt.cancel")) == 1
        receipt.set()
        events = await turn
        cancelled.set()
        await s.listener.finished(1)
    assert events[-1]["status"] == "interrupted" and len(fake_gateway.calls_of("prompt.cancel")) == 1
    assert [status for _, status, _ in s.handed] == ["interrupted"]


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
        await until(lambda: len(fake_gateway.calls_of("session.resume")) == 2)  # 턴도 다시 이은 뒤에 끝낸다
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
