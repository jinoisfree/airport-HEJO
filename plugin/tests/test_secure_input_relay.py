"""공개 구독과 접수 응답만 대체하여 GatewayRunner가 인계하는 호출 수명을 검사한다."""

import asyncio
import json

import pytest

from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import SessionState
from hejo_app.runner import SessionRef, TurnRequest


REQUEST = TurnRequest(SessionRef("mira", "session"), "delivery", "test")
ARGS = {"mode": "text", "label": "인증번호"}
TOOL = {"name": "hejo_secure_input", "tool_id": "one", "args": ARGS}
PROBE = 'f = cdp("Page.getFrameTree")["frameTree"]["frame"]\nprint("HEJO_TAB", f["id"], f["loaderId"])'
BINDING = ("A" * 32, "B" * 32)
OUTPUT = "HEJO_TAB %s %s\n" % BINDING
SUCCESS = dict(success=True, exit_code=0, output=OUTPUT)


def probe(call="probe"):
    start = dict(name="browser_exec", tool_id=call, args={"code": PROBE})
    return start, dict(start, result=json.dumps(SUCCESS), is_error=False)


def event(seq, kind, payload, **changes):
    return dict(dict(type=kind, payload=payload, seq=seq, session_id="session",
                     replay_epoch="epoch", execution_generation=1, admission_id="receipt"), **changes)


class Pool:
    def __init__(self):
        self.state = SessionState("session", replay_epoch="epoch", last_seq=2, generation=1,
                                  subscribed=True, vault_cursor=True)
        start, done = probe()
        self.frames = [event(3, "message.start", {}), event(4, "tool.start", start),
                       event(5, "tool.complete", done), event(6, "tool.start", TOOL)]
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
    {"seq": 2}, {"seq": 5}, {"seq": 7}, {"seq": True}, {"replay_epoch": "old"}, {"admission_id": None},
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
    runner.pool.frames[-1].update(change)
    turn = runner.run_turn(REQUEST)
    assert (await anext(turn))["type"] == "started"
    for _ in range(3):
        assert (await anext(turn))["type"] == "activity"
    assert not calls
    await turn.aclose()


@pytest.mark.parametrize("scenario", [
    "receipt", "generation", "ref", "ref_generation", "ref_conflict", "ref_bool",
    "delivery", "cursor", "effective", "missing_start", "two_starts",
    "concurrent", "reused_id", "finished_before_receipt", "repeated_admission", "missing_probe",
    "intervening", "probe_overlap", "replayed", "authority", "echoed_profile", "duplicate", "repeated_seq",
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
    elif scenario == "ref_generation":
        pool.receipt["ref"]["execution_generation"] = 2
    elif scenario == "ref_conflict":
        pool.receipt["execution_generation"] = 1
        pool.receipt["ref"]["execution_generation"] = 2
    elif scenario == "ref_bool":
        pool.receipt["ref"]["execution_generation"] = True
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
    elif scenario == "concurrent":
        pool.frames.append(event(7, "tool.start", dict(TOOL, tool_id="two")))
    elif scenario == "reused_id":
        pool.frames[-1]["payload"] = dict(TOOL, tool_id="probe")
    elif scenario == "finished_before_receipt":
        pool.frames.append(event(7, "tool.complete", dict(TOOL, is_error=False, result='{"status":"failed"}')))
    elif scenario == "missing_probe":
        del pool.frames[1:3]
    elif scenario in ("intervening", "probe_overlap"):
        other = dict(tool_id="other", name="browser_exec", args={"code": "pass"})
        index = 2 if scenario == "probe_overlap" else 3
        pool.frames[index:index] = [event(0, "tool.start", other), event(0, "tool.complete", other)]
    elif scenario == "replayed":
        pool.frames[2]["replayed"] = True
    elif scenario == "authority":
        pool.frames[1]["authority_epoch"] = 1
        pool.receipt["authority_epoch"] = 2
    elif scenario == "echoed_profile":
        pool.receipt["ref"]["profile"] = "other"
    elif scenario == "duplicate":
        pool.frames.insert(3, pool.frames[2].copy())
    elif scenario == "repeated_seq":
        pool.frames[2]["seq"] = 4
    elif scenario == "repeated_admission":
        previous = runner.run_turn(REQUEST)
        await anext(previous)
        await previous.aclose()
    if scenario != "repeated_seq":
        for seq, frame in enumerate(pool.frames, 3):
            frame["seq"] = seq
    turn = runner.run_turn(REQUEST)
    for _ in pool.frames:
        await anext(turn)
    assert not calls
    await turn.aclose()


@async_test
async def test_generation_roundtrip_before_message_start_blocks_listener():
    runner, calls = setup_turn()
    pool = runner.pool
    submit = pool.rpc

    async def changed(*args):
        pool.state.set_generation(2)
        pool.state.set_generation(1)
        return await submit(*args)

    pool.rpc = changed
    turn = runner.run_turn(REQUEST)
    for _ in pool.frames:
        await anext(turn)
    assert not calls
    await turn.aclose()


@async_test
async def test_probe_evidence_never_appears_in_activity_or_log(caplog):
    runner, calls = setup_turn()
    runner.pool.frames[1]["payload"]["context"] = OUTPUT
    turn = runner.run_turn(REQUEST)
    events = [await anext(turn) for _ in runner.pool.frames]
    assert len(calls) == 1
    assert all(token not in repr(events) + caplog.text for token in (*BINDING, "HEJO_TAB"))
    await turn.aclose()


@pytest.mark.parametrize("index, change", [
    (1, {"args": {"code": "pass"}}), (1, {"args": {"code": PROBE + "\npass"}}),
    (1, {"truncated": True}), (1, {"args": {"code": PROBE, "session": "other"}}),
    (2, {"args": {"code": "pass"}}), (2, {"name": "other"}), (2, {"tool_id": "other"}),
    (2, {"profile": "other"}), (2, {"session_id": "other"}), (2, {"submission_id": "other"}),
    (2, {"execution_generation": True}), (2, {"admission_id": "other"}), (2, {"replay": True}),
    (2, {"is_error": 0}), (2, {"error": "failed"}), (2, {"truncated": True}),
    (2, {"result": json.dumps(dict(SUCCESS, exit_code=False))}),
    (2, {"result": json.dumps(dict(SUCCESS, success=1))}),
    (2, {"result": json.dumps(dict(SUCCESS, truncated=True))}),
    (2, {"result": json.dumps(dict(SUCCESS, exit_code=1))}),
    (2, {"result": json.dumps(SUCCESS).replace("{", '{"success":false,')}),
    (2, {"result": SUCCESS}), (2, {"result": "broken"}),
    *[(2, {"result": json.dumps(dict(SUCCESS, output=out))})
      for out in ("", OUTPUT + "\n", OUTPUT + "pass", " " + OUTPUT, OUTPUT.replace("A", "!"), OUTPUT[:-3])],
])
@async_test
async def test_only_exact_successful_probe_allows_input(index, change):
    runner, calls = setup_turn()
    runner.pool.frames[index]["payload"].update(change)
    turn = runner.run_turn(REQUEST)
    for _ in runner.pool.frames:
        await anext(turn)
    assert not calls
    await turn.aclose()


@pytest.mark.parametrize("end", ["complete", "turn_end", "cancel", "generation", "duplicate", "overlap", "info"])
@async_test
async def test_pending_call_revoked_even_if_consumer_paused(end):
    runner, calls = setup_turn()
    turn = runner.run_turn(REQUEST)
    for _ in runner.pool.frames:
        await anext(turn)
    (call,) = calls
    assert call[:5] == ("mira", "session", "delivery", ARGS, BINDING)
    live = call[-1]
    assert await asyncio.to_thread(live)
    pool = runner.pool
    if end == "complete":
        pool.send(event(7, "tool.complete", dict(TOOL, is_error=False, result='{"status":"expired"}')))
    elif end == "turn_end":
        pool.send(event(7, "message.complete", {"status": "complete", "text": "done"}))
    elif end == "cancel":
        await turn.aclose()
    elif end == "generation":
        pool.state.set_generation(2)
        pool.state.set_generation(1)
    elif end == "info":
        pool.send(event(7, "session.info", {"execution_generation": 2}))
    else:
        pool.send(event(7, "tool.start", dict(TOOL, tool_id="one" if end == "duplicate" else "two")))
    assert not await asyncio.to_thread(live)
    await turn.aclose()


@pytest.mark.parametrize("scenario", [
    "entered", "missing", "unconfirmed", "failed", "expired", "cancelled", "damaged", "error", "changed", "reused",
])
@async_test
async def test_only_confirmed_result_and_new_probe_allow_next_call(scenario):
    runner, calls = setup_turn()
    turn = runner.run_turn(REQUEST)
    for _ in runner.pool.frames:
        await anext(turn)
    complete = dict(TOOL, is_error=False, result='{"status":"entered","length":2}')
    if scenario in ("unconfirmed", "failed", "expired", "cancelled"):
        complete["result"] = json.dumps({"status": scenario})
    elif scenario == "damaged":
        complete["result"] = '{"status":"entered","length":true}'
    elif scenario == "missing":
        del complete["result"]
    elif scenario == "error":
        complete["is_error"] = True
    elif scenario == "changed":
        complete["args"] = dict(ARGS, label="다른 값")
    runner.pool.send(event(7, "tool.complete", complete))
    seq = 8
    if scenario != "reused":
        start, done = probe("again")
        runner.pool.send(event(seq, "tool.start", start))
        runner.pool.send(event(seq + 1, "tool.complete", done))
        seq += 2
    runner.pool.send(event(seq, "tool.start", dict(TOOL, tool_id="two", args=dict(ARGS, mode="keypad"))))
    for _ in range(7, seq + 1):
        await anext(turn)
    assert not calls[0][-1]()
    if scenario == "entered":
        _, second = calls
        assert second[-1]() and second[3]["mode"] == "keypad"
    else:
        assert len(calls) == 1
    runner.pool.send(event(seq + 1, "message.complete", {"status": "complete", "text": "done"}))
    assert [item["text"] async for item in turn] == ["done"]
    assert not calls[-1][-1]()
