"""웹 UI와 런타임이 없는 등록 도구를 분리한 보안 입력 통합 시험."""
import asyncio
import json
import multiprocessing
import os
import secrets
from unittest.mock import AsyncMock

import pytest

from fake_hermes import FakeHermes
from finance_agent_util import RegisteredTools
from harness import async_test, make_env, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app.adapter import GatewayRunner
from hejo_app.head import browser_cdp
from hejo_app.hermes_gateway import SessionState


def _gateway(folder, session, args, pipe):
    from hejo_app import runtime

    with pytest.MonkeyPatch.context() as patch, pipe:
        tools = RegisteredTools(folder, patch)
        try:
            handler = tools.context(HEAD).tools["hejo_secure_input"]["handler"]
            assert runtime._current is None
            result = handler(args, session_id=session)
            assert runtime._current is None
            pipe.send((os.getpid(), result))
        finally:
            tools.close()


class _Pool:
    """공개 구독으로 들어온 호출은 도구가 결과를 돌려줄 때까지 열린다."""
    session = None

    async def wait(self, task):
        return await task

    async def subscribe(self, profile, stored, sink):
        self.sink = sink
        self.state = SessionState(stored, replay_epoch="epoch", last_seq=3, generation=1,
                                  subscribed=True, vault_cursor=True)
        return self.state, None

    async def unsubscribe(self, *args):
        pass

    async def rpc(self, profile, method, params):
        assert method == "prompt.submit"
        self.session = params["session_id"]
        self.event(4, "message.start", {})
        return dict(admission_id="current", status="queued", ref=dict(session_id=self.session))

    def event(self, seq, kind, payload):
        self.sink(dict(type=kind, payload=payload, replay_epoch="epoch", seq=seq, session_id=self.session,
                       execution_generation=1, admission_id="current"))


@pytest.mark.parametrize("mode, outcome", [("text", "entered"), ("keypad", "cancelled"), ("text", "lost")])
@async_test
async def test_registered_tool_without_web_runtime(tmp_path, monkeypatch, caplog, mode, outcome):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    marker = "synthetic" + secrets.token_hex(8)
    url = "http://127.0.0.1:9"
    focus = browser_cdp.Focus(url, "page", "ws://127.0.0.1:9/target", "https://example.com",
                              7 if mode == "text" else None)
    capture = AsyncMock(return_value=focus)
    insert = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: url)
    monkeypatch.setattr(browser_cdp, "focus_snapshot", capture)
    monkeypatch.setattr(browser_cdp, "insert_text", insert)
    fake = FakeHermes.with_team()
    fake.secure_input_listener = None
    pool = _Pool()
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    async with make_env(root, fake=fake, keepalive_seconds=.05) as env:
        runner.secure_input_listener = fake.secure_input_listener
        _, topic = await stage(env)
        listing = f"/topics/{topic}/secure-inputs"
        args = {"mode": mode, "label": "인증"}
        tool = dict(name="hejo_secure_input", tool_id="call", args=args)
        async with env.stream() as stream:
            await send(env, topic, "시험", [HEAD])
            await wait_for(lambda: pool.session is not None)
            pool.event(5, "tool.start", dict(tool, context="private-context"))
            ctx = multiprocessing.get_context("spawn")
            rx, tx = ctx.Pipe(duplex=False)
            child = ctx.Process(target=_gateway, args=(tmp_path, pool.session, args, tx))
            child.start()
            tx.close()
            try:
                store = env.runtime.service.secure_inputs
                await wait_for(lambda: store.list(topic) or rx.poll(), timeout=9)
                [card] = (await env.ok(await env.get(listing)))["items"]
                assert card["origin"] == focus.origin and card["mode"] == mode
                assert capture.await_args.kwargs["element"] is (mode == "text")
                assert (await env.ok(await env.get("/topics/other/secure-inputs")))["items"] == []
                path = "/secure-inputs/" + card["id"]
                if outcome == "entered":
                    result = await env.ok(await env.post(path, {"value": marker}))
                    insert.assert_awaited_once_with(focus, marker)
                elif outcome == "cancelled":
                    result = await env.ok(await env.post(path + "/cancel", {}))
                else:
                    pool.state.set_generation(2)
                    assert (await env.post(path, {"value": marker})).status_code == 404
                    result = {"state": "failed"}
                if outcome != "entered":
                    insert.assert_not_called()
                await wait_for(rx.poll, timeout=6)
                pid, raw = rx.recv()
                assert pid != os.getpid()
                reply = json.loads(raw)
                expected = {"status": result["state"]}
                if outcome == "entered":
                    expected["length"] = len(marker)
                assert reply == expected
                assert (await env.ok(await env.get(listing)))["items"] == []
                pool.event(6, "tool.complete", dict(tool, result=reply, is_error=False))
                pool.event(7, "message.complete", {"status": "complete", "text": "완료"})
                await env.idle()
                await stream.read_until(lambda s: "message.created" in s and ": keepalive" in s)
                assert marker not in repr((card, result, reply, stream.text, caplog.text))
                assert "private-context" not in stream.text
            finally:
                rx.close()
                await asyncio.to_thread(child.join, 2)
                if child.is_alive():
                    child.terminate()
                    await asyncio.to_thread(child.join, 3)
            assert child.exitcode == 0
    assert all(marker.encode() not in file.read_bytes() for file in root.rglob("*") if file.is_file())
    assert not any(file.is_socket() for file in root.rglob("*"))
