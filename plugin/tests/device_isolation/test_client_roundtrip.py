"""Exercise real Swift client, webview, ASGI routes and registered tool via loopback."""

import asyncio
import json
import os
from pathlib import Path
import secrets
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import MOUNT_PREFIX, async_test, make_env, new_topic
from .test_windows import pages


@pytest.mark.skipif(not os.getenv("HEJO_TEST_WINDOW"), reason="opt-in Mac integration")
@pytest.mark.parametrize("package,scenario", [
    ("HejoCore", "liveWindowRoundTrip"),
    ("HejoApp", "liveAppWindowRoundTrip"),
])
@async_test
async def test_live_client_and_registered_tool(hermes_home, finance_tools, monkeypatch, package, scenario):
    loop = asyncio.get_running_loop()
    cookie = "test=" + secrets.token_hex(32)
    gate = Gate()
    signals = asyncio.Queue()
    frames = []
    with pages() as url:
        monkeypatch.setenv("HEJO_WINDOW_EXECUTABLE", str(Path(os.environ["HEJO_TEST_WINDOW"]).resolve(strict=True)))
        monkeypatch.setenv("HEJO_WINDOW_TARGETS", json.dumps({"first": url + "/first"}))
        async with make_env(hermes_home) as env:
            handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
            _, topic = await new_topic(env)
            route = f"{MOUNT_PREFIX}/topics/{topic}/messages"
            env.fake.script("mira", Wait(gate), Complete(text="done"))

            class Bridge(BaseHTTPRequestHandler):
                def log_message(self, *args):
                    pass

                def do_POST(self):
                    if self.headers.get("Cookie") != cookie or self.path not in (route, MOUNT_PREFIX + "/device"):
                        self.send_error(403)
                        return
                    body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                    result = asyncio.run_coroutine_threadsafe(env.post(self.path, body), loop).result(10)
                    if self.path.endswith("/device"):
                        assert "no-store" in result.headers["cache-control"]
                    self.send_response(result.status_code)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Content-Length", str(len(result.content)))
                    self.end_headers()
                    self.wfile.write(result.content)
                    if result.is_success:
                        if self.path == route:
                            loop.call_soon_threadsafe(signals.put_nowait, "sent")
                        if body.get("action") == "frame" and result.json().get("frame"):
                            frames.append(result.json()["frame"]["jpeg"][:192].encode())
                        if body.get("action") == "unsubscribe":
                            loop.call_soon_threadsafe(signals.put_nowait, "unsubscribed")

            async def drive():
                assert await signals.get() == "sent"
                while not env.fake.calls_of("run_turn"):
                    await asyncio.sleep(0.01)
                sid = env.fake.calls_of("run_turn")[-1]["session"]
                for op, fields in [("observe", {}), ("type", {"element": "field", "text": "synthetic"}),
                                   ("click", {"element": "apply"})]:
                    raw = await asyncio.to_thread(handler, {"op": op, "payload": {"app": "first", **fields}},
                                                  session_id=sid)
                    assert json.loads(raw).get("ok"), (op, json.loads(raw).get("error"))
                    assert "jpeg" not in raw
                    assert await signals.get() == "unsubscribed"

            server = ThreadingHTTPServer(("127.0.0.1", 0), Bridge)
            worker = threading.Thread(target=server.serve_forever, daemon=True)
            worker.start()
            target = Path(__file__).resolve().parents[3] / "apps/macos" / package
            proc = None
            driver = asyncio.create_task(drive())
            try:
                proc = await asyncio.create_subprocess_exec(
                    "swift", "test", "--package-path", str(target), "--skip-build", "--filter", scenario,
                    env=dict(os.environ, HEJO_TEST_WINDOW_PORT=str(server.server_port), HEJO_TEST_WINDOW_TOPIC=topic,
                             HEJO_TEST_WINDOW_COOKIE=cookie), stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.STDOUT)
                async with asyncio.timeout(55):
                    log, _ = await proc.communicate()
                    if driver.done():
                        await driver
                    assert proc.returncode == 0 and scenario.encode() in log, log[-1200:]
                    await driver
                assert len(frames) >= 3
                for file in hermes_home.rglob("*"):
                    if file.is_file():
                        assert all(marker not in file.read_bytes() for marker in frames)
            finally:
                gate.open()
                driver.cancel()
                await asyncio.gather(driver, return_exceptions=True)
                if proc and proc.returncode is None:
                    proc.kill()
                    await proc.wait()
                await asyncio.to_thread(server.shutdown)
                server.server_close()
                worker.join()
            await env.idle()
