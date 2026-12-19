"""CDP 화면 읽기. 실제 브라우저 대신 시험 안에서 루프백 임의 포트로 띄운 가짜 CDP 서버(HTTP 목록 + WebSocket)만 쓴다."""

from __future__ import annotations

import asyncio
import base64
import builtins
import json
import os
import sys
import types
from contextlib import asynccontextmanager
from http import HTTPStatus

import pytest
from websockets.asyncio.server import serve

from harness import async_test
from hejo_app.head import browser_cdp

JPEG = b"\xff\xd8\xff" + b"small" + b"\xff\xd9"
BIG = b"\xff\xd8\xff" + b"x" * (browser_cdp.MAX_FRAME_BYTES + 1) + b"\xff\xd9"


class FakeCdp:
    """`/json/list`과 `Page.captureScreenshot`만 흉내 낸다. `frames`는 호출 순서대로 돌려줄 JPEG."""

    def __init__(self, frames=(JPEG,), *, targets=None, ws_host=None, delay=0.0):
        self.frames = list(frames)
        self.targets = targets
        self.ws_host = ws_host
        self.delay = delay
        self.calls: list[dict] = []
        self.lists = 0
        self.port = 0

    def _targets(self):
        if self.targets is not None:
            return self.targets
        ws = f"ws://{self.ws_host or '127.0.0.1'}:{self.port}/devtools/page/P1"
        return [
            {"id": "W", "type": "service_worker", "url": "https://example.com/sw.js", "webSocketDebuggerUrl": ws + "W"},
            {"id": "N", "type": "page", "url": "chrome://newtab/", "webSocketDebuggerUrl": ws + "N"},
            {"id": "P1", "type": "page", "url": "https://example.com/", "webSocketDebuggerUrl": ws},
            {"id": "P2", "type": "page", "url": "http://localhost/other", "webSocketDebuggerUrl": ws + "2"},
        ]

    def process_request(self, connection, request):
        if request.path == "/json/list":
            self.lists += 1
            response = connection.respond(HTTPStatus.OK, json.dumps(self._targets()))
            return response
        if request.path != "/devtools/page/P1":
            return connection.respond(HTTPStatus.NOT_FOUND, "")
        return None

    async def handle(self, ws):
        async for raw in ws:
            message = json.loads(raw)
            self.calls.append(message)
            if self.delay:
                await asyncio.sleep(self.delay)
            await ws.send(json.dumps({"method": "Page.frameNavigated", "params": {}}))  # 응답 앞의 이벤트는 건너뛴다
            frame = self.frames.pop(0) if self.frames else JPEG
            await ws.send(json.dumps({"id": message["id"], "result": {"data": base64.b64encode(frame).decode()}}))

    @asynccontextmanager
    async def running(self):
        async with serve(self.handle, "127.0.0.1", 0, process_request=self.process_request, max_size=None) as server:
            self.port = server.sockets[0].getsockname()[1]
            yield f"http://127.0.0.1:{self.port}"


@async_test
async def test_captures_first_http_page_target():
    cdp = FakeCdp()
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) == JPEG
    assert [c["method"] for c in cdp.calls] == ["Page.captureScreenshot"]
    assert cdp.calls[0]["params"]["format"] == "jpeg" and cdp.calls[0]["params"]["quality"] == 60


@async_test
async def test_ws_browser_url_uses_same_endpoint():
    cdp = FakeCdp()
    async with cdp.running():
        assert await browser_cdp.capture(f"ws://127.0.0.1:{cdp.port}/devtools/browser/abc") == JPEG


@async_test
async def test_list_read_stops_at_content_length_when_server_keeps_connection_open():
    # 실제 Chrome·Ego는 `Connection: close`를 무시하고 연결을 열어 둔다(설치 환경에서 발견).
    body = json.dumps([{"type": "page", "url": "https://example.com/"}]).encode()

    async def keep_open(reader, writer):
        await reader.readuntil(b"\r\n\r\n")
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n" % len(body))
        await writer.drain()
        writer.write(body)  # 머리와 본문을 따로 보낸다
        await writer.drain()
        await asyncio.sleep(30)

    server = await asyncio.start_server(keep_open, "127.0.0.1", 0)
    port = server.sockets[0].getsockname()[1]
    try:
        listed = await asyncio.wait_for(browser_cdp._get_json("127.0.0.1", port, False, "/json/list"), 2)
    finally:
        server.close()
    assert listed == [{"type": "page", "url": "https://example.com/"}]


@pytest.mark.parametrize("url", ["http://example.com:9222", "http://localhost.example.com:9222", "ftp://127.0.0.1:9222",
                                 "http://user:pw@127.0.0.1:9222", "", "not a url", "http://127.0.0.1:bad"])
def test_non_loopback_or_bad_url_refused_without_network(url, monkeypatch):
    async def never(*args, **kwargs):
        raise AssertionError("연결하면 안 된다")

    monkeypatch.setattr(browser_cdp.asyncio, "open_connection", never)
    assert asyncio.run(browser_cdp.capture(url)) is None


@async_test
async def test_debugger_url_on_other_host_or_port_refused():
    for host in ("localhost", "example.com"):
        cdp = FakeCdp(ws_host=host)
        async with cdp.running() as url:
            assert await browser_cdp.capture(url) is None
        assert cdp.calls == []
    cdp = FakeCdp(targets=[{"type": "page", "url": "https://example.com/", "webSocketDebuggerUrl": "ws://127.0.0.1:1/x"}])
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) is None


@async_test
async def test_no_page_target_is_none():
    cdp = FakeCdp(targets=[{"type": "page", "url": "about:blank", "webSocketDebuggerUrl": "ws://127.0.0.1:1/a"},
                           {"type": "background_page", "url": "https://example.com/"}])
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) is None
    assert cdp.lists == 1 and cdp.calls == []


@async_test
async def test_oversize_retries_once_with_lower_quality_then_gives_up():
    cdp = FakeCdp(frames=[BIG, JPEG])
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) == JPEG
    assert [c["params"]["quality"] for c in cdp.calls] == [60, 30]
    cdp = FakeCdp(frames=[BIG, BIG, JPEG])
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) is None
    assert len(cdp.calls) == 2


@async_test
async def test_not_jpeg_is_none():
    cdp = FakeCdp(frames=[b"\x89PNG\r\n"])
    async with cdp.running() as url:
        assert await browser_cdp.capture(url) is None


@async_test
async def test_timeout_and_closed_port_are_none(caplog):
    cdp = FakeCdp(delay=5)
    async with cdp.running() as url:
        loop = asyncio.get_running_loop()
        start = loop.time()
        assert await browser_cdp.capture(url, timeout=0.3) is None
        assert loop.time() - start < 2
    assert await browser_cdp.capture(url) is None  # 서버가 닫힌 뒤
    assert url not in caplog.text


@async_test
async def test_capture_writes_nothing_to_disk(monkeypatch, tmp_path):
    writes = []
    real_open, real_os_open = builtins.open, os.open

    def guarded_open(file, mode="r", *args, **kwargs):
        if any(flag in mode for flag in "wax+"):
            writes.append(str(file))
        return real_open(file, mode, *args, **kwargs)

    def guarded_os_open(path, flags, *args, **kwargs):
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT):
            writes.append(str(path))
        return real_os_open(path, flags, *args, **kwargs)

    before = sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*"))
    cdp = FakeCdp()
    async with cdp.running() as url:
        monkeypatch.setattr(builtins, "open", guarded_open)
        monkeypatch.setattr(os, "open", guarded_os_open)
        assert await browser_cdp.capture(url) == JPEG
        monkeypatch.undo()
    assert writes == []
    assert sorted(p.relative_to(tmp_path) for p in tmp_path.rglob("*")) == before


# -- 프로필 설정 --------------------------------------------------------------------------------------------------
@pytest.fixture
def profiles(tmp_path, monkeypatch):
    """공개 모듈 대역: 프로필 홈 → `browser` 설정. `load_config`는 지정된 프로필 홈 범위에서만 읽힌다."""
    import contextvars
    import re

    root = tmp_path / "hroot"
    current: contextvars.ContextVar[str | None] = contextvars.ContextVar("home", default=None)
    configs: dict[str, dict] = {}
    constants = types.ModuleType("hermes_constants")
    constants.PROFILE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
    constants.get_default_hermes_root = lambda: root
    constants.set_hermes_home_override = lambda path: current.set(str(path))
    constants.reset_hermes_home_override = lambda token: current.reset(token)
    config = types.ModuleType("hermes_cli.config")

    def load_config():
        home = current.get()
        assert home is not None, "프로필 범위 밖에서 설정을 읽었다"
        return {"browser": {}, **configs.get(home, {})}

    config.load_config = load_config
    cli = types.ModuleType("hermes_cli")
    cli.config = config
    for name, module in {"hermes_constants": constants, "hermes_cli": cli, "hermes_cli.config": config}.items():
        monkeypatch.setitem(sys.modules, name, module)
    monkeypatch.delenv("BROWSER_CDP_URL", raising=False)

    def set_profile(profile, value):
        home = root if profile == "default" else root / "profiles" / profile
        configs[str(home)] = value

    return set_profile


def test_cdp_url_for_reads_profile_then_env(profiles, monkeypatch):
    profiles("atlas", {"browser": {"cdp_url": " http://127.0.0.1:9333 "}})
    profiles("default", {"browser": {"cdp_url": "http://localhost:9222"}})
    profiles("mira", {"browser": "bad"})
    assert browser_cdp.cdp_url_for("atlas") == "http://127.0.0.1:9333"
    assert browser_cdp.cdp_url_for("default") == "http://localhost:9222"
    assert browser_cdp.cdp_url_for("mira") is None
    assert browser_cdp.cdp_url_for("Bad Name") is None
    monkeypatch.setenv("BROWSER_CDP_URL", "http://127.0.0.1:9444")
    assert browser_cdp.cdp_url_for("atlas") == "http://127.0.0.1:9333"
    assert browser_cdp.cdp_url_for("mira") == "http://127.0.0.1:9444"


def test_cdp_url_for_without_hermes_falls_back_to_env(monkeypatch):
    monkeypatch.setitem(sys.modules, "hermes_constants", None)
    monkeypatch.delenv("BROWSER_CDP_URL", raising=False)
    assert browser_cdp.cdp_url_for("atlas") is None
    monkeypatch.setenv("BROWSER_CDP_URL", "http://127.0.0.1:9444")
    assert browser_cdp.cdp_url_for("atlas") == "http://127.0.0.1:9444"


@async_test
async def test_capture_profile_uses_profile_address(profiles):
    cdp = FakeCdp()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        assert await browser_cdp.capture_profile("atlas") == JPEG
        assert await browser_cdp.capture_profile("mira") is None
    assert len(cdp.calls) == 1
