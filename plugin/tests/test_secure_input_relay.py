"""공개 구독과 접수 응답만 대체하여 GatewayRunner가 인계하는 호출 수명을 검사한다."""

import asyncio

import pytest

from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import SessionState
from hejo_app.runner import SessionRef, TurnRequest


REQUEST = TurnRequest(SessionRef("mira", "session"), "delivery", "test")
ARGS = {"mode": "text", "label": "인증번호"}
TOOL = {"name": "hejo_secure_input", "tool_id": "one", "args": ARGS}


def event(seq, kind, payload, **changes):
    return dict(dict(type=kind, payload=payload, seq=seq, session_id="session",
                     replay_epoch="epoch", execution_generation=1, admission_id="receipt"), **changes)


class Pool:
    def __init__(self):
        self.state = SessionState("session", replay_epoch="epoch", last_seq=2, generation=1,
                                  subscribed=True, vault_cursor=True)
        self.frames = [event(3, "message.start", {}), event(4, "tool.start", TOOL)]
        self.receipt = dict(status="queued", ref={"session_id": "session"}, admission_id="receipt")

    async def wait(self, task):
        return await task

    async def subscribe(self, profile, stored, sink):
        self.send = sink
        return self.state, None

    async def unsubscribe(self, *args):
        pass

    async def rpc(self, profile, method, params):
        assert profile == "mira" and method == "prompt.submit"
        assert params["submission_id"] == "delivery" and params["session_id"] == self.state.effective_id
        for frame in self.frames:  # 접수 응답이 늦게 오는 순서
            self.send(frame)
        return self.receipt


def setup_turn():
    runner = GatewayRunner(Pool())
    calls = []
    runner.secure_input_listener = lambda *args: calls.append(args)
    return runner, calls


@pytest.mark.parametrize("change", [
    {"seq": 2}, {"seq": 3}, {"seq": True}, {"replay_epoch": "old"}, {"admission_id": None},
    {"session_id": "other"}, {"profile": "other"}, {"submission_id": "other"},
    {"admission_id": "other"}, {"execution_generation": 2}, {"execution_generation": True},
    {"payload": dict(TOOL, tool_id=None)}, {"payload": dict(TOOL, submission_id="other")},
    {"payload": dict(TOOL, name="other")}, {"payload": dict(TOOL, args=dict(ARGS, extra="x"))},
    {"payload": dict(TOOL, args={"mode": "text"})}, {"payload": dict(TOOL, args=dict(ARGS, mode="other"))},
    {"payload": dict(TOOL, args=dict(ARGS, label=" "))}, {"payload": dict(TOOL, args=dict(ARGS, label="x"*81))},
])
@async_test
async def test_bad_tool_frame_cannot_start_listener(change):
    runner, calls = setup_turn()
    runner.pool.frames[1].update(change)
    turn = runner.run_turn(REQUEST)
    assert (await anext(turn))["type"] == "started"
    assert (await anext(turn))["type"] == "activity"
    assert not calls
    await turn.aclose()


@pytest.mark.parametrize("scenario", [
    "receipt", "generation", "ref", "delivery", "cursor", "effective", "missing_start", "two_starts",
    "concurrent", "reused_id", "finished_before_receipt", "repeated_admission",
])
@async_test
async def test_ambiguous_turn_never_dispatched(scenario):
    runner, calls = setup_turn()
    pool = runner.pool
    if scenario == "receipt":
        pool.receipt["admission_id"] = "other"
    elif scenario == "generation":
        pool.receipt["execution_generation"] = 2
    elif scenario == "ref":
        pool.receipt["ref"]["session_id"] = "other"
    elif scenario == "delivery":
        pool.receipt["submission_id"] = "other"
    elif scenario == "cursor":
        pool.state.vault_cursor = False
    elif scenario == "effective":
        pool.state.effective_id = "other"
    elif scenario == "missing_start":
        pool.frames.pop(0)
    elif scenario == "two_starts":
        pool.frames.insert(1, event(4, "message.start", {}))
        pool.frames[-1]["seq"] = 5
    elif scenario == "concurrent":
        pool.frames.append(event(5, "tool.start", dict(TOOL, tool_id="two")))
    elif scenario == "reused_id":
        pool.frames.insert(1, event(4, "tool.start", dict(TOOL, name="other")))
        pool.frames[-1]["seq"] = 5
    elif scenario == "finished_before_receipt":
        pool.frames.append(event(5, "tool.complete", TOOL))
    elif scenario == "repeated_admission":
        previous = runner.run_turn(REQUEST)
        await anext(previous)
        await previous.aclose()
    turn = runner.run_turn(REQUEST)
    for _ in pool.frames:
        await anext(turn)
    assert not calls
    await turn.aclose()


@pytest.mark.parametrize("end", ["complete", "turn_end", "cancel", "generation", "duplicate", "overlap", "info"])
@async_test
async def test_pending_call_revoked_even_if_consumer_paused(end):
    runner, calls = setup_turn()
    turn = runner.run_turn(REQUEST)
    await anext(turn)
    await anext(turn)
    (call,) = calls
    assert call[:4] == ("mira", "session", "delivery", ARGS)
    live = call[4]
    assert await asyncio.to_thread(live)
    pool = runner.pool
    if end == "complete":
        pool.send(event(5, "tool.complete", TOOL))
    elif end == "turn_end":
        pool.send(event(5, "message.complete", {"status": "complete", "text": "done"}))
    elif end == "cancel":
        await turn.aclose()
    elif end == "generation":
        pool.state.set_generation(2)
        pool.state.set_generation(1)
    elif end == "info":
        pool.send(event(5, "session.info", {"execution_generation": 2}))
    else:
        pool.send(event(5, "tool.start", dict(TOOL, tool_id="one" if end == "duplicate" else "two")))
    assert not await asyncio.to_thread(live)
    await turn.aclose()


@async_test
async def test_distinct_calls_and_normal_reply():
    runner, calls = setup_turn()
    turn = runner.run_turn(REQUEST)
    await anext(turn)
    await anext(turn)
    runner.pool.send(event(5, "tool.complete", TOOL))
    runner.pool.send(event(6, "tool.start", dict(TOOL, tool_id="two", args=dict(ARGS, mode="keypad"))))
    await anext(turn)
    await anext(turn)
    first, second = calls
    assert not first[-1]() and second[-1]() and second[3]["mode"] == "keypad"
    runner.pool.send(event(7, "message.complete", {"status": "complete", "text": "done"}))
    assert [item["text"] async for item in turn] == ["done"]
    assert not second[-1]()
