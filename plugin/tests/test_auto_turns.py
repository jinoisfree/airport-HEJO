"""Hermes가 스스로 시작한 차례를 듣고 넘긴다(계약 2절 **자동 차례**, 수락 기준 AC2·AC3·AC5의 어댑터 쪽)."""

from __future__ import annotations

import asyncio
import threading
import time
from types import SimpleNamespace

import pytest

from fake_gateway import Approve, Clarify, Complete, Delta, Drop, Hold, Tool
from harness import async_test, wait_for as until
from hejo_app import auto_turns
from hejo_app.adapter import GatewayRunner
from hejo_app.auto_turns import Submission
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
@pytest.mark.parametrize("kind", ["process_complete", "async_delegation_complete", "internal_notification", None])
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
    assert (turn.session, turn.after, turn.at) == (ref, "dlv_1", None)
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
async def test_text_typed_on_another_screen_is_not_delivered_but_counts_for_tokens(fake_gateway, gateway_pool):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    listener = Listener(runner)
    fake_gateway.script("mira", Complete(total=100))
    await collect(runner, ref, "dlv_1")
    await asyncio.to_thread(fake_gateway.typed_turn, ref.hermes_session_id, Delta("남의 "), Complete("남의 답", total=400))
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
async def test_interrupt_stops_the_auto_turn_once_and_cancels_the_waiting_question(fake_gateway, gateway_pool):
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
    assert [call["execution_generation"] for call in fake_gateway.calls_of("session.interrupt")] == [2]
    assert len(fake_gateway.calls_of("prompt.cancel")) == 1 and session.generation == 2  # 줄 선 질문은 시작하지 않는다
    never.set()
    assert (await collect(runner, ref, "dlv_3"))[-1]["status"] == "complete"  # 다음 질문까지 멈추지 않는다


# -- 콜백을 직접 불러 보는 규칙 ----------------------------------------------------------------------------------------
def row(admission, input_id=None, status="started", **extra):
    """대기 목록의 행. `input_id`를 주지 않으면 자동 차례다."""
    return {"admission_id": admission, "status": status, "input_id": input_id or f"auto-{admission}",
            "automation": input_id is None, **extra}


class Direct:
    """연결 스레드 자리에서 `on_event`를 직접 부른다."""

    def __init__(self, rpc=None):
        self.sent = []

        async def record(profile, method, params):
            self.sent.append((method, params.get("execution_generation", params.get("admission_id"))))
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

    def start(self, admission, input_id=None):
        """Hermes의 순서: `message.start`가 먼저, 그 행이 `started`인 목록이 바로 뒤에 온다."""
        self.emit("message.start", admission)
        self.pending(row(admission, input_id))

    def pending(self, *rows):
        self.emit("session.info", pending=list(rows))

    def cut(self):
        self.pool.on_event("mira", "s", {"type": "_disconnected"})

    def rejoin(self, *messages, rows=(), prompts=(), replayed=False, last=None, epoch="e"):
        snapshot = {"replay_epoch": epoch, "last_sequence": self.seq if last is None else last, "messages": list(messages),
                    "pending": list(rows), "prompts": list(prompts)}
        self.pool.on_event("mira", "s", {"type": "_recovered", "payload": {"replayed": replayed, "snapshot": snapshot}})

    def submit(self, delivery, admission=None):
        own = Submission(delivery, admission)
        self.runner._turns.session("mira", "s").issued[delivery] = own  # noqa: SLF001
        return own

    async def interrupt(self, generation, epoch=None):
        await self.runner._turns.interrupt("mira", "s", SessionState("s", replay_epoch=epoch, generation=generation))  # noqa: SLF001


async def read(turn):
    async with asyncio.timeout(2):
        return [event async for event in turn.events]


def recorded_turn(key, text, ended, delivery=None, reason="stop"):
    return [
        dict(role="user", message_id=key, display_kind="automation" if delivery is None else None,
             display_metadata={"submission_id": delivery}),
        dict(role="assistant", content=text, timestamp=ended, finish_reason=reason),
    ]


@async_test
async def test_snapshot_recovers_an_unseen_answer_at_the_same_time_as_a_live_completion():
    d = Direct()
    d.start("heard")
    d.emit("message.complete", "heard", status="complete", text="전에 들은 답")
    d.submit("dlv_2", "mine")
    d.start("mine", "dlv_2")
    d.emit("message.complete", "mine", status="complete", text="내 답")
    ended = int(time.time()) - 1
    heard = recorded_turn("auto-heard", "전에 들은 답", ended)
    missed = recorded_turn("new-input", "놓친 답", ended)
    mine = recorded_turn("mine", "내 답", ended, delivery="dlv_2")
    d.cut()
    d.rejoin(*heard, *missed, *mine)
    d.cut()
    d.rejoin(*heard, *missed, *mine)
    d.emit("message.start", "duplicate-admission")
    d.pending(row("duplicate-admission", "new-input", automation=True))
    d.emit("message.complete", "duplicate-admission", status="complete", text="놓친 답")
    heard_turn, recovered = d.turns
    assert heard_turn.input_id == "auto-heard" and (await read(heard_turn))[-1]["text"] == "전에 들은 답"
    assert recovered.input_id == "new-input" and (await read(recovered))[-1]["text"] == "놓친 답"


@async_test
async def test_recovery_preserves_original_input_independently_in_each_session():
    received = []
    runner = SimpleNamespace(auto_turn_listener=received.append, _forget_start=lambda stored: None)
    listener = auto_turns.AutoTurns(runner)
    sessions = [SessionRef("mira", "one"), SessionRef("mira", "two"), SessionRef("nova", "one")]
    snapshot = {"messages": recorded_turn("sample-same-input", "자동 답", time.time()), "pending": []}
    for _ in range(2):
        for ref in sessions:
            listener.on_event(ref.profile, ref.hermes_session_id, {"type": "_recovered", "payload": {"snapshot": snapshot}})
    assert [(turn.session, turn.input_id) for turn in received] == [(ref, "sample-same-input") for ref in sessions]
    assert [(await read(turn))[-1]["text"] for turn in received] == ["자동 답"] * len(sessions)


@async_test
async def test_an_unknown_event_does_not_close_the_open_automatic_turn():
    d = Direct()
    d.start("running")
    d.emit("message.delta", "unresolved", text="관계없는 늦은 이벤트")
    d.emit("message.complete", "running", status="complete", text="실제 답")
    (turn,) = d.turns
    assert (await read(turn))[-1]["text"] == "실제 답"


@pytest.mark.parametrize("completed", [False, True])
@async_test
async def test_an_already_handed_input_with_another_admission_does_not_replace_the_open_turn(completed):
    d = Direct()
    d.start("first")
    if completed:
        d.emit("message.complete", "first", status="complete", text="첫 답")
        d.start("next")
    active = "next" if completed else "first"
    d.emit("message.start", "duplicate")
    d.pending(row(active), row("duplicate", "auto-first", automation=True))
    d.emit("message.complete", "duplicate", status="complete", text="중복 답")
    d.emit("message.complete", active, status="complete", text="진행 중이던 차례의 답")
    assert [turn.admission_id for turn in d.turns] == (["first", "next"] if completed else ["first"])
    assert (await read(d.turns[-1]))[-1]["text"] == "진행 중이던 차례의 답"


@async_test
async def test_steering_admission_does_not_close_or_replace_an_automatic_turn():
    d = Direct()
    d.submit("dlv_1", "base")
    d.start("base", "dlv_1")
    d.emit("message.complete", "base", status="complete", text="원래 답")
    d.start("running")
    d.pending(row("running"), row("steer", "dlv_steered", steering=True))
    d.emit("message.complete", "steer", outcome="steered")
    d.emit("message.complete", "running", status="complete", text="끼워 넣은 글 이후 답")
    d.start("following")
    current, following = d.turns
    assert (await read(current))[-1]["text"] == "끼워 넣은 글 이후 답"
    assert current.after == following.after == "dlv_1"


@async_test
async def test_conflicting_history_cannot_supply_the_open_turn_with_an_answer():
    d = Direct()
    d.start("open")
    d.cut()
    ended = int(time.time()) - 1
    first = recorded_turn("auto-open", "첫 결과", ended)
    conflict = recorded_turn("auto-open", "다른 결과", ended)
    stopped = recorded_turn("stopped", "", ended, reason="interrupted")
    d.rejoin(*first, *conflict, *stopped)
    d.cut()
    d.rejoin(*recorded_turn("stopped", "중단 뒤 늦은 결과", ended))
    (turn,) = d.turns
    assert (await read(turn))[-1]["status"] == "error"


def test_after_is_the_last_started_delivery_not_a_submitted_one():
    d = Direct()
    d.start("a0")
    d.submit("dlv_1", "m1")
    d.submit("dlv_2", "m2")
    d.start("a1")
    d.start("m1", "dlv_1")
    d.start("a2")
    d.emit("message.complete", "m2", outcome="cancelled", text="")  # 시작하지 않고 취소된 접수
    d.start("a3")
    assert [t.after for t in d.turns] == [None, None, "dlv_1", "dlv_1"]


def test_after_when_the_start_arrives_before_the_receipt():
    """영수증을 아직 못 받았어도 목록의 행이 내 전달 id를 알려 준다."""
    d = Direct()
    d.submit("dlv_0", "m0")
    d.start("m0", "dlv_0")
    own = d.submit("dlv_1")
    d.start("m1", "dlv_1")
    d.start("a1")
    assert own.admission == "m1" and [t.after for t in d.turns] == ["dlv_1"]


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
    d.start("t1", "tui-1")
    assert "s" not in d.runner._token_starts  # noqa: SLF001 - 놓친 차례가 쓴 양이 다음 턴에 붙지 않는다
    d.emit("message.complete", "a1", text="늦은 완료", status="complete")
    d.cut()
    d.rejoin(*recorded_turn("auto-a1", "늦은 완료", time.time()), rows=[row("t1", "tui-1")])
    (turn,) = d.turns
    events = await read(turn)
    assert [e["type"] for e in events] == ["started", "started", "delta", "completed"]
    assert events[-1]["status"] == "error" and events[-1]["tokens"] is None


@pytest.mark.parametrize("replayed", [True, False])
@pytest.mark.parametrize("running,status", [("a1", "complete"), ("a2", "error"), (None, "error")])
@async_test
async def test_turn_still_running_after_a_gap_keeps_its_full_answer(replayed, running, status):
    """재생이 잘려도 같은 차례가 돌고 있으면 닫지 않는다. 곧 올 완료에 전체 답이 있다. 돌지도 않고 끝도 모르면 오류로 닫는다."""
    d = Direct()
    d.runner._token_starts["s"] = 5  # noqa: SLF001
    d.start("a1")
    d.cut()
    d.rejoin(rows=[row(running)] if running else [], replayed=replayed)
    d.emit("message.complete", "a1", text="전체 답", status="complete", usage={"total": 40})
    events = await read(d.turns[0])
    done = events[-1]
    assert [e["type"] for e in events if e["type"] != "usage"] == ["started", "completed"]
    assert (done["status"], done["text"]) == (status, "전체 답" if status == "complete" else "")
    assert done["tokens"] == (35 if replayed and status == "complete" else None)  # 놓친 구간이 있으면 쓴 양을 모른다


@async_test
async def test_turn_does_not_stay_open_when_the_connection_never_returns(monkeypatch):
    monkeypatch.setattr(auto_turns, "RECOVERY_SECONDS", 0)
    d = Direct()
    d.start("a1")
    d.cut()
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
    assert d.sent == [("session.interrupt", 4), ("session.interrupt", 5)]


@async_test
async def test_a_new_epoch_can_interrupt_a_reused_generation():
    d = Direct()
    for epoch in ("first", "first", "restarted", "restarted"):
        await d.interrupt(4, epoch)
    assert d.sent == [("session.interrupt", 4), ("session.interrupt", 4)]


@async_test
async def test_refused_interrupt_is_raised_can_be_retried_and_leaves_the_waiting_turn_alone():
    errors = [RpcError("session.interrupt", 4001, "stale_generation", "stale"), HermesUnavailable("끊김")]

    async def refuse():
        if errors:
            raise errors.pop(0)

    d = Direct(refuse)
    own = d.submit("dlv_1")  # 영수증을 기다리는 접수
    with pytest.raises(HermesError):
        await d.interrupt(1)
    with pytest.raises(HermesUnavailable):
        await d.interrupt(1)
    assert not own.stop
    with pytest.raises(HermesError):
        await d.interrupt(None)
    assert not own.stop
    await d.interrupt(1)
    assert own.stop and d.sent == [("session.interrupt", 1)] * 3


@async_test
async def test_waiting_question_is_cancelled_before_the_running_turn_is_stopped():
    d = Direct()
    d.start("a1")
    d.submit("dlv_1", "m1")
    ended = d.submit("dlv_0", "m0")
    ended.heard = False  # 엔진이 이미 닫은 전달은 건드리지 않는다
    await asyncio.gather(d.interrupt(1), d.interrupt(1))
    assert d.sent == [("prompt.cancel", "m1"), ("session.interrupt", 1)]


@async_test
async def test_request_raised_while_rejoining_outlives_the_older_snapshot():
    """스냅숏의 `prompts`는 끊기기 전에 있던 요청만 가린다. 응답을 만드는 사이 새로 뜬 요청은 거기 없다."""
    d = Direct()
    d.start("a1")
    ask = lambda prompt: dict(prompt_id=prompt, execution_generation=1, command="x", choices=["once", "deny"])  # noqa: E731
    for prompt in ("settled", "open"):
        d.emit("approval.request", "a1", **ask(prompt))
    d.cut()
    known = d.seq
    d.emit("approval.request", "a1", **ask("new"))
    d.rejoin(rows=[row("a1")], prompts=[{"kind": "approval", **ask("open")}], last=known)
    d.emit("message.complete", "a1", text="답", status="complete")
    assert [(e["type"], e.get("request_id")) for e in await read(d.turns[0]) if "request_id" in e] == [
        ("approval", "settled"), ("approval", "open"), ("request_cancelled", "settled"), ("approval", "new")]
