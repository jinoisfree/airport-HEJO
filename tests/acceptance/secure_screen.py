"""실제 pipe 브라우저와 웹 UI 라우터를 연결한다. Hermes 모델과 세션은 시험 대역이다."""

import asyncio
from contextlib import nullcontext
import json
import os
import multiprocessing
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest.mock import Mock

import pytest
from websockets.sync.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

from fake_hermes import FakeHermes
from harness import async_test, make_env, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app.adapter import GatewayRunner
from hejo_app.head.secure_input_tool import TAB_PROBE
from hejo_app.head.secure_screen_protocol import SecureScreens, _TabProbe
from test_secure_input_processes import _Pool, _gateway


def test_only_one_live_delivery_can_take_the_browser():
    screens = SecureScreens()
    identity = ("profile", "session", "delivery")
    broker = Mock()
    broker.acquire.side_effect = PermissionError
    with screens._provision(*identity, broker):
        for key in (("other", "session", "delivery"), ("profile", "other", "delivery"),
                    ("profile", "session", "other")):
            with pytest.raises(PermissionError):
                screens.claim(*key, ("tab", "doc"), lambda: True)
        with pytest.raises(PermissionError):
            screens.claim(*identity, ("tab", "doc"), lambda: False)
        with pytest.raises(PermissionError), screens._provision(*identity, Mock()):
            pytest.fail("중복 등록")
        broker.acquire.assert_not_called()
        for _ in range(2):
            with pytest.raises(PermissionError):
                screens.claim(*identity, ("tab", "doc"), lambda: True)
        broker.acquire.assert_not_called()  # 탭 확인 경로 없는 전달
        screens.shutdown()
        assert broker.shutdown.called
    with pytest.raises(PermissionError), screens._provision(*identity, Mock()):
        pytest.fail("종료한 저장소 재사용")


@pytest.mark.parametrize("method", ["Runtime.evaluate", "Page.captureScreenshot", "Input.insertText"])
def test_tab_channel_never_forwards_browser_commands(method):
    client = Mock()
    probe = _TabProbe(client, ("target", "document"))
    try:
        with pytest.raises(InvalidStatus):
            connect(probe.endpoint + "x", proxy=None, open_timeout=2)
        with connect(probe.endpoint, proxy=None, open_timeout=2) as channel:
            channel.send(json.dumps({"id": 1, "method": method}))
            with pytest.raises(ConnectionClosed):
                channel.recv(timeout=2)
        assert not probe.confirmed
        client.binding.assert_not_called()
        with pytest.raises(InvalidStatus):
            connect(probe.endpoint, proxy=None, open_timeout=2)
    finally:
        probe.close()


@pytest.mark.parametrize("direct,requested", [(True, "screen"), (False, "screen"), (True, "keypad"), (True, "text")])
@async_test
async def test_exclusive_handoff(tmp_path, monkeypatch, direct, requested):
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    hits = []

    class Page(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"""<button style="position:fixed;inset:0;width:100%;height:100%"
                onclick="fetch('/hit',{method:'POST'})">continue</button>""")

        def do_POST(self):
            hits.append(self.path)
            self.send_response(204)
            self.end_headers()

    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as httpd:
        origin = f"http://127.0.0.1:{httpd.server_port}"
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            fake = FakeHermes.with_team()
            fake.secure_input_listener = None
            pool = _Pool()
            runner = GatewayRunner(pool)
            fake.run_turn = runner.run_turn
            async with make_env(root, fake=fake) as env:
                runner.secure_input_listener = fake.secure_input_listener
                _, topic = await stage(env)
                sent = await send(env, topic, "결제해" if requested != "screen" else "인증 준비", [HEAD])
                delivery = sent["deliveries"][0]["id"]
                await wait_for(lambda: pool.session is not None)
                session = pool.session
                svc = env.runtime.service
                args = {"mode": requested, "label": "인증"}
                if direct:
                    # 운영 도구와 웹 UI 사이에 탭 증명이나 별도 브라우저 등록이 없다.
                    # 시험용 사이트와 실행 파일만 로컬 대역으로 바꾼다.
                    from hejo_app.head import secure_screen_launch as launch
                    monkeypatch.setattr(launch, "browser_executable", lambda: os.environ["HEJO_TEST_BROWSER"])
                    monkeypatch.setattr(launch, "validate_public_origin", lambda address: origin)
                    original = svc.secure_screens._launch

                    def local(*args, **kwargs):
                        assert kwargs["url"] == origin
                        return original(*args, **dict(kwargs, test_origin=origin))

                    monkeypatch.setattr(svc.secure_screens, "_launch", local)
                context = nullcontext() if direct else svc.secure_screens.work_tab(
                    HEAD, session, delivery, executable=os.environ["HEJO_TEST_BROWSER"],
                    url=origin, test_origin=origin,
                )
                with context as endpoint:
                    seq = 5
                    if endpoint:
                        with connect(endpoint, proxy=None, open_timeout=3) as channel:
                            channel.send(json.dumps({"id": 1, "method": "Page.getFrameTree", "params": {}}))
                            answer = json.loads(channel.recv(timeout=3))
                            frame = answer["result"]["frameTree"]["frame"]
                            assert set(frame) == {"id", "loaderId"}
                            binding = frame["id"], frame["loaderId"]
                        # 공개 게이트웨이의 이벤트만 대체한다. 등록된 도구는 별도 프로세스에서 호출한다.
                        probe = dict(name="browser_exec", tool_id="probe", args={"code": TAB_PROBE})
                        proof = json.dumps(dict(success=True, exit_code=0, output="HEJO_TAB %s %s" % binding))
                        pool.event(5, "tool.start", probe)
                        pool.event(6, "tool.complete", dict(probe, result=proof, is_error=False))
                        seq += 2
                    tool = dict(name="hejo_secure_input", tool_id="screen", args=args)
                    pool.event(seq, "tool.start", tool)
                    ctx = multiprocessing.get_context("spawn")
                    rx, tx = ctx.Pipe(duplex=False)
                    process = ctx.Process(target=_gateway, args=(tmp_path, session, args, tx))
                    process.start()
                    tx.close()
                    try:
                        await wait_for(lambda: svc.secure_inputs.list(topic) or rx.poll(), timeout=10)
                        [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
                        path = "/secure-inputs/" + item["id"]
                        assert item["mode"] == "screen"
                        if direct:
                            assert item["origin"] == "격리 창"
                            assert await env.ok(await env.get(path + "/screen")) == {"state": "start"}
                            start = {"start": "https://example.com"}
                            assert await env.ok(await env.post(path + "/screen", start)) == {"applied": True}
                            assert (await env.post(path + "/screen", start)).status_code == 409
                        else:
                            assert item["origin"] == origin
                            with pytest.raises(ConnectionRefusedError):
                                connect(endpoint, proxy=None, open_timeout=2)
                        response = await env.get(path + "/screen")
                        assert response.headers["cache-control"] == "no-store"
                        frame = await env.ok(response)
                        assert set(frame) == {"png", "width", "height", "frame_id", "origin"}
                        assert frame["origin"] == origin
                        click = dict(frame_id=frame["frame_id"], x=0.5, y=0.5)
                        sent = await env.post(path + "/screen", click)
                        assert await env.ok(sent) == {"applied": True}
                        assert (await env.post(path + "/screen", click)).status_code == 409
                        async with asyncio.timeout(3):
                            while not hits:
                                await asyncio.sleep(0.01)
                        assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                        await wait_for(rx.poll, timeout=6)
                        pid, raw = rx.recv()
                        assert pid != os.getpid() and json.loads(raw) == {"status": "done"}
                        pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
                        pool.event(seq + 2, "message.complete", {"status": "complete", "text": "작업 재개"})
                        await env.idle()
                        assert (await env.get(path + "/screen")).status_code == 404
                        if endpoint:
                            with pytest.raises(ConnectionRefusedError):
                                connect(endpoint, proxy=None, open_timeout=2)
                        assert hits == ["/hit"]
                    finally:
                        rx.close()
                        await asyncio.to_thread(process.join, 2)
                        if process.is_alive():
                            process.terminate()
                            await asyncio.to_thread(process.join, 3)
                    assert process.exitcode == 0
        finally:
            httpd.shutdown()
            thread.join()
