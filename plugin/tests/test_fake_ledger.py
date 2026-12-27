"""시험 대역의 접수 장부: 같은 전달 번호는 한 번만 실행된다. 기대값은 실제 Hermes에서 본 동작이다(`check-compat.sh`의 '다시 접수')."""

from __future__ import annotations

import asyncio
import threading

import pytest

from fake_gateway import Complete as Done, Delta as Piece, FakeGateway, Hold
from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Wait
from harness import async_test
from hejo_app.hermes_gateway import GatewayPool, HermesCompat, RpcError
from hejo_app.runner import HermesUnavailable, NotSubmitted, SessionRef, TurnRequest


def turn(fake: FakeHermes, delivery: str = "dlv_1", **more) -> TurnRequest:
    fake.bind_session("s1", "mira")
    return TurnRequest(session=SessionRef("mira", "s1"), delivery_id=delivery, text="안녕", **more)


async def read(fake: FakeHermes, request: TurnRequest) -> list[dict]:
    return [event async for event in fake.run_turn(request)]


async def cut(fake: FakeHermes, request: TurnRequest, until: str) -> list[dict]:
    """`until` 이벤트까지 듣다가 엔진이 꺼진다."""
    seen: list[dict] = []

    async def listen() -> None:
        async for event in fake.run_turn(request):
            seen.append(event)

    task = asyncio.create_task(listen())
    while not any(event["type"] == until for event in seen):
        await asyncio.sleep(0)
    task.cancel()
    await asyncio.gather(task, return_exceptions=True)
    return seen


@async_test
async def test_runner_continues_the_same_turn_after_the_listener_is_gone():
    fake, gate = FakeHermes.with_team(), Gate()
    fake.script("mira", Delta("앞"), Wait(gate), Delta("뒤"), Complete())
    await cut(fake, turn(fake), "delta")
    gate.open()
    events = await read(fake, turn(fake, resumed=True))
    assert events[-1]["type"] == "completed" and events[-1]["text"] == "앞뒤"
    again = await read(fake, turn(fake, resumed=True))
    assert again == [events[-1]]  # 끝난 번호는 답만 준다
    assert len(fake.calls_of("run_turn")) == 1 and len(fake.calls_of("resume_turn")) == 2


@async_test
async def test_runner_shows_an_open_approval_again_until_it_is_answered():
    fake = FakeHermes.with_team()
    fake.script("mira", Approval("req_1"), Complete("끝"))
    first = await cut(fake, turn(fake), "approval")
    stream = fake.run_turn(turn(fake, resumed=True))
    assert await anext(stream) == first[-1]
    fake.respond_approval(SessionRef("mira", "s1"), "req_1", "once")
    assert (await anext(stream))["text"] == "끝"
    await stream.aclose()


@async_test
async def test_runner_refuses_an_unknown_number_and_waits_for_hermes():
    fake = FakeHermes.with_team()
    with pytest.raises(NotSubmitted):
        await read(fake, turn(fake, resumed=True))
    fake.unavailable = True
    with pytest.raises(HermesUnavailable):
        await read(fake, turn(fake, "dlv_2"))
    task = asyncio.create_task(read(fake, turn(fake, resumed=True)))
    await asyncio.sleep(0.05)
    assert not task.done()
    fake.unavailable = False
    with pytest.raises(NotSubmitted):
        await task


@pytest.fixture
def gateway():
    fake = FakeGateway().start()
    fake.add_session("mira", "s1")
    yield fake
    fake.stop()


@pytest.fixture
def ask(gateway):
    pool = GatewayPool(attach=gateway.attach, compat=HermesCompat())

    def call(method: str, **params):
        return pool.run(pool.rpc("mira", method, {"session_id": "s1", **params}))

    call("session.resume")
    yield call
    pool.close()


def users(gateway) -> list[str]:
    return [m["display_metadata"]["submission_id"] for m in gateway.sessions["s1"].messages if m["role"] == "user"]


def test_gateway_runs_a_number_once(gateway, ask):
    gate = threading.Event()
    gateway.script("mira", Hold(gate), Done("끝"))
    first = ask("prompt.submit", text="안녕", submission_id="dlv_1")
    assert ask("prompt.submit", text="안녕", submission_id="dlv_1")["admission_id"] == first["admission_id"]
    with pytest.raises(RpcError) as refused:
        ask("prompt.submit", text="다른 글", submission_id="dlv_1")
    assert (refused.value.reason, refused.value.data.get("field")) == ("admission_conflict", "request_id")
    gate.set()
    while gateway.sessions["s1"].pumping:
        pass
    done = ask("prompt.submit", text="안녕", submission_id="dlv_1")
    assert (done["status"], done["outcome"], users(gateway), gateway.violations) == ("terminal", "completed", ["dlv_1"], [])


def test_gateway_crash_leaves_an_unknown_result_that_holds_the_queue(gateway, ask):
    gateway.script("mira", Piece("절반"), Hold(threading.Event()))
    lost = ask("prompt.submit", text="하나", submission_id="dlv_1")
    ask("prompt.submit", text="둘", submission_id="dlv_2")
    while gateway.sessions["s1"].rows[lost["admission_id"]]["status"] != "started":
        pass
    gateway.crash()
    rows = ask("session.resume")["pending"]
    assert [row["status"] for row in rows] == ["unknown", "queued"]
    with pytest.raises(RpcError):
        ask("prompt.cancel", admission_id=lost["admission_id"])
    freed = {"admission_id": lost["admission_id"], "execution_generation": rows[0]["execution_generation"]}
    for _ in range(2):  # 두 번 풀어도 같은 영수증이다
        assert ask("prompt.resolve_unknown", **freed)["outcome"] == "interrupted"
    while gateway.sessions["s1"].pumping:
        pass
    assert users(gateway) == ["dlv_1", "dlv_2"] and gateway.sessions["s1"].rows == {}


def test_gateway_can_lose_only_the_reply(gateway, ask):
    gateway.trouble("prompt.submit", after=True)
    with pytest.raises((HermesUnavailable, RpcError)):
        ask("prompt.submit", text="안녕", submission_id="dlv_1")
    gateway.trouble("session.resume", "storage_unavailable")
    with pytest.raises(RpcError) as refused:
        ask("session.resume")
    assert refused.value.reason == "storage_unavailable"
    ask("session.resume")
    while gateway.sessions["s1"].pumping:
        pass
    assert users(gateway) == ["dlv_1"]
    assert gateway.submit_late("s1", gateway.calls_of("prompt.submit")[0])["status"] == "terminal"
