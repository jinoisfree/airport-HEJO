"""전달은 자기 접수의 완료로만 닫힌다(계약 2절 **접수 구분**, 수락 기준 AC1·AC2의 어댑터 쪽)."""

from __future__ import annotations

import asyncio
import threading

import pytest

from fake_gateway import Approve, Complete, Delta, Hold
from harness import async_test, wait_for as until
from hejo_app.adapter import GatewayRunner
from hejo_app.gateway_frames import FrameTranslator
from hejo_app.hermes_gateway import SessionState
from hejo_app.runner import SessionRef, TurnRequest


@pytest.fixture(autouse=True)
def quick(monkeypatch):
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.05,))


async def open_ref(runner: GatewayRunner) -> SessionRef:
    opened = await asyncio.to_thread(lambda: runner.open_session("mira", idempotency_key="tsess_1"))
    return SessionRef("mira", opened.hermes_session_id)


async def collect(runner: GatewayRunner, ref: SessionRef, delivery: str, seen: asyncio.Event | None = None, **request) -> list[dict]:
    events = []
    async for event in runner.run_turn(TurnRequest(ref, delivery, "일", **request)):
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
    # 다른 접수의 허락은 이 질문에 보이지 않는다(자동 차례면 그 스트림에 보인다). 가를 수 없으면 지금까지처럼 보인다.
    assert [e["request_id"] for e in events if e["type"] == "approval"] == ([] if receipt and foreign else ["p"])


@async_test
async def test_turn_whose_completion_is_unreplayable_gets_its_own_answer_while_a_later_turn_runs(fake_gateway, gateway_pool):
    """재생할 수 없는 끊김에서 내 완료를 놓치고 다음 차례가 돌고 있어도, 대화 기록에서 내 전달 id의 답을 찾아 닫는다."""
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
    assert (events[-1]["status"], events[-1]["text"], events[-1]["tokens"]) == ("complete", "놓친 답", None)
    assert "알림 답" not in str(events)


@pytest.mark.parametrize("kind", [None, "internal_notification", "process_complete"])
@pytest.mark.parametrize("before", [True, False])
@async_test
async def test_request_of_the_turn_ahead_is_shown_exactly_once(fake_gateway, gateway_pool, kind, before):
    """앞에서 도는 자동 차례의 허락은 종류와 상관없이, 내 질문보다 먼저 떴든 나중에 떴든 자동 차례 쪽에서 한 번만 보인다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    loop, shown, readers = asyncio.get_running_loop(), [], []

    async def read(where, events):
        async for event in events:
            if event["type"] == "approval":
                shown.append((where, event["command"]))
                await until(lambda: len(fake_gateway.calls_of("prompt.submit")) == 2)
                await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "once")
        return event["text"]

    runner.auto_turn_listener = lambda turn: readers.append(asyncio.run_coroutine_threadsafe(read("auto", turn.events), loop))
    fake_gateway.script("mira", Complete("답 1"))
    fake_gateway.script("mira", Complete("답 2"))
    gate = threading.Event()
    async with asyncio.timeout(5):
        await collect(runner, ref, "dlv_1")
        await asyncio.to_thread(fake_gateway.auto_turn, ref.hermes_session_id, Hold(gate), Approve("rm -rf ./x"), Complete("알림 답"), kind=kind)
        if before:
            gate.set()
            await until(lambda: shown)
        mine = asyncio.create_task(read("mine", runner.run_turn(TurnRequest(ref, "dlv_2", "일"))))
        await until(lambda: len(fake_gateway.calls_of("prompt.submit")) == 2)
        gate.set()
        assert await mine == "답 2"
        assert [await asyncio.wrap_future(r) for r in readers] == ["알림 답"]
    assert shown == [("auto", "rm -rf ./x")]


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
    """시작부터 끝까지 놓쳤으면 대화 기록에서, 아직 줄에 있으면 이벤트로 자기 답을 받는다."""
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
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "내 답")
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
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "내 답") and "알림" not in str(events)


@async_test
async def test_turn_seen_only_after_its_missed_start_is_told_from_the_next(fake_gateway, gateway_pool):
    """시작을 놓치고 또 끊긴 사이 끝나도 내 답을 찾는다. 뒤 차례의 답을 쓰지 않는다."""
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
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "내 답")


@pytest.mark.parametrize("still_open", [True, False])
@async_test
async def test_request_settled_while_disconnected_is_not_shown_again(fake_gateway, gateway_pool, still_open):
    """내 질문의 허락: 재생할 수 없게 끊긴 사이 풀렸으면 풀렸다고 알리고, 아직 열려 있으면 다시 보이지 않고 그대로 답할 수 있다."""
    runner = GatewayRunner(gateway_pool)
    ref = await open_ref(runner)
    session, events = fake_gateway.sessions[ref.hermes_session_id], []
    fake_gateway.script("mira", Approve("x"), Hold(gate := threading.Event()), Complete("답"))

    async def ask():
        async for event in runner.run_turn(TurnRequest(ref, "dlv_1", "일")):
            events.append(event)

    async def during():
        if not still_open:
            [answer] = session.prompts.values()
            answer.get_loop().call_soon_threadsafe(answer.set_result, None)
            await asyncio.sleep(0.05)

    async with asyncio.timeout(10):
        turn = asyncio.create_task(ask())
        await until(lambda: any(e["type"] == "approval" for e in events))
        [request] = [e["request_id"] for e in events if e["type"] == "approval"]
        await cut_off(fake_gateway, gateway_pool, asyncio.sleep(0), session, during)
        if still_open:
            await asyncio.to_thread(runner.respond_approval, ref, request, "once")
        gate.set()
        await turn
    kinds = [e["type"] for e in events if e["type"] in ("approval", "request_cancelled")]
    assert kinds.count("approval") == 1 and events[-1]["text"] == "답"
    assert kinds[-1] == ("approval" if still_open else "request_cancelled")
