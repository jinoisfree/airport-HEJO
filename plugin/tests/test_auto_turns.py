"""Hermes가 스스로 시작한 차례를 듣고 넘긴다(계약 2절 **자동 차례**, 수락 기준 AC2·AC3·AC5의 어댑터 쪽)."""

from __future__ import annotations

import asyncio
import threading
from types import SimpleNamespace

import pytest

from fake_gateway import Approve, Clarify, Complete, Delta, Drop, Hold, Tool
from harness import async_test, wait_for as until
from hejo_app import auto_turns
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import RpcError, SessionState
from hejo_app.runner import HermesError, HermesUnavailable, SessionRef
from test_turn_admission import collect, open_ref


class Listener:
    """연결 스레드에서 받은 자동 차례를 시험 루프에서 읽는다."""

    def __init__(self, runner, on_event=None):
        self.turns, self.events, self.threads, self.tasks = [], [], [], []
        self._loop, self._on_event = asyncio.get_running_loop(), on_event
        runner.auto_turn_listener = self

    def __call__(self, turn):
        self.threads.append(threading.current_thread())
        self._loop.call_soon_threadsafe(self._start, turn)

    def _start(self, turn):
        self.turns.append(turn)
        events = []
        self.events.append(events)
        self.tasks.append(asyncio.create_task(self._read(turn, events)))

    async def _read(self, turn, events):
        async for event in turn.events:
            events.append(event)
            if self._on_event is not None:
                await self._on_event(turn, event)

    async def finished(self, count):
        await until(lambda: len(self.tasks) >= count)
        await asyncio.gather(*self.tasks)


# -- 끝까지(가짜 게이트웨이) ------------------------------------------------------------------------------------------
@pytest.mark.parametrize("kind", ["process_complete", "async_delegation_complete"])
@async_test
async def test_turn_started_after_mine_ended_is_delivered_once(fake_gateway, gateway_pool, kind):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    listener = Listener(runner)
    fake_gateway.script("mira", Complete("답 1", total=100))
    await collect(runner, ref, "dlv_1")
    await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Delta("결"), Tool("terminal", "ls"), Delta("과"),
                            Complete("결과", total=150), kind=kind)
    await listener.finished(1)
    (turn,), (events,) = listener.turns, listener.events
    assert (turn.session, turn.kind, turn.after) == (ref, kind, "dlv_1")
    assert [e["type"] for e in events] == ["started", "delta", "activity", "activity", "delta", "usage", "completed"]
    assert events[-1] == {"type": "completed", "status": "complete", "text": "결과", "error": None,
                          "usage": {"used": 1000, "limit": 128000}, "tokens": 50}
    assert listener.threads[0] is not threading.current_thread()
    fake_gateway.script("mira", Complete(total=170))
    assert (await collect(runner, ref, "dlv_2"))[-1]["tokens"] == 20  # 자동 차례의 끝값이 다음 턴의 시작값이다
    assert len(listener.turns) == 1


@async_test
async def test_questions_waiting_behind_an_auto_turn(fake_gateway, gateway_pool):
    """겹침: 자동 차례의 허락·질문에 답할 수 있고, 기다리는 질문은 `after`가 아니며 각자 자기 답을 받는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)

    async def answer(turn, event):
        if event["type"] == "approval":
            await until(lambda: len(fake_gateway.calls_of("prompt.submit")) == 2)
            await asyncio.to_thread(runner.respond_approval, turn.session, event["request_id"], "once")
        elif event["type"] == "question":
            await asyncio.to_thread(runner.answer_question, turn.session, event["request_id"], {"q1": "파랑"})

    listener = Listener(runner, answer)
    for text, total in (("답 1", 100), ("답 2", 180), ("답 3", 200)):
        fake_gateway.script("mira", Complete(text, total=total))
    await collect(runner, ref, "dlv_1")
    await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Approve("rm -rf ./x"), Clarify("색은?", ("파랑",)),
                            Complete("자동 답", total=150))
    async with asyncio.timeout(5):
        second = await collect(runner, ref, "dlv_2")
        third = await collect(runner, ref, "dlv_3")
    await listener.finished(1)
    (turn,), (auto,) = listener.turns, listener.events
    assert turn.after == "dlv_1"
    assert [e["type"] for e in auto] == ["started", "approval", "question", "usage", "completed"]
    assert [(e[-1]["text"], e[-1]["status"], e[-1]["tokens"]) for e in (auto, second, third)] == [
        ("자동 답", "complete", 50), ("답 2", "complete", 30), ("답 3", "complete", 20)]
    assert not any(e["type"] in ("approval", "question", "request_cancelled") for e in second)
    assert fake_gateway.calls_of("approval.respond")[0]["choice"] == "once"
    assert fake_gateway.calls_of("clarify.respond")[0]["answer"] == "파랑"


@async_test
async def test_unshown_kinds_are_not_delivered_but_count_for_tokens(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    listener = Listener(runner)
    fake_gateway.script("mira", Complete(total=100))
    await collect(runner, ref, "dlv_1")
    session = fake_gateway.sessions[ref.hermes_session_id]
    await asyncio.to_thread(fake_gateway.auto_turn, session.id, Complete("상태", total=300), kind="internal_notification")
    await asyncio.to_thread(fake_gateway.auto_turn, session.id, Complete("watch", total=400), kind=None)
    fake_gateway.script("mira", Complete(total=410))
    async with asyncio.timeout(5):
        assert (await collect(runner, ref, "dlv_2"))[-1]["tokens"] == 10
    assert listener.turns == []


@async_test
async def test_auto_turn_survives_a_disconnect_without_loss_or_duplicates(fake_gateway, gateway_pool):
    gateway_pool.watch_backoff = (0.01,)
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    listener = Listener(runner)
    await collect(runner, ref, "dlv_1")
    await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Delta("하나 "), Drop(), Delta("둘 "), Delta("셋"),
                            Complete("하나 둘 셋"))
    await listener.finished(1)
    assert "".join(e["text"] for e in listener.events[0] if e["type"] == "delta") == "하나 둘 셋"
    assert [e["status"] for e in listener.events[0] if e["type"] == "completed"] == ["complete"]
    assert len(listener.turns) == 1


@async_test
async def test_watch_sessions_hears_an_auto_turn_without_a_first_question(fake_gateway, gateway_pool):
    gateway_pool.watch_backoff = (0.01,)
    fake_gateway.add_session("mira", "local-old")
    runner = GatewayRunner(gateway_pool)
    listener = Listener(runner)
    runner.watch_sessions([SessionRef("mira", "local-old")])
    await until(lambda: fake_gateway.sessions["local-old"].subscribers)
    await asyncio.to_thread(fake_gateway.auto_turn, "local-old", Complete("결과"))
    await listener.finished(1)
    assert listener.turns[0].after is None and listener.events[0][-1]["text"] == "결과"


def test_watch_sessions_never_raises():
    GatewayRunner(SimpleNamespace()).watch_sessions([SessionRef("mira", "s")])  # 감시가 없는 연결 계층
    seen = []

    def watch(profile, stored):
        seen.append(stored)
        raise RuntimeError("닫힘")

    GatewayRunner(SimpleNamespace(watch=watch)).watch_sessions([SessionRef("mira", "a"), SessionRef("mira", "b")])
    assert seen == ["a", "b"]


@async_test
async def test_interrupt_stops_the_auto_turn_once_and_the_waiting_question_when_it_starts(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    listener = Listener(runner)
    never = threading.Event()
    await collect(runner, ref, "dlv_1")
    fake_gateway.script("mira", Delta("시작"), Hold(never), Complete("끝까지 감"))
    session = fake_gateway.sessions[ref.hermes_session_id]
    await asyncio.to_thread(fake_gateway.auto_turn, session.id, Delta("자동"), Hold(never), Complete("끝까지 감"))
    await until(lambda: listener.events and listener.events[0])
    turn = asyncio.create_task(collect(runner, ref, "dlv_2"))
    await until(lambda: session.queue)
    async with asyncio.timeout(5):
        for _ in range(2):  # 엔진은 겹침 때 전달마다 같은 세션으로 부른다
            await asyncio.to_thread(runner.interrupt, ref)
        events = await turn
    await listener.finished(1)
    assert events[-1]["status"] == listener.events[0][-1]["status"] == "interrupted"
    generations = [call["execution_generation"] for call in fake_gateway.calls_of("session.interrupt")]
    assert generations == [2, 3]
    never.set()
    assert (await collect(runner, ref, "dlv_3"))[-1]["status"] == "complete"  # 다음 질문까지 멈추지 않는다


# -- 콜백을 직접 불러 보는 규칙 ----------------------------------------------------------------------------------------
class Direct:
    """연결 스레드 자리에서 `on_event`를 직접 부른다."""

    def __init__(self, rpc=None):
        self.sent = []

        async def record(profile, method, params):
            self.sent.append(params["execution_generation"])
            if rpc is not None:
                await rpc()

        self.pool = SimpleNamespace(on_event=None, rpc=record)
        self.runner = GatewayRunner(self.pool)
        self.turns = []
        self.runner.auto_turn_listener = self.turns.append
        self.seq = 0

    def emit(self, kind, admission=None, generation=1, **payload):
        self.seq += 1
        params = dict(type=kind, payload=payload, session_id="s", replay_epoch="e", seq=self.seq, execution_generation=generation)
        self.pool.on_event("mira", "s", {**params, "admission_id": admission} if admission else params)

    def start(self, admission, kind="process_complete", generation=1):
        self.emit("message.start", admission, generation, **({"display_kind": kind} if kind else {}))

    def signal(self, kind, **payload):
        self.pool.on_event("mira", "s", {"type": kind, "payload": payload})

    def submit(self, delivery, admission=None):
        own = self.runner._turns.submitting("mira", "s", delivery)  # noqa: SLF001
        if admission:
            self.receive(own, admission)
        return own

    def receive(self, own, admission):
        self.runner._turns.accepted("mira", "s", "s", own, {"admission_id": admission})  # noqa: SLF001

    async def interrupt(self, generation):
        await self.runner._turns.interrupt("mira", "s", SessionState("s", generation=generation))  # noqa: SLF001


async def read(turn):
    async with asyncio.timeout(2):
        return [event async for event in turn.events]


def test_after_is_the_last_started_delivery_not_a_submitted_one():
    d = Direct()
    d.start("a0")
    d.submit("dlv_1", "m1")
    d.submit("dlv_2", "m2")
    d.start("a1")
    d.start("m1", None)
    d.start("a2")
    d.emit("message.complete", "m2", outcome="cancelled", text="")  # 시작하지 않고 취소된 접수
    d.start("a3")
    assert [t.after for t in d.turns] == [None, None, "dlv_1", "dlv_1"]


def test_after_when_the_start_arrives_before_the_receipt():
    d = Direct()
    d.submit("dlv_0", "m0")
    d.start("m0", None)
    own = d.submit("dlv_1")
    d.start("m1", None)
    d.start("a1")  # 바로 앞 차례가 내 것인지 아직 모른다
    d.receive(own, "m1")
    d.start("a2")
    assert [t.after for t in d.turns] == [None, "dlv_1"]


@async_test
async def test_events_are_kept_until_read_and_other_admissions_are_not_mixed_in():
    d = Direct()
    d.start("a1")
    d.emit("message.delta", "a1", text="하나")
    d.emit("message.complete", "other", text="", outcome="cancelled")
    d.emit("message.delta", "other", text="남의 글")
    d.emit("message.delta", "a1", text="둘")
    d.emit("message.complete", "a1", text="하나둘", status="complete", usage={"total": 10})
    d.emit("message.delta", "a1", text="끝난 뒤")
    events = await read(d.turns[0])
    assert [e.get("text") for e in events] == [None, "하나", "둘", "하나둘"]


@async_test
async def test_next_start_closes_a_turn_whose_completion_was_missed():
    d = Direct()
    d.runner._token_starts["s"] = 5  # noqa: SLF001
    d.start("a1")
    d.start("a1")  # 같은 차례의 시작을 다시 받음
    d.emit("message.delta", "a1", text="중간")
    d.start("m1", None, generation=2)
    d.emit("message.complete", "a1", text="늦은 완료", status="complete")
    events = await read(d.turns[0])
    assert [e["type"] for e in events] == ["started", "started", "delta", "completed"]
    assert events[-1]["status"] == "error" and events[-1]["tokens"] is None
    assert "s" not in d.runner._token_starts  # noqa: SLF001 - 놓친 차례가 쓴 양이 다음 턴에 붙지 않는다


@pytest.mark.parametrize("running,replayed,closed", [(True, True, False), (False, True, True), (True, False, True), (False, False, True)])
@async_test
async def test_recovery_closes_a_turn_that_cannot_continue(running, replayed, closed):
    d = Direct()
    d.start("a1")
    d.signal("_disconnected")
    d.signal("_recovered", running=running, replayed=replayed)
    d.emit("message.complete", "a1", text="답", status="complete")
    events = await read(d.turns[0])
    assert [e["type"] for e in events] == ["started", "completed"]
    assert events[-1]["status"] == ("error" if closed else "complete")


@pytest.mark.parametrize("generation,status", [(1, "complete"), (2, "error"), (None, "error")])
@async_test
async def test_turn_still_running_after_a_gap_keeps_its_full_answer(generation, status):
    """재생이 잘려도 같은 차례가 돌고 있으면 닫지 않는다. 곧 올 완료에 전체 답이 있다."""
    d = Direct()
    d.runner._token_starts["s"] = 5  # noqa: SLF001
    d.start("a1")
    d.signal("_disconnected")
    d.signal("_recovered", running=True, replayed=False, generation=generation)
    d.emit("message.complete", "a1", text="전체 답", status="complete", usage={"total": 40})
    done = (await read(d.turns[0]))[-1]
    assert (done["status"], done["text"], done["tokens"]) == (status, "전체 답" if status == "complete" else "", None)


@async_test
async def test_turn_does_not_stay_open_when_the_connection_never_returns(monkeypatch):
    monkeypatch.setattr(auto_turns, "RECOVERY_SECONDS", 0)
    d = Direct()
    d.start("a1")
    d.signal("_disconnected")
    assert (await read(d.turns[0]))[-1]["status"] == "error"


def test_missing_or_failing_listener_does_not_break_the_connection(caplog):
    d = Direct()
    d.runner.auto_turn_listener = None
    d.start("a1")
    d.emit("message.complete", "a1", text="답", status="complete", usage={"total": 40})

    def broken(turn):
        raise RuntimeError("값은 기록하지 않는다")

    d.runner.auto_turn_listener = broken
    d.start("a2")
    d.emit("message.complete", "a2", text="답", status="complete", usage={"total": 70})
    assert d.runner._token_starts["s"] == 70  # noqa: SLF001
    assert "RuntimeError" in caplog.text and "값은" not in caplog.text


@pytest.mark.parametrize("payload,start", [
    ({"outcome": "cancelled"}, 50), ({"outcome": "steered"}, 50), ({"status": "interrupted", "outcome": "cancelled"}, None),
    ({"status": "error"}, None), ({"status": "complete", "usage": {"total": 80}}, 80),
])
def test_which_completions_move_the_token_start(payload, start):
    d = Direct()
    d.runner._token_starts["s"] = 50  # noqa: SLF001
    d.emit("message.complete", "x", text="", **payload)
    assert d.runner._token_starts.get("s") == start  # noqa: SLF001


def test_one_completion_is_measured_once_and_an_older_snapshot_does_not_undo_it():
    d = Direct()
    runner = d.runner
    runner._token_starts["s"] = 50  # noqa: SLF001
    done = dict(type="message.complete", payload={"status": "complete", "usage": {"total": 80}}, replay_epoch="e", seq=7)
    assert [runner._settle("s", done), runner._settle("s", dict(done))] == [30, 30]  # noqa: SLF001
    runner._start_from_resume("s", {"replay_epoch": "e", "last_sequence": 6, "info": {"usage": {"total": 50}}})  # noqa: SLF001
    assert runner._token_starts["s"] == 80  # noqa: SLF001
    runner._start_from_resume("s", {"replay_epoch": "e", "last_sequence": 9, "info": {"usage": {"total": 90}}})  # noqa: SLF001
    assert runner._token_starts["s"] == 90  # noqa: SLF001


# -- 중단 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_interrupt_is_sent_once_per_generation_even_when_called_together():
    gate = asyncio.Event()
    d = Direct(gate.wait)
    calls = [asyncio.create_task(d.interrupt(4)) for _ in range(2)]
    await until(lambda: d.sent)
    gate.set()
    await asyncio.gather(*calls)
    await d.interrupt(4)
    await d.interrupt(5)
    assert d.sent == [4, 5]


@async_test
async def test_refused_interrupt_is_raised_can_be_retried_and_leaves_the_waiting_turn_alone():
    errors = [RpcError("session.interrupt", 4001, "stale_generation", "stale"), HermesUnavailable("끊김")]

    async def refuse():
        if errors:
            raise errors.pop(0)

    d = Direct(refuse)
    own = d.submit("dlv_1", "m1")
    with pytest.raises(HermesError):
        await d.interrupt(1)
    with pytest.raises(HermesUnavailable):
        await d.interrupt(1)
    assert not own.stop
    with pytest.raises(HermesError):
        await d.interrupt(None)
    assert not own.stop
    await d.interrupt(1)
    assert own.stop and d.sent == [1, 1, 1]


@async_test
async def test_waiting_turn_is_stopped_even_if_it_starts_before_its_receipt():
    d = Direct()
    own = d.submit("dlv_1")
    await d.interrupt(1)
    d.start("m1", None, generation=2)
    assert d.sent == [1]
    d.receive(own, "m1")
    await until(lambda: len(d.sent) == 2)
    assert d.sent == [1, 2]


@async_test
async def test_open_request_of_a_hidden_turn_lives_only_as_long_as_its_turn():
    d = Direct()
    asked = lambda: [p["payload"]["prompt_id"] for p in d.runner._turns.open_requests("mira", "s")]  # noqa: E731, SLF001
    for ending in ("complete", "next"):
        d.start("a1", None, 1)
        d.emit("approval.request", "a1", prompt_id="p1", execution_generation=1, command="x", choices=["once", "deny"])
        d.emit("message.complete", "queued", text="", outcome="cancelled")  # 줄 섰던 다른 알림의 취소는 상관없다
        assert asked() == ["p1"]
        if ending == "complete":
            d.emit("message.complete", "a1", text="", status="complete")
        else:
            d.start("a2", None, 2)
        assert asked() == []


@async_test
async def test_request_raised_while_rejoining_outlives_the_older_snapshot():
    """스냅숏의 `prompts`는 끊기기 전에 있던 요청만 가린다. 응답을 만드는 사이 새로 뜬 요청은 거기 없다."""
    d = Direct()
    d.start("a1", None, 1)
    for prompt in ("settled", "open"):
        d.emit("approval.request", "a1", prompt_id=prompt, execution_generation=1, command="x", choices=["once", "deny"])
    d.signal("_disconnected")
    d.emit("approval.request", "a1", prompt_id="new", execution_generation=1, command="x", choices=["once", "deny"])
    d.signal("_recovered", running=True, replayed=False, generation=1, prompts=["open"])
    assert [p["payload"]["prompt_id"] for p in d.runner._turns.open_requests("mira", "s")] == ["open", "new"]  # noqa: SLF001
