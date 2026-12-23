"""전달은 자기 접수의 완료로만 닫힌다(계약 2절 **접수 구분**, 수락 기준 AC1·AC2의 어댑터 쪽)."""

from __future__ import annotations

import asyncio
import threading

import pytest

from fake_gateway import Approve, Complete, Delta, Hold
from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.gateway_frames import FrameTranslator
from hejo_app.hermes_gateway import SessionState
from hejo_app.runner import SessionRef, TurnRequest


async def open_ref(runner: GatewayRunner) -> SessionRef:
    opened = await asyncio.to_thread(lambda: runner.open_session("mira", idempotency_key="tsess_1"))
    return SessionRef("mira", opened.hermes_session_id)


async def collect(runner: GatewayRunner, ref: SessionRef, delivery: str, seen: asyncio.Event | None = None) -> list[dict]:
    events = []
    async for event in runner.run_turn(TurnRequest(ref, delivery, "일")):
        events.append(event)
        if seen is not None and event["type"] == "delta":
            seen.set()
    return events


@pytest.mark.parametrize("outcome", ["cancelled", "steered"])
@async_test
async def test_other_admissions_empty_completion_does_not_close_the_turn(fake_gateway, gateway_pool, outcome):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    gate, seen = threading.Event(), asyncio.Event()
    fake_gateway.script("mira", Delta("진짜 "), Hold(gate), Complete("진짜 답", total=70))
    turn = asyncio.create_task(collect(runner, ref, "dlv_1", seen))
    async with asyncio.timeout(5):
        await seen.wait()
        await asyncio.to_thread(fake_gateway.cancel_queued, ref.hermes_session_id, None, outcome)
        gate.set()
        events = await turn
    done = [e for e in events if e["type"] == "completed"]
    assert [(e["status"], e["text"], e["tokens"]) for e in done] == [("complete", "진짜 답", 70)]


@async_test
async def test_question_behind_an_unshown_turn_gets_its_own_answer_and_the_next_one_too(fake_gateway, gateway_pool):
    """듣는 쪽이 없어도(표시하지 않는 차례) 앞 차례의 글·완료가 뒤에서 기다리던 질문의 답이 되지 않는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    fake_gateway.script("mira", Complete("답 1", total=100))
    fake_gateway.script("mira", Complete("답 2", total=180))
    fake_gateway.script("mira", Complete("답 3", total=200))
    gate = threading.Event()
    async with asyncio.timeout(5):
        first = await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Delta("알림"), Hold(gate), Complete("알림 답", total=150),
                                kind="internal_notification")
        turn = asyncio.create_task(collect(runner, ref, "dlv_2"))
        while len(fake_gateway.calls_of("prompt.submit")) < 2:
            await asyncio.sleep(0.005)
        gate.set()
        second = await turn
        third = await collect(runner, ref, "dlv_3")
    assert [(e[-1]["text"], e[-1]["tokens"]) for e in (first, second, third)] == [("답 1", 100), ("답 2", 30), ("답 3", 20)]
    assert "알림" not in str(second) and [e["type"] for e in second].count("started") == 1


@pytest.mark.parametrize("outcome,status", [("cancelled", "interrupted"), ("steered", "complete")])
@async_test
async def test_own_queued_admission_settled_without_running(fake_gateway, gateway_pool, outcome, status):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    fake_gateway.script("mira", Complete("답 1", total=100))
    fake_gateway.script("mira", Complete("실행되지 않음", total=999))
    fake_gateway.script("mira", Complete("답 3", total=160))
    gate = threading.Event()
    async with asyncio.timeout(5):
        await collect(runner, ref, "dlv_1")
        session = fake_gateway.sessions[ref.hermes_session_id]
        await asyncio.to_thread(fake_gateway.auto_turn, session.id, Hold(gate), Complete(total=130), kind=None)
        turn = asyncio.create_task(collect(runner, ref, "dlv_2"))
        while not (session.running and session.queue):
            await asyncio.sleep(0.005)
        await asyncio.to_thread(fake_gateway.cancel_queued, session.id, session.queue[0][0], outcome)
        events = await turn
        gate.set()
        third = await collect(runner, ref, "dlv_3")
    assert [(e["type"], e.get("status"), e.get("text"), e.get("tokens")) for e in events] == [("completed", status, "", None)]
    assert third[-1]["tokens"] == 30  # 쓰지 않은 접수는 시작값을 건드리지 않는다


@pytest.mark.parametrize("payload,status", [
    ({"outcome": "cancelled"}, "interrupted"), ({"outcome": "steered"}, "complete"), ({}, "complete"),
    ({"outcome": "cancelled", "status": "complete"}, "complete"), ({"outcome": "completed", "status": "error"}, "error"),
])
def test_status_of_completion_without_status(payload, status):
    frame = {"method": "event", "params": {"type": "message.complete", "payload": {"text": "", **payload}}}
    assert FrameTranslator().translate(frame)[0]["status"] == status


class EarlyPool:
    """영수증보다 이벤트가 먼저 도착하는 연결 계층 대역."""

    def __init__(self, frames, receipt):
        self.frames, self.receipt = frames, receipt

    async def wait(self, task):
        return await task

    async def subscribe(self, profile, stored, sink):
        self.send = sink
        return SessionState(stored, replay_epoch="epoch", generation=0, subscribed=True, vault_cursor=True), None

    async def unsubscribe(self, *args):
        pass

    async def rpc(self, profile, method, params):
        for seq, (kind, payload, admission) in enumerate(self.frames, 1):
            params = dict(type=kind, payload=payload, seq=seq, session_id="s", replay_epoch="epoch", execution_generation=seq)
            self.send({**params, "admission_id": admission} if admission else params)
        return self.receipt


@pytest.mark.parametrize("receipt,foreign,texts", [
    ("mine", "other", ["내 답"]),       # 둘 다 있고 다르다: 글과 완료를 버린다
    ("mine", None, ["남의 답"]),        # 이벤트에 번호가 없다: 기존 동작
    (None, "other", ["남의 답"]),       # 영수증에 번호가 없다: 기존 동작
])
@async_test
async def test_events_that_arrive_before_the_receipt_are_judged_after_it(receipt, foreign, texts):
    frames = [("message.start", {}, foreign), ("approval.request", {"prompt_id": "p", "execution_generation": 1}, foreign),
              ("message.complete", {"status": "complete", "text": "남의 답"}, foreign),
              ("message.start", {}, "mine"), ("message.complete", {"status": "complete", "text": "내 답"}, "mine")]
    runner = GatewayRunner(EarlyPool(frames, {"admission_id": receipt, "status": "queued"} if receipt else {}))
    async with asyncio.timeout(5):
        events = await collect(runner, SessionRef("mira", "s"), "dlv")
    assert [e["text"] for e in events if e["type"] == "completed"] == texts
    # 자동 차례로 넘어가지 않은 차례의 허락은 어디에도 보이지 않으므로, 버리면 뒤의 이 턴까지 멈춘다.
    assert [e["request_id"] for e in events if e["type"] == "approval"] == ["p"] and runner._prompts  # noqa: SLF001


@async_test
async def test_turn_whose_completion_is_unreplayable_ends_when_a_later_turn_runs(fake_gateway, gateway_pool):
    """재생할 수 없는 끊김에서 내 완료를 놓치고 다음 차례가 돌고 있으면, 남의 완료를 답으로 쓰지도 영원히 기다리지도 않는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    mine, auto, attach, seen = threading.Event(), threading.Event(), threading.Event(), asyncio.Event()
    original = gateway_pool._attach  # noqa: SLF001 - 다시 붙는 때를 시험이 정한다

    def held(profile):
        attach.wait(5)
        return original(profile)

    fake_gateway.script("mira", Delta("하나"), Hold(mine), Complete("놓친 답"))
    turn = asyncio.create_task(collect(runner, ref, "dlv_1", seen))
    async with asyncio.timeout(10):
        await seen.wait()
        gateway_pool._attach = held  # noqa: SLF001
        await asyncio.to_thread(fake_gateway.drop_all)
        session = fake_gateway.sessions[ref.hermes_session_id]
        await asyncio.to_thread(fake_gateway.auto_turn, session.id, Hold(auto), Complete("알림 답"))
        mine.set()
        while not (session.running and not session.queue):
            await asyncio.sleep(0.005)
        session.epoch, session.ring = "restarted", []
        attach.set()
        while not fake_gateway.calls_of("session.resume"):
            await asyncio.sleep(0.005)
        auto.set()
        events = await turn
    assert events[-1]["type"] == "completed" and events[-1]["status"] == "error" and events[-1]["tokens"] is None
    assert "알림 답" not in str(events)


@pytest.mark.parametrize("kind", [None, "internal_notification", "process_complete"])
@async_test
async def test_request_of_the_turn_ahead_is_shown_exactly_once(fake_gateway, gateway_pool, kind):
    """보이지 않는 차례의 허락은 뒤에서 기다리는 턴이 보여 준다. 자동 차례로 넘어간 허락은 그쪽에서만 보인다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    loop, shown, readers = asyncio.get_running_loop(), [], []

    async def read(where, events):
        async for event in events:
            if event["type"] == "approval":
                shown.append((where, event["tool_name"], event["command"]))
                await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
            elif event["type"] == "completed":
                return event["text"]

    runner.auto_turn_listener = lambda turn: readers.append(asyncio.run_coroutine_threadsafe(read("auto", turn.events), loop))
    fake_gateway.script("mira", Complete("답 1"))
    fake_gateway.script("mira", Complete("답 2"))
    gate = threading.Event()
    async with asyncio.timeout(5):
        await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Hold(gate), Approve("rm -rf ./x"), Complete("알림 답"), kind=kind)
        mine = asyncio.create_task(read("mine", runner.run_turn(TurnRequest(ref, "dlv_2", "일"))))
        while len(fake_gateway.calls_of("prompt.submit")) < 2:
            await asyncio.sleep(0.005)
        gate.set()
        assert await mine == "답 2"
        assert [await asyncio.wrap_future(r) for r in readers] == (["알림 답"] if kind == "process_complete" else [])
    assert [(where, command) for where, _, command in shown] == [("auto" if kind == "process_complete" else "mine", "rm -rf ./x")]


async def cut_off(fake_gateway, gateway_pool, turn, session, during, after=()):
    """연결을 끊은 사이 `during()`을 하고, 재생할 수 없게 다시 붙은 뒤 `after`의 문을 차례로 연다."""
    attach, original = threading.Event(), gateway_pool._attach  # noqa: SLF001 - 다시 붙는 때를 시험이 정한다

    def held(profile):
        attach.wait(5)
        return original(profile)

    gateway_pool._attach = held  # noqa: SLF001
    before = len(fake_gateway.calls_of("session.resume"))
    await asyncio.to_thread(fake_gateway.drop_all)
    await during()
    session.epoch, session.ring = f"restarted-{before}", []
    attach.set()
    while len(fake_gateway.calls_of("session.resume")) == before:
        await asyncio.sleep(0.005)
    await asyncio.sleep(0.05)
    for gate in after:
        gate.set()
    return await turn


@pytest.mark.parametrize("mine_ran", [True, False])
@async_test
async def test_turn_missed_from_start_to_end_does_not_wait_forever(fake_gateway, gateway_pool, mine_ran):
    """시작까지 놓친 턴은 스냅숏의 대기열로 가린다. 아직 줄에 있으면 자기 답을 받는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    first, second = threading.Event(), threading.Event()
    session = fake_gateway.sessions[ref.hermes_session_id]
    fake_gateway.script("mira", Complete("내 답"))
    await asyncio.to_thread(fake_gateway.auto_turn, session.id, Hold(first), Complete("알림 A"))
    turn = asyncio.create_task(collect(runner, ref, "dlv_1"))

    async def during():
        if not mine_ran:
            return
        await asyncio.to_thread(fake_gateway.auto_turn, session.id, Hold(second), Complete("알림 B"))
        first.set()
        while not (session.running and not session.queue):
            await asyncio.sleep(0.005)

    async with asyncio.timeout(10):
        while not (session.running and session.queue):
            await asyncio.sleep(0.005)
        await asyncio.sleep(0.05)
        events = await cut_off(fake_gateway, gateway_pool, turn, session, during, [first, second])
    assert (events[-1]["status"], events[-1]["text"]) == (("error", "") if mine_ran else ("complete", "내 답"))
    assert "알림" not in str(events)


@pytest.mark.parametrize("later", [True, False])
@async_test
async def test_snapshot_answer_of_a_later_turn_is_not_mine(fake_gateway, gateway_pool, later):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    mine, seen = threading.Event(), asyncio.Event()
    session = fake_gateway.sessions[ref.hermes_session_id]
    fake_gateway.script("mira", Delta("하나"), Hold(mine), Complete("내 답"))
    turn = asyncio.create_task(collect(runner, ref, "dlv_1", seen))

    async def during():
        if later:
            await asyncio.to_thread(fake_gateway.auto_turn, session.id, Complete("알림 답"))
        mine.set()
        while session.pumping:
            await asyncio.sleep(0.005)

    async with asyncio.timeout(10):
        await seen.wait()
        events = await cut_off(fake_gateway, gateway_pool, turn, session, during)
    assert (events[-1]["status"], events[-1]["text"]) == (("error", "") if later else ("complete", "내 답"))


@pytest.mark.parametrize("kind", [None, "internal_notification", "process_complete"])
@pytest.mark.parametrize("settled", [False, True])
@async_test
async def test_request_already_open_before_my_question_is_shown(fake_gateway, gateway_pool, kind, settled):
    """허락이 먼저 떠 있고 질문이 나중에 와도 보인다. 이미 풀렸거나 자동 차례로 넘어간 허락은 다시 보이지 않는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    fake_gateway.script("mira", Complete("답 1"))
    fake_gateway.script("mira", Complete("답 2"))
    seen, original = [], gateway_pool.on_event

    def spy(profile, stored, params):
        original(profile, stored, params)
        seen.append(params["type"])

    gateway_pool.on_event = spy
    runner.auto_turn_listener = lambda turn: None
    gate = threading.Event()
    async with asyncio.timeout(5):
        await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Approve("x", settle=settled), Hold(gate), Complete("끝"), kind=kind)
        while ("approval.settled" if settled else "approval.request") not in seen:
            await asyncio.sleep(0.005)
        shown = []
        if settled or kind == "process_complete":
            gate.set()
        if kind == "process_complete" and not settled:
            session = fake_gateway.sessions[ref.hermes_session_id]
            assert not runner._turns.open_requests("mira", session.id)  # noqa: SLF001
            return
        async for event in runner.run_turn(TurnRequest(ref, "dlv_2", "일")):
            if event["type"] == "approval":
                shown.append(event["command"])
                await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
                gate.set()
        assert (event["type"], event["text"]) == ("completed", "답 2")
    assert shown == ([] if settled else ["x"])
    assert not runner._turns.open_requests("mira", ref.hermes_session_id)  # noqa: SLF001


def test_snapshot_between_turns_does_not_finish_a_queued_question():
    """앞 차례가 끝나고 내 차례가 시작하기 전의 스냅숏에서 마지막 답은 앞 차례의 것이다."""
    snapshot = {"running": False, "execution_generation": 3, "messages": [{"role": "assistant", "content": "알림 답"}],
                "pending": [{"admission_id": "mine", "status": "queued"}]}
    assert GatewayRunner._ended(snapshot, None, "mine") is None  # noqa: SLF001
    # 대기열이 멈췄으면 시작하지 않는다. 기다리지도, 앞 차례의 답을 쓰지도 않는다.
    stuck = {**snapshot, "pending": [{"admission_id": "old", "status": "unknown"}, *snapshot["pending"]]}
    for held in (stuck, {**snapshot, "queue_held": True}):
        done = GatewayRunner._ended(held, None, "mine")  # noqa: SLF001
        assert (done["status"], done["text"]) == ("error", "")
    for pending in ([], [{"admission_id": "mine", "status": "started"}], [{"admission_id": "other", "status": "queued"}], None):
        assert GatewayRunner._ended({**snapshot, "pending": pending}, None, "mine")["text"] == "알림 답"  # noqa: SLF001


@async_test
async def test_turn_seen_only_after_its_missed_start_is_told_from_the_next(fake_gateway, gateway_pool):
    """시작은 놓쳤어도 내 접수의 글을 보았으면 세대를 안다. 다시 끊긴 사이 끝난 뒤 차례의 답을 쓰지 않는다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    first, middle, mine = threading.Event(), threading.Event(), threading.Event()
    session, seen = fake_gateway.sessions[ref.hermes_session_id], asyncio.Event()
    fake_gateway.script("mira", Hold(middle), Delta("하나"), Hold(mine), Complete("내 답"))
    await asyncio.to_thread(fake_gateway.auto_turn, session.id, Hold(first), Complete("알림 A"))
    turn = asyncio.create_task(collect(runner, ref, "dlv_1", seen))

    async def start_mine():
        first.set()
        while session.queue or not session.running:
            await asyncio.sleep(0.005)

    async def finish_mine():
        await asyncio.to_thread(fake_gateway.auto_turn, session.id, Complete("알림 B"))
        mine.set()
        while session.pumping:
            await asyncio.sleep(0.005)

    async with asyncio.timeout(10):
        while not (session.running and session.queue):
            await asyncio.sleep(0.005)
        await asyncio.sleep(0.05)
        await cut_off(fake_gateway, gateway_pool, seen.wait(), session, start_mine, [middle])
        events = await cut_off(fake_gateway, gateway_pool, turn, session, finish_mine)
    assert (events[-1]["status"], events[-1]["text"]) == ("error", "")


@pytest.mark.parametrize("still_open", [True, False])
@async_test
async def test_request_settled_while_disconnected_is_not_shown_again(fake_gateway, gateway_pool, still_open):
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    session, gate = fake_gateway.sessions[ref.hermes_session_id], threading.Event()
    fake_gateway.script("mira", Complete("답 1"))
    fake_gateway.script("mira", Complete("답 2"))
    async with asyncio.timeout(10):
        await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, session.id, Approve("x"), Hold(gate), Complete("끝"), kind=None)
        while not runner._turns.open_requests("mira", session.id):  # noqa: SLF001
            await asyncio.sleep(0.005)

        async def during():
            if not still_open:
                [answer] = session.prompts.values()
                answer.get_loop().call_soon_threadsafe(answer.set_result, None)
                await asyncio.sleep(0.05)

        async def ask():
            shown = []
            async for event in runner.run_turn(TurnRequest(ref, "dlv_2", "일")):
                if event["type"] == "approval":
                    shown.append(event["command"])
                    await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
            return shown, event["text"]

        async def later():
            while len(fake_gateway.calls_of("prompt.submit")) < 2:
                await asyncio.sleep(0.005)
            await asyncio.sleep(0.05)
            gate.set()

        await asyncio.to_thread(fake_gateway.drop_all)
        await during()
        session.epoch, session.ring = "restarted", []
        shown, _ = await asyncio.gather(ask(), later())
    assert shown == (["x"] if still_open else [], "답 2")


@async_test
async def test_request_arriving_while_joining_is_shown_once(fake_gateway, gateway_pool, monkeypatch):
    """듣기 시작한 뒤 `join`이 끝나기 전에 온 허락은 큐와 열린 목록 양쪽에 있다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    gate, original, shown = threading.Event(), gateway_pool.subscribe, []
    fake_gateway.script("mira", Complete("답 1"))
    fake_gateway.script("mira", Complete("답 2"))
    async with asyncio.timeout(5):
        await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Hold(gate), Approve("x"), Complete("끝"), kind=None)

        async def slow(*args):
            result = await original(*args)
            gate.set()
            while not runner._turns.open_requests("mira", ref.hermes_session_id):  # noqa: SLF001
                await asyncio.sleep(0.005)
            return result

        monkeypatch.setattr(gateway_pool, "subscribe", slow)
        async for event in runner.run_turn(TurnRequest(ref, "dlv_2", "일")):
            if event["type"] == "approval":
                shown.append(event["command"])
                await asyncio.sleep(0.05)
                await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
    assert shown == ["x"] and event["text"] == "답 2"
