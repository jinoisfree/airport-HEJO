"""원 전달의 요청 방식과 직전 탭 증명으로 직접 입력 화면을 발급한다."""

import asyncio
import json
import secrets
from unittest.mock import Mock

import pytest

from fake_hermes import FakeHermes
from harness import async_test, make_env, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app.adapter import GatewayRunner
from hejo_app.head import browser_cdp, secure_browser_session, secure_input_ipc
from hejo_app.head.secure_input_tool import TAB_PROBE
from test_secure_browser_handoff import record_tabs
from test_secure_input_processes import _Pool


@pytest.mark.parametrize("message, mode, proof", [
    ("결제해", "keypad", True),
    ("결제해", "screen", True),
    ("결제해", "keypad", False),
    ("결제해", "screen", False),
    ("기존 문자 카드 사용", "text", False),
    ("기존 숫자판 카드 사용", "keypad", False),
    ("인증 대기", "wait", False),
    ("‘기존 숫자판 카드 사용’이라고 적혀 있어", "keypad", True),
    ("기존 문자 카드 사용", "keypad", True),
    ("기존 숫자판 카드 사용", "text", True),
])
@async_test
async def test_direct_input_hands_off_existing_tab(hermes_home, monkeypatch, caplog, message, mode, proof):
    forbidden = Mock(side_effect=AssertionError("새 브라우저 실행 또는 기존 카드 처리"))
    for name in ("focus_snapshot", "press_keypad", "insert_text"):
        monkeypatch.setattr(browser_cdp, name, forbidden)
    monkeypatch.setattr(secure_browser_session, "SecureBrowserRuntime", forbidden)
    endpoint = "http://127.0.0.1:9"
    resolve = Mock(return_value=endpoint)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", resolve)
    screens = record_tabs(monkeypatch)
    marker = "synthetic" + secrets.token_hex(8)
    binding = (secrets.token_hex(16), secrets.token_hex(16))
    fake, pool = FakeHermes.with_team(), _Pool()
    fake.secure_input_listener = None
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    async with make_env(hermes_home, fake=fake, keepalive_seconds=.05) as env:
        runner.secure_input_listener = fake.secure_input_listener
        service = env.runtime.service
        _, topic = await stage(env)
        async with env.stream() as stream:
            await send(env, topic, message, [HEAD])
            await wait_for(lambda: pool.session is not None)
            seq = 5
            # 다음 호출까지 살아 있어야 첫 완료 이벤트도 실제 방식으로 검증했다는 증거다.
            rounds = [(mode, "done"), ("screen", "cancelled")] if proof else [(mode, "failed")]
            for index, (requested, expected) in enumerate(rounds, 1):
                if proof:
                    probe = dict(name="browser_exec", tool_id=f"probe{seq}", args={"code": TAB_PROBE})
                    output = json.dumps(dict(success=True, exit_code=0, output="HEJO_TAB %s %s" % binding))
                    pool.event(seq, "tool.start", probe)
                    pool.event(seq + 1, "tool.complete", dict(probe, result=output, is_error=False))
                    seq += 2
                args = {"mode": requested, "label": "기존 숫자판 카드 사용"}
                tool = dict(name="hejo_secure_input", tool_id=f"auth{seq}", args=dict(args))
                pool.event(seq, "tool.start", tool)
                reply = asyncio.create_task(asyncio.to_thread(
                    secure_input_ipc.request, hermes_home, HEAD, pool.session, args))
                await wait_for(lambda: service.secure_inputs.list(topic) or reply.done())
                forbidden.assert_not_called()
                if not proof:
                    assert not service.secure_inputs.list(topic)
                    resolve.assert_not_called()
                    assert not screens
                    raw = await asyncio.wait_for(reply, 5)
                    assert json.loads(raw) == {"status": "failed"}
                    pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
                    seq += 2
                    break
                [card] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
                assert card["mode"] == "screen" and card["origin"] == "현재 탭"
                env.client.headers["X-Hejo-Control"] = f"{index:064x}"
                path = "/secure-inputs/" + card["id"]
                assert len(screens) == index - 1
                start = {"start": "https://example.com"}
                assert (await env.post(path + "/screen", start)).status_code == 400
                assert len(screens) == index - 1
                frame = await env.ok(await env.get(path + "/screen"))
                assert len(screens) == index and not screens[-1].closed
                assert screens[-1].connection == (endpoint, binding)
                assert frame["origin"] == "https://example.com"
                if expected == "done":
                    body = {"frame_id": frame["frame_id"], "text": marker}
                    assert await env.ok(await env.post(path + "/screen", body)) == {"applied": True}
                    assert screens[-1].calls == [body]
                    assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                else:
                    await env.ok(await env.post(path + "/cancel", {}))
                raw = await asyncio.wait_for(reply, 5)
                assert screens[-1].closed == 1
                assert json.loads(raw) == {"status": expected}
                assert tool["args"] == args
                pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
                seq += 2
            pool.event(seq, "message.complete", {"status": "complete", "text": "끝"})
            await env.idle()
            await stream.read_until(lambda s: "message.created" in s and ": keepalive" in s)
            forbidden.assert_not_called()
            for private in (marker, *binding):
                assert private not in stream.text + caplog.text
    for file in hermes_home.rglob("*"):
        if file.is_file():
            data = file.read_bytes()
            assert all(private.encode() not in data for private in (marker, *binding))
