"""HJ019: 공유 탭 증명 유무와 무관하게 잘못 요청한 직접 입력은 새 격리 창에서 끝난다."""

import asyncio
import json
import secrets
from unittest.mock import Mock

import pytest

from fake_hermes import FakeHermes
from harness import async_test, make_env, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app.adapter import GatewayRunner
from hejo_app.head import browser_cdp, secure_browser_runtime, secure_input_ipc, secure_screen, secure_screen_launch
from hejo_app.head.secure_input_tool import TAB_PROBE
from test_secure_browser_broker import Pipe
from test_secure_input_processes import _Pool
from test_secure_screen_api import Screen


@pytest.mark.parametrize("message, mode, proof", [
    ("결제해", "keypad", True),
    ("결제해", "screen", True),
    ("결제해", "keypad", False),
    ("‘기존 숫자판 카드 사용’이라고 적혀 있어", "keypad", True),
    ("기존 문자 카드 사용", "keypad", True),
    ("기존 숫자판 카드 사용", "text", True),
])
@async_test
async def test_direct_input_defaults_to_fresh_screen(hermes_home, monkeypatch, caplog, message, mode, proof):
    shared = Mock(side_effect=AssertionError("공유 브라우저 접근"))
    for name in ("cdp_url_for", "focus_snapshot", "press_keypad", "insert_text"):
        monkeypatch.setattr(browser_cdp, name, shared)
    pipe, screen = Pipe(), Screen()
    monkeypatch.setattr(secure_screen_launch, "public_addresses", lambda host: [])
    monkeypatch.setattr(secure_screen_launch, "browser_executable", lambda: "isolated")
    monkeypatch.setattr(secure_browser_runtime, "SecureBrowserRuntime", lambda executable: pipe)
    monkeypatch.setattr(secure_screen, "SecureScreen", lambda broker, binding, live: screen)
    marker = "synthetic" + secrets.token_hex(8)
    binding = (secrets.token_hex(16), secrets.token_hex(16))
    fake, pool = FakeHermes.with_team(), _Pool()
    fake.secure_input_listener = None
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    async with make_env(hermes_home, fake=fake, keepalive_seconds=.05) as env:
        runner.secure_input_listener = fake.secure_input_listener
        service = env.runtime.service
        monkeypatch.setattr(service.secure_screens, "claim", shared)
        _, topic = await stage(env)
        async with env.stream() as stream:
            await send(env, topic, message, [HEAD])
            await wait_for(lambda: pool.session is not None)
            seq = 5
            if proof:
                probe = dict(name="browser_exec", tool_id="probe", args={"code": TAB_PROBE})
                output = json.dumps(dict(success=True, exit_code=0, output="HEJO_TAB %s %s" % binding))
                pool.event(seq, "tool.start", probe)
                pool.event(seq + 1, "tool.complete", dict(probe, result=output, is_error=False))
                seq += 2
            # 다음 호출까지 살아 있어야 첫 완료 이벤트도 실제 방식으로 검증했다는 증거다.
            for requested, expected in [(mode, "done"), ("screen", "cancelled")]:
                args = {"mode": requested, "label": "기존 숫자판 카드 사용"}
                tool = dict(name="hejo_secure_input", tool_id=f"auth{seq}", args=dict(args))
                pool.event(seq, "tool.start", tool)
                reply = asyncio.create_task(asyncio.to_thread(
                    secure_input_ipc.request, hermes_home, HEAD, pool.session, args))
                await wait_for(lambda: service.secure_inputs.list(topic) or reply.done())
                shared.assert_not_called()
                [card] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
                assert card["mode"] == "screen" and card["origin"] == "격리 창"
                path = "/secure-inputs/" + card["id"]
                assert await env.ok(await env.get(path + "/screen")) == {"state": "start"}
                if expected == "done":
                    assert not pipe.calls
                    start = {"start": "https://example.com"}
                    assert await env.ok(await env.post(path + "/screen", start)) == {"applied": True}
                    frame = await env.ok(await env.get(path + "/screen"))
                    body = {"frame_id": frame["frame_id"], "text": marker}
                    assert await env.ok(await env.post(path + "/screen", body)) == {"applied": True}
                    assert screen.calls == [body]
                    assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                    assert screen.closed == 1 and not pipe.alive
                else:
                    await env.ok(await env.post(path + "/cancel", {}))
                raw = await asyncio.wait_for(reply, 5)
                assert json.loads(raw) == {"status": expected}
                assert tool["args"] == args
                pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
                seq += 2
            pool.event(seq, "message.complete", {"status": "complete", "text": "끝"})
            await env.idle()
            await stream.read_until(lambda s: "message.created" in s and ": keepalive" in s)
            shared.assert_not_called()
            for private in (marker, *binding):
                assert private not in stream.text + caplog.text
    for file in hermes_home.rglob("*"):
        if file.is_file():
            data = file.read_bytes()
            assert all(private.encode() not in data for private in (marker, *binding))
