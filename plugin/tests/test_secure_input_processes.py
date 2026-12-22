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


def _gateway(folder, session, args, pipe, ready):
    from hejo_app import runtime

    with pytest.MonkeyPatch.context() as patch, pipe:
        # 같은 전달에서 도구를 다시 부르면(연속 인증) 같은 Hermes 루트로 새 게이트웨이를 띄운다. 헤드(default)는
        # 루트 홈을 쓰므로 앞 호출이 남긴 빈 profiles 폴더만 치운다.
        leftover = folder / "hermes_root" / "profiles"
        if leftover.is_dir() and not any(leftover.iterdir()):
            leftover.rmdir()
        tools = RegisteredTools(folder, patch)
        try:
            handler = tools.context(HEAD).tools["hejo_secure_input"]["handler"]
            assert runtime._current is None
            ready.set()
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
        self.admission = params["submission_id"]
        self.event(4, "message.start", {})
        return dict(admission_id=self.admission, status="queued", ref=dict(session_id=self.session))

    def event(self, seq, kind, payload):
        self.sink(dict(type=kind, payload=payload, replay_epoch="epoch", seq=seq, session_id=self.session,
                       execution_generation=1, admission_id=self.admission))


_DYING = ("sample-profile", "sample-session")


def _dying_web_ui(root, args, started, ready):
    """웹 UI 프로세스 대역: 실제 중계(serve)와 실제 카드 저장소로 카드를 띄우고 기다린다. 브라우저 입력은 파일로 기록한다."""
    import asyncio as aio
    from pathlib import Path

    from hejo_app.head import browser_cdp as cdp, secure_input_ipc as ipc
    from hejo_app.head.secure_input import SecureInputs

    async def record(*_args, **_kwargs):
        (Path(root) / "browser-input").write_text("called")
        return "entered"

    cdp.insert_text = cdp.press_keypad = record
    store = SecureInputs(poll_seconds=0.05, changed=lambda watch: False)

    def perform(connected):
        if args["mode"] == "wait":
            card = store.create(profile=_DYING[0], session=_DYING[1], topic_id="topic", mode="wait", label="승인",
                                watch=object(), origin="https://example.com", live=connected)
        else:
            focus = cdp.Focus("http://127.0.0.1:9", "page", "ws://127.0.0.1:9/target", "https://example.com", 7)
            card = store.create(profile=_DYING[0], session=_DYING[1], topic_id="topic", mode=args["mode"],
                                label="인증", focus=focus, live=connected)
        ready.set()
        return json.dumps(store.wait(card))

    aio.set_event_loop(None)
    started.set()
    ipc.serve(Path(root), *_DYING, args, lambda: True, perform)


@pytest.mark.parametrize("args", [{"mode": "text", "label": "인증"}, {"mode": "wait", "label": "승인", "show": "#qr"}])
def test_web_ui_dying_while_waiting_leaves_tool_unconfirmed(tmp_path, args):
    """AC-UA-25: 대기 중 웹 UI 프로세스가 죽으면 도구는 unconfirmed를 받고, 브라우저 입력은 0회이며, 새 프로세스의 목록에 카드가 없다."""
    import signal
    import threading

    from hejo_app.head import secure_input_ipc as ipc
    from hejo_app.head.secure_input import SecureInputs

    root = tmp_path / "web_root"
    root.mkdir(mode=0o700)
    ctx = multiprocessing.get_context("spawn")
    started, ready = ctx.Event(), ctx.Event()
    web = ctx.Process(target=_dying_web_ui, args=(str(root), args, started, ready))
    web.start()
    box = {}
    tool = threading.Thread(target=lambda: box.setdefault("reply", ipc.request(root, *_DYING, args)), daemon=True)
    try:
        assert started.wait(30)  # 프로세스가 뜨는 시간은 도구가 연결을 기다리는 3초에 넣지 않는다.
        tool.start()
        assert ready.wait(20), "카드가 만들어지지 않았다"
        os.kill(web.pid, signal.SIGKILL)
        web.join(5)
        tool.join(10)
        assert not tool.is_alive()
        assert json.loads(box["reply"]) == {"status": "unconfirmed"}
    finally:
        if web.is_alive():
            web.kill()
            web.join(5)
    assert not (root / "browser-input").exists()
    assert SecureInputs().list("topic") == []  # 카드는 죽은 프로세스의 메모리에만 있었다


@pytest.mark.parametrize("mode, outcome", [
    ("text", "entered"), ("keypad", "cancelled"), ("text", "lost"), ("text", "unconfirmed"),
    ("keypad", "unconfirmed"), ("text", "rejected"), ("text", "stale"), ("keypad", "stale"),
])
@async_test
async def test_registered_tool_without_web_runtime(tmp_path, monkeypatch, caplog, mode, outcome):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    marker = "synthetic" + secrets.token_hex(8) if mode == "text" else f"{secrets.randbelow(10**12):012d}"
    binding = (secrets.token_hex(16).upper(), secrets.token_hex(16).upper())
    probe = dict(name="browser_exec", tool_id="work-tab", args={
        "code": 'f = cdp("Page.getFrameTree")["frameTree"]["frame"]\nprint("HEJO_TAB", f["id"], f["loaderId"])',
    })
    proof = json.dumps(dict(success=True, exit_code=0, output=f"HEJO_TAB {binding[0]} {binding[1]}\n"))
    url = "http://127.0.0.1:9"
    focus = browser_cdp.Focus(url, "page", "ws://127.0.0.1:9/target", "https://example.com",
                              7 if mode == "text" else None)
    capture = AsyncMock(return_value=focus)
    insert = AsyncMock(return_value=outcome)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: url)
    monkeypatch.setattr(browser_cdp, "focus_snapshot", capture)
    monkeypatch.setattr(browser_cdp, "insert_text" if mode == "text" else "press_keypad", insert)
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
            await send(env, topic, "기존 문자 카드 사용" if mode == "text" else "기존 숫자판 카드 사용", [HEAD])
            await wait_for(lambda: pool.session is not None)
            pool.event(5, "tool.start", dict(probe, context="private-probe"))
            pool.event(6, "tool.complete", dict(probe, result=proof, is_error=False))
            ctx = multiprocessing.get_context("spawn")
            rx, tx = ctx.Pipe(duplex=False)
            ready = ctx.Event()
            child = ctx.Process(target=_gateway, args=(tmp_path, pool.session, args, tx, ready))
            child.start()
            tx.close()
            try:
                # 프로세스가 뜨는 시간은 웹이 도구를 기다리는 3초에 넣지 않는다.
                await wait_for(ready.is_set, timeout=30)
                pool.event(7, "tool.start", dict(tool, context="private-context"))
                store = env.runtime.service.secure_inputs
                await wait_for(lambda: store.list(topic) or rx.poll(), timeout=9)
                [card] = (await env.ok(await env.get(listing)))["items"]
                assert card["origin"] == focus.origin and card["mode"] == mode
                assert capture.await_args.kwargs["element"] is (mode == "text")
                assert capture.await_args.kwargs["binding"] == binding
                assert (await env.ok(await env.get("/topics/other/secure-inputs")))["items"] == []
                path = "/secure-inputs/" + card["id"]
                if outcome in ("entered", "unconfirmed", "rejected", "stale"):
                    if mode == "keypad" and outcome == "stale":
                        # 가시성 검사 중에도 카드가 목록에 다시 뜨거나 재전송되지 않아야 한다.
                        checking, release = asyncio.Event(), asyncio.Event()

                        async def covered(*args, live):
                            checking.set()
                            await release.wait()
                            return browser_cdp.STALE if live() else browser_cdp.UNCONFIRMED

                        insert.side_effect = covered
                        async with asyncio.timeout(5), asyncio.TaskGroup() as tasks:
                            first = tasks.create_task(env.post(path, {"value": marker}))
                            try:
                                await asyncio.wait_for(checking.wait(), 2)
                                assert (await env.ok(await env.get(listing)))["items"] == []
                                assert (await env.post(path, {"value": marker})).status_code == 404
                                assert (await env.post(path + "/cancel", {})).status_code == 404
                                assert not rx.poll()
                            finally:
                                release.set()
                        response = first.result()
                    else:
                        response = await env.post(path, {"value": marker})
                    result = response.json()
                    if outcome == "entered":
                        assert response.status_code == 200 and result == {"state": "entered"}
                    else:
                        assert response.status_code == 409
                        assert result["error"]["code"] == "secure_input_" + outcome
                    assert (await env.post(path, {"value": marker})).status_code == 404
                    insert.assert_awaited_once()
                    assert insert.await_args.args == (focus, marker)
                elif outcome == "cancelled":
                    result = await env.ok(await env.post(path + "/cancel", {}))
                    insert.assert_not_called()
                else:
                    pool.state.set_generation(2)
                    response = await env.post(path, {"value": marker})
                    assert response.status_code == 404
                    result = response.json()
                    insert.assert_not_called()
                await wait_for(rx.poll, timeout=6)
                pid, raw = rx.recv()
                assert pid != os.getpid()
                reply = json.loads(raw)
                # 세대 변경으로 권한을 잃은 대기 카드는 입력 없이 닫혔다. 미입력이 확정된 결과는 권한·연결 상태와 무관하게
                # 그대로 도구에 간다(계약 6절, AC-UA-11). 입력이 시작된 뒤의 유실만 unconfirmed다.
                expected = {"status": {"lost": "failed", "rejected": "failed", "stale": "failed"}.get(outcome, outcome)}
                if outcome == "entered":
                    expected["length"] = len(marker)
                assert reply == expected
                assert (await env.ok(await env.get(listing)))["items"] == []
                pool.event(8, "tool.complete", dict(tool, result=raw, is_error=False))
                pool.event(9, "message.complete", {"status": "complete", "text": "완료"})
                await env.idle()
                await stream.read_until(lambda s: "message.created" in s and ": keepalive" in s)
                for private in (marker, *binding, "private-probe", "private-context"):
                    assert private not in repr((card, result, reply, stream.text, caplog.text))
            finally:
                rx.close()
                await asyncio.to_thread(child.join, 2)
                if child.is_alive():
                    child.terminate()
                    await asyncio.to_thread(child.join, 3)
            assert child.exitcode == 0
    for file in root.rglob("*"):
        if file.is_file():
            data = file.read_bytes()
            assert all(private.encode() not in data for private in (marker, *binding))
    assert not any(file.is_socket() for file in root.rglob("*"))
