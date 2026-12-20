"""공개 구독 표본. 접수 응답보다 앞서 받은 탐색도 같은 전달의 완료에서만 인정한다."""

import hashlib
import json

import pytest

from harness import async_test
from hejo_app.adapter import GatewayRunner
from test_secure_input_relay import Pool, REQUEST, event

URL = "https://search.shopping.naver.com/search/all?query=신발&sort=price"
PROOF = "search_url_sha256"
EXPECTED = hashlib.sha256(URL.encode()).hexdigest()
SUCCESS = dict(success=True, exit_code=0, output="출력 표식")


def navigation(code=None, call="call", result=SUCCESS):
    start = dict(name="browser_exec", tool_id=call, args={"code": code or f"new_tab('{URL}')"})
    return [("tool.start", start), ("tool.complete", dict(start, is_error=False, result=json.dumps(result)))]


def turn(*steps):
    pool = Pool()
    stream = [("message.start", {}), *steps, ("message.complete", {"status": "complete", "text": "답"})]
    pool.frames = [event(i, kind, data) for i, (kind, data) in enumerate(stream, 3)]
    return GatewayRunner(pool)


async def run(runner):
    events = [item async for item in runner.run_turn(REQUEST)]
    assert events[-1]["type"] == "completed"
    assert all(PROOF not in item for item in events[:-1])
    return events[-1].get(PROOF)


@pytest.mark.parametrize("code", [f"new_tab('{URL}')", f'goto_url("{URL}")\nwait_for_load()'])
@async_test
async def test_exact_digest_once_and_no_tool_data_in_events_or_logs(code, caplog):
    runner = turn(*navigation(code), ("message.delta", {"text": "답"}))
    events = [item async for item in runner.run_turn(REQUEST)]
    assert [item["type"] for item in events] == ["started", "activity", "activity", "delta", "completed"]
    assert [item[PROOF] for item in events if PROOF in item] == [EXPECTED]
    for value in (URL, "출력 표식", "new_tab", "goto_url"):
        assert value not in str(events) + caplog.text
    assert await run(runner) is None  # 접수 번호 재사용


@pytest.mark.parametrize("code", [
    "pass", f"print('{URL}')", f"if False: new_tab('{URL}')", f"new_tab(f'{URL}')",
    f"url = '{URL}'; new_tab(url)", f"other.new_tab('{URL}')", f"goto_url('{URL}'); click()",
    f"goto_url('{URL}'); wait_for_load(click())", f"new_tab('{URL}'); goto_url('{URL}')",
    "new_tab('http://example.com')", "goto_url('https://user@example.com')", "new_tab('https://[')",
    "new_tab(", "new_tab('https://example.com/\\q')",
])
@async_test
async def test_no_guess_from_output_context_or_answer(code):
    runner = turn(*navigation(code, result=dict(SUCCESS, output=URL)))
    runner.pool.frames[1]["payload"]["context"] = URL
    runner.pool.frames[-1]["payload"]["text"] = URL
    assert await run(runner) is None


@pytest.mark.parametrize("change", [
    {"is_error": True}, {"is_error": 0}, {"error": "failed"}, {"truncated": True},
    {"result": json.dumps(dict(SUCCESS, success=False))}, {"result": json.dumps(dict(SUCCESS, exit_code=1))},
    {"result": json.dumps(dict(SUCCESS, exit_code=False))}, {"result": json.dumps(dict(SUCCESS, truncated=True))},
    {"result": "truncated"}, {"result": '{"success":false,"success":true,"exit_code":0}'},
    {"tool_id": "other"}, {"name": "other"}, {"args": {"code": f"goto_url('{URL}')"}},
])
@async_test
async def test_only_matching_successful_completion(change):
    runner = turn(*navigation())
    runner.pool.frames[2]["payload"].update(change)
    assert await run(runner) is None


@pytest.mark.parametrize("change", [
    {"seq": 3}, {"seq": 8}, {"seq": False}, {"profile": "other"}, {"session_id": "other"},
    {"execution_generation": 2}, {"execution_generation": True}, {"replay_epoch": "old"},
    {"replayed": True}, {"submission_id": "other"}, {"admission_id": "other"},
])
@async_test
async def test_tool_must_belong_to_live_submission(change):
    runner = turn(*navigation())
    runner.pool.frames[1].update(change)
    assert await run(runner) is None


@pytest.mark.parametrize("scenario", ["cursor", "ref", "generation", "status", "error", "interrupted", "missing"])
@async_test
async def test_turn_identity_and_end(scenario):
    runner = turn(*navigation())
    pool = runner.pool
    if scenario == "cursor":
        pool.state.vault_cursor = False
    elif scenario == "ref":
        pool.receipt["ref"]["session_id"] = "other"
    elif scenario == "generation":
        pool.receipt["execution_generation"] = 2
    elif scenario == "status":
        pool.receipt["status"] = "done"
    elif scenario == "missing":
        pool.frames.pop(0)
    else:
        pool.frames[-1]["payload"]["status"] = scenario
    assert await run(runner) is None


@async_test
async def test_generation_change_during_consumer_pause():
    runner = turn(*navigation())
    stream = runner.run_turn(REQUEST)
    await anext(stream)
    runner.pool.state.set_generation(2)
    runner.pool.state.set_generation(1)
    async for item in stream:
        assert PROOF not in item


@async_test
async def test_generation_roundtrip_before_receipt_and_stale_authority():
    runner = turn(*navigation())
    pool = runner.pool
    rpc = pool.rpc

    async def delayed(*args):
        receipt = await rpc(*args)
        pool.state.set_generation(2)
        pool.state.set_generation(1)
        return receipt

    pool.rpc = delayed
    assert await run(runner) is None
    runner = turn(*navigation())
    runner.pool.receipt["authority_epoch"] = 1
    runner.pool.frames[2]["authority_epoch"] = 2
    assert await run(runner) is None


@async_test
async def test_last_unambiguous_navigation_after_input():
    login = dict(name="hejo_secure_input", tool_id="login", args={"mode": "keypad"})
    auth = [("tool.start", login), ("tool.complete", dict(login, is_error=False, result="{}"))]
    first, last = navigation()
    assert await run(turn(first, *auth, last)) is None
    assert await run(turn(first, last, *auth)) is None
    assert await run(turn(first, last, *auth, *navigation(call="after"))) == EXPECTED
    assert await run(turn(first, last, *navigation())) is None
    assert await run(turn(first, last, ("approval.request", {}))) is None
    assert await run(turn(first, last, ("session.info", {"execution_generation": 2}))) is None
    assert await run(turn(first, last, *navigation("click()", call="other"))) is None
    assert await run(turn(first, last, ("tool.start", login))) is None


@pytest.mark.parametrize("case", ["root", "child", "method", "target", "error", "unreachable", "fragment"])
@async_test
async def test_cdp_structured_current_main_frame_only(case):
    args = {"method": "Page.getFrameTree", "target_id": "page"}
    start = dict(tool_id="lookup", name="browser_cdp", args=args)
    frame = {"url": URL}
    result = dict(success=True, **args, result={"frameTree": {"frame": frame}})
    if case == "child":
        frame["parentId"] = "parent"
    elif case == "method":
        result["method"] = "Runtime.evaluate"
    elif case == "target":
        result["target_id"] = "other"
    elif case == "error":
        result["result"]["error"] = "failed"
    elif case == "unreachable":
        frame["unreachableUrl"] = URL
    elif case == "fragment":
        frame["urlFragment"] = "#fragment"
    done = dict(start, is_error=False, result=json.dumps(result))
    runner = turn(("tool.start", start), ("tool.complete", done))
    completed = [item async for item in runner.run_turn(REQUEST)][-1]
    assert completed["type"] == "completed"
    assert completed.get(PROOF) == (EXPECTED if case == "root" else None)
    assert completed.get("search_target_sha256") == (hashlib.sha256(b"page").hexdigest() if case == "root" else None)
