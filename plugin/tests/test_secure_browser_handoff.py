"""등록된 게이트웨이 도구와 웹 UI 사이의 브라우저 인계를 IPC까지 검사한다."""

import asyncio
import json
import multiprocessing
import os
import secrets
from contextlib import asynccontextmanager

import pytest

from fake_hermes import FakeHermes
from finance_agent_util import RegisteredTools
from harness import async_test, make_env, messages, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app.adapter import GatewayRunner
from hejo_app.head import browser_cdp, secure_browser_session as sessions
from hejo_app.head.secure_input_tool import TAB_PROBE
from test_secure_browser_broker import Pipe
from test_secure_input_processes import _Pool
from test_secure_screen_api import Screen


class ExistingTab(Screen):
    def __init__(self, url, document, live):
        super().__init__()
        self.connection = (url, document)
        assert live()

    def close(self):
        super().close()
        self.on_closed()


def record_tabs(monkeypatch):
    screens = []

    def open_tab(*args, activation):
        assert not activation.is_set()
        screens.append(ExistingTab(*args))
        return screens[-1]

    monkeypatch.setattr(browser_cdp, "DirectTab", open_tab)
    return screens


def _gateway(folder, session, pipe):
    from hejo_app import runtime

    with pytest.MonkeyPatch.context() as patch, pipe:
        tools = RegisteredTools(folder, patch)
        try:
            registered = tools.context(HEAD).tools
            pipe.send("ready")
            while (command := pipe.recv()) is not None:
                name, args = command
                assert runtime._current is None
                result = registered[name]["handler"](args, session_id=session)
                assert runtime._current is None
                pipe.send((os.getpid(), result))
        finally:
            tools.close()


@asynccontextmanager
async def gateway(root):
    """헤드 전달이 먼저 브라우저 도구(`browser_exec`)를 한 번 시작·완료한 상태로 넘긴다. 일반 미리보기는 그 전달이 브라우저
    도구를 시작했을 때만 화면을 내준다(계약 6절 헤드 브라우저 미리보기). 엔진이 그 사건을 기록한 뒤에 넘긴다."""
    fake, pool = FakeHermes.with_team(), _Pool()
    fake.secure_input_listener = None
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    async with make_env(root, fake=fake) as env:
        runner.secure_input_listener = fake.secure_input_listener
        _, topic = await stage(env)
        await send(env, topic, "인증 준비", [HEAD])
        await wait_for(lambda: pool.session is not None)
        ctx = multiprocessing.get_context("spawn")
        client, server = ctx.Pipe()
        process = ctx.Process(target=_gateway, args=(root.parent, pool.session, server))
        process.start()
        server.close()
        # 도구 호출은 3초 안에 만나야 한다. 새 프로세스가 뜨는 시간이 그 안에 들지 않게 먼저 기다린다.
        await wait_for(client.poll, timeout=30)
        assert client.recv() == "ready"
        seq = 5
        use = dict(name="browser_exec", tool_id=f"browser{seq}", args={"code": "print(1)"})
        output = json.dumps(dict(success=True, exit_code=0, output="1\n"))
        pool.event(seq, "tool.start", use)
        pool.event(seq + 1, "tool.complete", dict(use, result=output, is_error=False))
        seq += 2
        [delivery] = [m["delivery_id"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
        await wait_for(lambda: env.runtime.service.head.mem.preview_browser_used(topic, delivery, HEAD))

        async def call(name, args, interact=None, *, binding=None):
            nonlocal seq
            if binding is not None:
                probe = dict(name="browser_exec", tool_id=f"probe{seq}", args={"code": TAB_PROBE})
                output = json.dumps(dict(success=True, exit_code=0, output="HEJO_TAB %s %s\n" % binding))
                pool.event(seq, "tool.start", probe)
                pool.event(seq + 1, "tool.complete", dict(probe, result=output, is_error=False))
                seq += 2
            tool = dict(name=name, tool_id=f"call{seq}", args=args)
            pool.event(seq, "tool.start", tool)
            client.send((name, args))
            if interact:
                await wait_for(lambda: env.runtime.service.secure_inputs.list(topic) or client.poll(), timeout=10)
                await interact(env, topic)
            await wait_for(client.poll, timeout=15)
            pid, raw = client.recv()
            assert pid == process.pid and pid != os.getpid()
            pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
            seq += 2
            return json.loads(raw)

        try:
            yield call, env, topic
            pool.event(seq, "message.complete", {"status": "complete", "text": "작업 재개"})
            await env.idle()
            client.send(None)
        finally:
            client.close()
            await asyncio.to_thread(process.join, 2)
            if process.is_alive():
                process.terminate()
                await asyncio.to_thread(process.join, 3)
        assert process.exitcode == 0


@async_test
async def test_gateway_hands_off_only_proven_document(tmp_path, monkeypatch):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    binding = (secrets.token_hex(16), secrets.token_hex(16))
    endpoint = "http://127.0.0.1:9"
    screens = record_tabs(monkeypatch)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)

    async def finish(env, topic):
        [item] = env.runtime.service.secure_inputs.list(topic)
        assert item["mode"] == "screen" and item["origin"] == "현재 탭"
        path = "/secure-inputs/" + item["id"]
        env.client.headers["X-Hejo-Control"] = "ab" * 32
        assert (await env.post(path, {"action": "done"})).status_code == 409
        frame = await env.ok(await env.get(path + "/screen"))
        assert frame["origin"] == "https://example.com"
        assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

    async with gateway(root) as (call, env, topic):
        args = {"mode": "screen", "label": "인증"}
        assert await call("hejo_secure_input", args, finish, binding=binding) == {"status": "done"}
        [screen] = screens
        assert screen.connection == (endpoint, binding)
        assert screen.closed == 1
        assert not env.runtime.service.secure_inputs.list(topic)
        # 직전 탭 증명은 이미 소모됐다.
        assert await call("hejo_secure_input", args) == {"status": "failed"}
        assert screens == [screen]
        assert not env.runtime.service.secure_inputs.list(topic)


@async_test
async def test_gateway_isolated_browser_cannot_replace_tab_proof(tmp_path, monkeypatch):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    pipe = Pipe()
    monkeypatch.setattr(sessions, "SecureBrowserRuntime", lambda executable: pipe)
    monkeypatch.setattr(sessions.secure_screen_launch, "browser_executable", lambda: "isolated")
    monkeypatch.setattr(sessions.secure_screen_launch, "public_addresses", lambda host: [])
    async with gateway(root) as (call, env, topic):
        opened = await call("hejo_browser", {"action": "open", "url": "https://example.com"})
        assert opened == {"status": "ok"}
        assert (await call("hejo_browser", {"action": "read"}))["text"] == "Next"
        args = {"mode": "screen", "label": "인증"}
        assert await call("hejo_secure_input", args) == {"status": "failed"}
        assert await call("hejo_browser", {"action": "read"}) == {"status": "failed"}
        assert not env.runtime.service.secure_inputs.list(topic)
    assert not pipe.alive
