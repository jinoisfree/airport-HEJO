"""공개 구독과 접수 응답만 대체하여 GatewayRunner가 인계하는 호출 수명을 검사한다."""

import asyncio
import json

import pytest

from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.head.secure_input import ENTERED, result_body
from hejo_app.head.secure_input_tool import NO_TAB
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


def cancelled(admission="note", **payload):
    """줄 섰다 취소된 접수의 완료. 실제 Hermes처럼 상태와 세대가 없고 그 접수의 번호가 찍힌다."""
    row = event(0, "message.complete", dict(dict(text="", content="", admission_id=admission, outcome="cancelled"),
                                            **payload), admission_id=admission)
    del row["execution_generation"]
    return row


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

    def legacy_listener(*args):
        # 기존 카드가 명시된 경우의 런타임 대역. 탭 증명이 없는 요청은 승인하지 않는다.
        if args[4] != NO_TAB or args[3]["mode"] == "screen":
            calls.append(args)
            return args[3]["mode"]

    runner.secure_input_listener = legacy_listener
    return runner, calls


async def dropped(runner, calls, admission):
    """다른 접수의 프레임은 이 턴의 활동으로도 나오지 않는다(계약 2절 **접수 구분**). 자기 완료까지 모두 소비해 확인한다."""
    frames = runner.pool.frames
    seq = max(frame["seq"] for frame in frames) + 1
    frames.append(event(seq, "message.complete", {"status": "complete", "text": "끝"}, admission_id=admission))
    events = [item async for item in runner.run_turn(REQUEST)]
    assert not calls
    assert events[-1]["type"] == "completed" and events[-1]["text"] == "끝"
    return [item for item in events if item["type"] == "activity"]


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
    if change.get("admission_id"):
        assert len(await dropped(runner, calls, "receipt")) == 2  # 탐침의 시작과 완료만
        return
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
    if scenario == "receipt":
        assert not await dropped(runner, calls, "other")
        return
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


async def pending():
    """보안 입력 요청이 떠 있는 상태까지 소비한다. 다음 순번은 7이다."""
    runner, calls = setup_turn()
    turn = runner.run_turn(REQUEST)
    await through(turn, "one")
    (call,) = calls
    assert call[-1]()
    return runner.pool, call[-1], turn


@async_test
async def test_other_cancellations_keep_pending_input_until_it_finishes():
    """줄 서 있던 알림이 연달아 취소돼도 떠 있는 입력과 그 결과 처리는 그대로다."""
    pool, live, turn = await pending()
    pool.send(dict(cancelled("note"), seq=7))
    pool.send(dict(cancelled("note2"), seq=8))
    assert live()
    result = json.dumps(result_body(ENTERED, 2, ARGS["mode"]), separators=(",", ":"))
    pool.send(event(9, "tool.complete", dict(TOOL, is_error=False, result=result)))
    assert not live()
    pool.send(event(10, "message.complete", {"status": "complete", "text": "끝"}))
    assert [item["text"] async for item in turn if item["type"] == "completed"] == ["끝"]


@pytest.mark.parametrize("change", [
    {"seq": 8}, {"seq": 6}, {"seq": True}, {"replay": True}, {"replayed": True}, {"replay_epoch": "old"},
    {"session_id": "other"}, {"profile": "other"}, {"submission_id": "other"}, {"type": "_disconnected"},
    "authority", "subscribed", "vault_cursor", "effective_id", "generation",
])
@async_test
async def test_cancellation_keeps_every_stream_check_while_input_is_pending(change):
    pool, live, turn = await pending()
    row = dict(cancelled(), seq=7)
    if change == "authority":
        pool.send(event(7, "session.usage", {}, authority_epoch=7))
        assert live()
        row.update(seq=8, authority_epoch=8)
    elif change == "generation":
        pool.state.set_generation(2)
        pool.state.set_generation(1)
    elif isinstance(change, str):
        kept = getattr(pool.state, change)
        setattr(pool.state, change, "other" if change == "effective_id" else False)
    else:
        row.update(change)
    pool.send(row)
    if change in ("subscribed", "vault_cursor", "effective_id"):
        setattr(pool.state, change, kept)  # 되돌아와도 다시 열리지 않는다
    assert not live()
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


WAIT = {"mode": "wait", "label": "휴대폰 앱에서 로그인 승인"}


@pytest.mark.parametrize("scenario", ["done", "done_reused", "cancelled", "expired", "failed", "unconfirmed", "entered"])
@async_test
async def test_wait_done_keeps_turn_for_next_card_with_fresh_probe(scenario):
    """연속 인증: 대기 카드의 done 뒤에는 새 작업 탭 확인을 거쳐 같은 전달에서 다음 카드를 받는다.
    cancelled·expired·failed·unconfirmed(그리고 wait에서 나올 수 없는 entered) 뒤에는 기존처럼 받지 않는다."""
    runner, calls = setup_turn()
    first = dict(TOOL, args=dict(WAIT, show="#qr"))
    runner.pool.frames[-1] = event(6, "tool.start", first)
    turn = runner.run_turn(REQUEST)
    for _ in runner.pool.frames:
        await anext(turn)
    status = "done" if scenario.startswith("done") else scenario
    body = {"status": status, "length": 2} if status == "entered" else {"status": status}
    runner.pool.send(event(7, "tool.complete", dict(first, is_error=False, result=json.dumps(body))))
    seq = 8
    if scenario != "done_reused":
        start, done = probe("again")
        runner.pool.send(event(seq, "tool.start", start))
        runner.pool.send(event(seq + 1, "tool.complete", done))
        seq += 2
    runner.pool.send(event(seq, "tool.start", dict(TOOL, tool_id="two")))
    for _ in range(7, seq + 1):
        await anext(turn)
    assert calls[0][3] == dict(WAIT, show="#qr") and not calls[0][-1]()
    if scenario == "done":
        _, second = calls
        assert second[-1]() and second[3] == ARGS
    else:
        assert len(calls) == 1
    runner.pool.send(event(seq + 1, "message.complete", {"status": "complete", "text": "done"}))
    assert [item["text"] async for item in turn] == ["done"]
    assert not calls[-1][-1]()


@pytest.mark.parametrize("args", [dict(ARGS, show="#qr"), dict(WAIT, show=""), dict(WAIT, show="x" * 201),
                                  dict(WAIT, show=7), dict(WAIT, extra="x"), dict(WAIT, mode="picture")])
@async_test
async def test_show_only_with_wait_and_no_other_arguments(args):
    runner, calls = setup_turn()
    runner.pool.frames[-1]["payload"] = dict(TOOL, args=args)
    turn = runner.run_turn(REQUEST)
    for _ in runner.pool.frames:
        await anext(turn)
    assert not calls
    await turn.aclose()


# 대행 호출(`tool_call`)과 모델 호출 차례 경계(`agent.step`) 수락 시험(handoff 9절 AC-01~07, AC-10~11).
# 거부 시험은 모두 `bridged_frames`의 성공 경로에 방해 요소 하나만 더하거나 바꾼다. 대조는 T1이 맡는다.

SECURE = "hejo_secure_input"
BRIDGE = "tool_call"
OTHER = dict(tool_id="other", name="browser_exec", args={"code": "pass"})


def numbered(frames):
    """기존 시험처럼 순번을 3부터 연속으로 다시 매긴다."""
    for seq, frame in enumerate(frames, 3):
        frame["seq"] = seq
    return frames


def bridged_frames(name=BRIDGE, step=True):
    """실제 Hermes v1.0.7에서 관측한 순서의 성공 경로 프레임.

    탐침 완료 → agent.step → session.usage → thinking.delta×2 → tool.generating(name) → thinking.delta
    → 보안 입력 tool.start(벗긴 인자). `step=False`는 agent.step 이하 없이 작성 중 → 시작만 둔다(기존 직접 호출).
    """
    start, done = probe()
    frames = [event(0, "message.start", {}), event(0, "tool.start", start), event(0, "tool.complete", done)]
    if step:
        thinking = event(0, "thinking.delta", {"text": "생각"})
        frames += [event(0, "agent.step", {"iteration": 2}),
                   event(0, "session.usage", {"usage": {"context_used": 5, "context_max": 10}}),
                   thinking, dict(thinking), event(0, "tool.generating", {"name": name}), dict(thinking)]
    else:
        frames.append(event(0, "tool.generating", {"name": name}))
    frames.append(event(0, "tool.start", dict(TOOL)))
    return numbered(frames)


def kind_index(frames, kind, nth=0):
    return [i for i, frame in enumerate(frames) if frame["type"] == kind][nth]


async def through(turn, call, started=True):
    """`call`의 tool.start 활동이 나올 때까지 소비한다. 그 프레임 처리(dispatch) 뒤에야 활동이 나온다.

    번역기가 agent.step 등을 버려 내보내는 항목 수가 프레임 수와 다르므로 개수 대신 마지막 프레임의 활동으로 끝을 안다.
    """
    items = []
    while not (items and items[-1].get("key") == call and items[-1].get("state") == "running"):
        items.append(await asyncio.wait_for(anext(turn), 5))
    assert not started or items[0]["type"] == "started"
    return items


async def relay(frames):
    """프레임 전부(마지막은 보안 입력 tool.start)를 실제로 소비한 뒤 턴과 연결 기록을 돌려준다."""
    runner, calls = setup_turn()
    runner.pool.frames = frames
    turn = runner.run_turn(REQUEST)
    await through(turn, frames[-1]["payload"]["tool_id"])
    return runner, calls, turn


async def rejected(frames):
    runner, calls, turn = await relay(frames)
    assert not calls
    await turn.aclose()


@pytest.mark.parametrize("probe_first", [False, True])
@async_test
async def test_screen_dispatch_is_bound_to_one_live_call(probe_first):
    args = dict(ARGS, mode="screen")
    frames = bridged_frames()
    frames[-1]["payload"]["args"] = args
    if not probe_first:
        del frames[1:3]
    runner, calls, turn = await relay(numbered(frames))
    (call,) = calls
    assert call[:5] == ("mira", "session", "delivery", args, BINDING if probe_first else NO_TAB)
    assert call[5]()
    runner.pool.send(event(len(frames) + 3, "tool.start", dict(TOOL, args=args)))
    assert not call[5]()
    await turn.aclose()


@pytest.mark.parametrize("scenario", ["direct", "bridge", "denied", "failed", "malformed", "changed",
                                      "parallel", "replayed", "invalid", "early_complete"])
@async_test
async def test_browser_and_screen_share_live_exclusive_authority(scenario):
    runner, calls = setup_turn()
    requests = []

    def browser(*args):
        requests.append(args)
        return scenario != "denied"

    runner.secure_input_listener.browser = browser
    frames = bridged_frames(name=BRIDGE if scenario == "bridge" else "hejo_browser")
    args = {"action": "read"}
    if scenario == "invalid":
        args["code"] = "private"
    start = dict(name="hejo_browser", args=args, tool_id="browse", context="private")
    frames[-1]["payload"] = start
    if scenario == "replayed":
        frames[-1]["replayed"] = True
    runner.pool.frames = frames
    seq = len(frames) + 3
    result = dict(status="ok", text="private", controls=[])
    if scenario == "failed":
        result = dict(status="failed")
    if scenario == "malformed":
        result["extra"] = "private"
    done = event(seq, "tool.complete", dict(start, is_error=False, result=json.dumps(result)))
    if scenario == "changed":
        done["payload"]["args"] = {"action": "scroll", "delta": 1}
    if scenario == "early_complete":
        frames.append(done)
    turn = runner.run_turn(REQUEST)
    items = await through(turn, "browse")
    if scenario in ("invalid", "replayed", "early_complete"):
        assert not requests
    else:
        (request,) = requests
        assert request[:4] == ("mira", "session", "delivery", args)
        assert request[-1]() == (scenario != "denied")
    if scenario == "parallel":
        runner.pool.send(event(seq, "tool.start", OTHER))
    elif scenario != "early_complete":
        runner.pool.send(done)
    assert all(not entry[-1]() for entry in requests)
    runner.pool.send(event(seq + 1, "tool.start", dict(TOOL, args=dict(ARGS, mode="screen"))))
    items += await through(turn, "one", started=False)
    assert "private" not in str(items)
    assert len(calls) == int(scenario in ("direct", "bridge"))
    await turn.aclose()


@pytest.mark.parametrize("mode", ["text", "keypad"])
@pytest.mark.parametrize("status", [
    "done", "entered", "failed", "expired", "disconnected", "unconfirmed", "cancelled", "changed",
])
@async_test
async def test_redirect_requires_original_args_and_screen_completion(mode, status):
    runner, calls = setup_turn()

    def redirect(*args):
        calls.append(args)
        return "screen"

    runner.secure_input_listener = redirect
    args = dict(ARGS, mode=mode)
    first = dict(TOOL, args=args)
    pool = runner.pool
    pool.frames = [event(3, "message.start", {}), event(4, "tool.start", first)]
    turn = runner.run_turn(REQUEST)
    await through(turn, "one")
    (call,) = calls
    assert call[3:5] == (args, NO_TAB) and call[-1]()
    body = {"status": status}
    if status == "entered":
        body["length"] = 2
    if status == "changed":
        first = dict(first, args=dict(args, mode="screen"))
        body["status"] = "done"
    pool.send(event(5, "tool.complete", dict(first, is_error=False, result=json.dumps(body))))
    pool.send(event(6, "tool.start", dict(TOOL, tool_id="two", args=dict(ARGS, mode="screen"))))
    await through(turn, "two", started=False)
    assert not call[-1]()
    assert len(calls) == (2 if status == "done" else 1)
    await turn.aclose()


@pytest.mark.parametrize("original,effective,probe_first", [
    ("text", "text", False), ("keypad", None, False), ("keypad", None, True), ("wait", "screen", True),
    ("screen", "text", False), ("text", "keypad", True), ("keypad", "wait", True),
])
@async_test
async def test_invalid_mode_or_missing_required_proof_revokes_call(original, effective, probe_first):
    runner, calls = setup_turn()

    def listener(*args):
        calls.append(args)
        return effective

    runner.secure_input_listener = listener
    frames = runner.pool.frames
    frames[-1]["payload"] = dict(TOOL, args=dict(ARGS, mode=original))
    if not probe_first:
        del frames[1:3]
        numbered(frames)
    turn = runner.run_turn(REQUEST)
    await through(turn, "one")
    (call,) = calls
    assert not call[-1]()
    await turn.aclose()


@pytest.mark.parametrize("fault", ["text", "keypad", "wait", "replay", "receipt", "concurrent", "target"])
@async_test
async def test_no_probe_never_bypasses_delivery_or_legacy_requirements(fault):
    args = dict(ARGS, mode=fault if fault in ("text", "keypad", "wait") else "screen")
    if fault == "target":
        args["start"] = "https://example.com"
    frames = [event(0, "message.start", {})]
    if fault == "concurrent":
        frames.append(event(0, "tool.start", OTHER))
    frames.append(event(0, "tool.start", dict(TOOL, args=args), replay=fault == "replay",
                        admission_id="other" if fault == "receipt" else "receipt"))
    if fault == "receipt":
        runner, calls = setup_turn()
        runner.pool.frames = numbered(frames)
        assert not await dropped(runner, calls, "receipt")
        return
    await rejected(numbered(frames))


@async_test
async def test_t1_bridged_call_after_agent_step_starts_listener_once(caplog):
    """T1(AC-01): 실제 순서의 대행 호출은 탭 확인 근거로 연결 함수를 정확히 1회 부른다."""
    runner, calls, turn = await relay(bridged_frames())
    (call,) = calls
    assert call[:5] == ("mira", "session", "delivery", ARGS, BINDING)
    assert call[-1]()
    assert "hejo_secure_input failed" not in caplog.text
    await turn.aclose()


@async_test
async def test_t2_other_tool_after_bridge_generating_blocks_listener():
    """T2(AC-02): 작성 중(tool_call) 뒤 보안 입력 전에 다른 도구가 실행되면 연결하지 않는다."""
    frames = bridged_frames()
    index = kind_index(frames, "tool.generating") + 1
    frames[index:index] = [event(0, "tool.start", OTHER), event(0, "tool.complete", OTHER)]
    await rejected(numbered(frames))


@pytest.mark.parametrize("payload", [{"name": "browser_exec"}, {"name": "terminal"}, {}])
@async_test
async def test_t3_other_generating_name_blocks_listener(payload):
    """T3(AC-03): 작성 중 이벤트의 이름이 hejo_secure_input도 tool_call도 아니면(이름 없음 포함) 연결하지 않는다."""
    frames = bridged_frames()
    frames[kind_index(frames, "tool.generating")]["payload"] = payload
    await rejected(frames)


@async_test
async def test_t4_bridge_generating_while_tool_runs_blocks_listener():
    """T4(AC-04): 도구 실행 중(탐침 시작과 완료 사이)의 tool_call 작성 중은 근거를 지운다."""
    frames = bridged_frames()
    index = kind_index(frames, "tool.complete")
    frames.insert(index, event(0, "tool.generating", {"name": BRIDGE}))
    await rejected(numbered(frames))


@async_test
async def test_t5_direct_call_without_agent_step_still_starts_listener():
    """T5(AC-05): agent.step 없는 기존 직접 호출(hejo_secure_input 작성 중)은 그대로 1회 연결된다."""
    runner, calls, turn = await relay(bridged_frames(name=SECURE, step=False))
    (call,) = calls
    assert call[:5] == ("mira", "session", "delivery", ARGS, BINDING)
    assert call[-1]()
    await turn.aclose()


@pytest.mark.parametrize("reprobe", [False, True])
@async_test
async def test_t6_bridged_call_consumes_binding_once(reprobe):
    """T6(AC-06): 대행 호출의 근거는 한 번만 쓰인다. 새 탐침이 있을 때만(대조) 다음 대행 호출이 연결된다."""
    runner, calls, turn = await relay(bridged_frames())
    (first,) = calls
    assert first[:5] == ("mira", "session", "delivery", ARGS, BINDING)
    pool = runner.pool
    seq = pool.frames[-1]["seq"] + 1
    result = json.dumps(result_body(ENTERED, 2, ARGS["mode"]), separators=(",", ":"))
    pool.send(event(seq, "tool.complete", dict(TOOL, is_error=False, result=result)))
    done = await asyncio.wait_for(anext(turn), 5)
    assert done["key"] == "one" and done["state"] == "done"
    assert not first[-1]()
    seq += 1
    again = []
    if reprobe:
        start, finish = probe("again")
        again += [event(0, "tool.start", start), event(0, "tool.complete", finish)]
    second_args = dict(ARGS, label="비밀번호")
    again += [event(0, "agent.step", {"iteration": 3}), event(0, "tool.generating", {"name": BRIDGE}),
              event(0, "tool.start", dict(TOOL, tool_id="two", args=second_args))]
    for offset, frame in enumerate(again):
        frame["seq"] = seq + offset
        pool.send(frame)
    await through(turn, "two", started=False)
    if reprobe:
        _, second = calls
        assert second[:5] == ("mira", "session", "delivery", second_args, BINDING)
        assert second[-1]()
    else:
        assert len(calls) == 1
    await turn.aclose()


@pytest.mark.parametrize("change", [{"replayed": True}, {"replay": True}, {"execution_generation": 2}, "repeated_seq"])
@async_test
async def test_t7_ambiguous_bridge_generating_blocks_listener(change):
    """T7(AC-07): 대행 경로의 작성 중 이벤트가 재생 표시·세대 불일치·순번 중복이면 연결하지 않는다."""
    frames = bridged_frames()
    index = kind_index(frames, "tool.generating")
    if change == "repeated_seq":
        frames[index]["seq"] = frames[index - 1]["seq"]
    else:
        frames[index].update(change)
    await rejected(frames)


@async_test
async def test_t8_direct_call_after_agent_step_starts_listener_once():
    """T8(AC-10): 탐침 → agent.step → 직접 호출(hejo_secure_input 작성 중) → 보안 입력 시작은 1회 연결된다."""
    runner, calls, turn = await relay(bridged_frames(name=SECURE))
    (call,) = calls
    assert call[:5] == ("mira", "session", "delivery", ARGS, BINDING)
    assert call[-1]()
    await turn.aclose()


@pytest.mark.parametrize("change", [
    "running", {"replayed": True}, {"replay": True}, {"execution_generation": 2}, "repeated_seq",
])
@async_test
async def test_t9_ambiguous_agent_step_blocks_listener(change):
    """T9(AC-11): 도구 실행 중이거나 재생 표시·세대 불일치·순번 중복인 agent.step은 근거를 남기지 않는다."""
    frames = bridged_frames()
    index = kind_index(frames, "agent.step")
    if change == "running":
        frames.insert(kind_index(frames, "tool.complete"), event(0, "agent.step", {"iteration": 1}))
        numbered(frames)
    elif change == "repeated_seq":
        frames[index]["seq"] = frames[index - 1]["seq"]
    else:
        frames[index].update(change)
    await rejected(frames)
