"""CDP 화면 읽기. 실제 브라우저 대신 시험 안에서 루프백 임의 포트로 띄운 가짜 CDP 서버(HTTP 목록 + WebSocket)만 쓴다."""

from __future__ import annotations

import asyncio
import base64
import builtins
import json
import os
import sys
import threading
import time
import types
from contextlib import asynccontextmanager
from http import HTTPStatus
from urllib.parse import urlsplit

import pytest
from websockets.asyncio.server import serve

from harness import async_test, wait_for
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
        self.loaders: list[str] = []  # `Page.getFrameTree`가 차례로 돌려줄 최상위 문서 loaderId(비면 L1)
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
            if message["method"] == "Page.getFrameTree":
                tree = {"frame": {"id": "P1", "loaderId": self.loaders.pop(0) if self.loaders else "L1"}}
                await ws.send(json.dumps({"id": message["id"], "result": {"frameTree": tree}}))
                continue
            frame = self.frames.pop(0) if self.frames else JPEG
            await ws.send(json.dumps({"id": message["id"], "result": {"data": base64.b64encode(frame).decode()}}))

    @asynccontextmanager
    async def running(self):
        async with serve(self.handle, "127.0.0.1", 0, process_request=self.process_request, max_size=None) as server:
            self.port = server.sockets[0].getsockname()[1]
            yield f"http://127.0.0.1:{self.port}"


@async_test
async def test_optional_refusal_on_navigation_before_reply():
    cdp = FakeCdp()
    async with cdp.running():
        async with browser_cdp._connect(f"ws://127.0.0.1:{cdp.port}/devtools/page/P1") as ws:
            conn = browser_cdp._Conn(ws, refuse_events=frozenset({"Page.frameNavigated"}))
            with pytest.raises(browser_cdp._Refused):
                await conn.call("Page.getFrameTree")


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
    secret_scope = types.ModuleType("agent.secret_scope")
    secret_scope.refresh_installed_secret_scope = lambda home: True
    secret_scope.set_secret_scope = lambda secrets, *, profile_home=None: None
    secret_scope.reset_secret_scope = lambda token: None
    for name, module in {"hermes_constants": constants, "hermes_cli": cli, "hermes_cli.config": config,
                         "agent": types.ModuleType("agent"), "agent.secret_scope": secret_scope}.items():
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
    # 설정을 읽지 못한 것은 주소가 없는 것과 다르다. 공통 주소로 넘어가지 않는다.
    assert browser_cdp.cdp_url_for("Bad Name") is None
    monkeypatch.setattr(sys.modules["agent.secret_scope"], "refresh_installed_secret_scope", lambda home: False)
    assert browser_cdp.cdp_url_for("atlas") is None and browser_cdp.cdp_url_for("mira") is None
    monkeypatch.delattr(sys.modules["agent.secret_scope"], "refresh_installed_secret_scope")
    assert browser_cdp.cdp_url_for("atlas") is None
    monkeypatch.setitem(sys.modules, "agent.secret_scope", None)
    assert browser_cdp.cdp_url_for("atlas") is None


@pytest.mark.parametrize("name", ["PROFILE_ID_RE", "get_default_hermes_root", "set_hermes_home_override", "reset_hermes_home_override"])
def test_cdp_url_for_does_not_fall_back_when_hermes_lacks_a_name(profiles, monkeypatch, name):
    profiles("atlas", {"browser": {"cdp_url": "http://127.0.0.1:9333"}})
    monkeypatch.setenv("BROWSER_CDP_URL", "http://127.0.0.1:9444")
    monkeypatch.delattr(sys.modules["hermes_constants"], name)
    assert browser_cdp.cdp_url_for("atlas") is None


def test_cdp_url_for_without_hermes_falls_back_to_env(monkeypatch):
    monkeypatch.setitem(sys.modules, "hermes_constants", None)
    monkeypatch.delenv("BROWSER_CDP_URL", raising=False)
    assert browser_cdp.cdp_url_for("atlas") is None
    monkeypatch.setenv("BROWSER_CDP_URL", "http://127.0.0.1:9444")
    assert browser_cdp.cdp_url_for("atlas") == "http://127.0.0.1:9444"


@async_test
async def test_capture_profile_document_returns_captured_document(profiles):
    cdp = FakeCdp()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        assert await browser_cdp.capture_profile_document("atlas") == (JPEG, (url, "P1", "L1"))
        assert await browser_cdp.capture_profile_document("mira") is None
        # 스크린샷 사이에 문서가 바뀌면 그림을 버린다.
        cdp.loaders = ["L1", "L2"]
        assert await browser_cdp.capture_profile_document("atlas") is None
    # 화면은 한 번만 찍고, 찍힌 문서를 직전과 직후에 읽는다.
    assert [c["method"] for c in cdp.calls] == ["Page.getFrameTree", "Page.captureScreenshot", "Page.getFrameTree"] * 2


@async_test
async def test_capture_profile_document_refuses_other_top_frame(profiles):
    cdp = FakeCdp()

    async def handle(ws):
        async for raw in ws:
            message = json.loads(raw)
            cdp.calls.append(message)
            tree = {"frame": {"id": "OTHER", "loaderId": "L1"}}
            await ws.send(json.dumps({"id": message["id"], "result": {"frameTree": tree}}))

    cdp.handle = handle
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        assert await browser_cdp.capture_profile_document("atlas") is None
    assert [c["method"] for c in cdp.calls] == ["Page.getFrameTree"]


# -- 73차: AI가 붙은 탭 우선, 보이는 영역, 누르기, 숫자 키패드 ----------------------------------------------------------
METRICS = {"cssVisualViewport": {"clientWidth": 800.4, "clientHeight": 600}, "layoutViewport": {"clientWidth": 1, "clientHeight": 1}}


class FakeBrowser:
    """`/json/list`·`/json/version`, 브라우저 연결의 `Target.getTargets`, 페이지 연결의 화면·크기·누르기·프레임·키패드 식을 흉내 낸다.

    `trees[세션]`은 그 세션의 프레임 나무, `scans[(세션, 프레임)]`은 그 프레임에서 키패드 식이 돌려줄 숫자별 좌표(호출할 수 있으면
    지금까지 누른 수를 받아 값을 낸다), `owners[(세션, 프레임)]`은 그 프레임을 담은 iframe 내용 상자 왼쪽 위, `oopifs[세션]`은 그 세션에서
    자동으로 붙을 교차 출처 하위 프레임 `(하위 세션, 대상 id)` 목록이다."""

    def __init__(self, *, attached=(), version=True, version_ws=None, metrics=METRICS, pages=("P1", "P2")):
        self.attached = set(attached)
        self.version = version
        self.version_ws = version_ws
        self.metrics = metrics
        self.pages = list(pages)
        self.trees: dict = {}
        self.scans: dict = {(None, "F0"): {}}
        self.owners: dict = {}
        self.oopifs: dict = {}
        self.calls: list[tuple] = []
        self.mouse: list[tuple] = []
        self.port = 0
        self._worlds: dict[int, tuple] = {}
        self._nodes: dict[int, tuple] = {}

    def ws(self, name):
        return f"ws://127.0.0.1:{self.port}/devtools/page/{name}"

    def targets(self):
        urls = {"P1": "https://example.com/", "P2": "https://example.com/pay"}
        return [{"id": name, "type": "page", "url": urls.get(name, "https://example.com/x"), "webSocketDebuggerUrl": self.ws(name)}
                for name in self.pages]

    def process_request(self, connection, request):
        if request.path == "/json/list":
            return connection.respond(HTTPStatus.OK, json.dumps(self.targets()))
        if request.path == "/json/version":
            if not self.version:
                return connection.respond(HTTPStatus.NOT_FOUND, "")
            ws = self.version_ws or f"ws://127.0.0.1:{self.port}/devtools/browser/B"
            return connection.respond(HTTPStatus.OK, json.dumps({"Browser": "Fake/1", "webSocketDebuggerUrl": ws}))
        if request.path == "/devtools/browser/B" or request.path.rsplit("/", 1)[-1] in self.pages:
            return None
        return connection.respond(HTTPStatus.NOT_FOUND, "")

    async def handle(self, ws):
        path = ws.request.path
        if path == "/devtools/browser/B":
            async for raw in ws:
                message = json.loads(raw)
                self.calls.append(("B", message["method"], message.get("params"), None))
                infos = [{"targetId": t["id"], "type": t["type"], "url": t["url"], "attached": t["id"] in self.attached}
                         for t in self.targets()]
                await ws.send(json.dumps({"id": message["id"], "result": {"targetInfos": infos}}))
            return
        target = path.rsplit("/", 1)[-1]
        async for raw in ws:
            message = json.loads(raw)
            session, method, params = message.get("sessionId"), message["method"], message.get("params") or {}
            self.calls.append((target, method, params, session))
            events: list[dict] = []
            if method == "Page.getFrameTree" and not self.trees and not session:
                result = {"frameTree": {"frame": {"id": target, "loaderId": "L1"}}}
            else:
                result = self._answer(session, method, params, events)
            for event in events:
                await ws.send(json.dumps(event))
            reply = {"id": message["id"], **({"error": {"code": -32000, "message": "no"}} if result is None else {"result": result})}
            if session:
                reply["sessionId"] = session
            await ws.send(json.dumps(reply))

    def _answer(self, session, method, params, events):
        if method == "Target.getTargetInfo":
            return {"targetInfo": {"type": "page", "targetId": self.pages[0]}}
        if method == "Page.getLayoutMetrics":
            return self.metrics
        if method == "Page.captureScreenshot":
            return {"data": base64.b64encode(JPEG).decode()}
        if method == "Input.dispatchMouseEvent":
            self.mouse.append((params["type"], params["x"], params["y"], params["button"], params["clickCount"]))
            return {}
        if method == "Target.setAutoAttach":
            assert params == {"autoAttach": True, "waitForDebuggerOnStart": False, "flatten": True}
            for child, target_id in self.oopifs.get(session, []):
                event = {"method": "Target.attachedToTarget", "params": {
                    "sessionId": child, "targetInfo": {"targetId": target_id, "type": "iframe", "url": "https://pay.example.com/"},
                    "waitingForDebugger": False}}
                if session:
                    event["sessionId"] = session
                events.append(event)
            return {}
        if method == "Page.getFrameTree":
            return {"frameTree": self.trees[session]}
        if method == "Page.createIsolatedWorld":
            if not self.trees:
                return None
            key = (session, params["frameId"])
            assert key in self.scans, f"읽지 말아야 할 프레임을 읽었다: {key}"
            context = len(self._worlds) + 1
            self._worlds[context] = key
            return {"executionContextId": context}
        if method == "Runtime.evaluate":
            key = self._worlds[params["contextId"]]
            assert key[0] == session and params["returnByValue"] is True
            value = self.scans[key]
            if value == "broken":
                return {"result": {"type": "object", "subtype": "error"}, "exceptionDetails": {"text": "x"}}
            return {"result": {"type": "object", "value": value(len(self.mouse) // 2) if callable(value) else value}}
        if method == "DOM.getFrameOwner":
            if (session, params["frameId"]) not in self.owners:
                return None
            node = len(self._nodes) + 1
            self._nodes[node] = self.owners[(session, params["frameId"])]
            return {"backendNodeId": node, "nodeId": 0}
        if method == "DOM.getBoxModel":
            x, y = self._nodes[params["backendNodeId"]]
            return {"model": {"content": [x, y, x + 50, y, x + 50, y + 40, x, y + 40]}}
        return None

    def page_methods(self, target="P1"):
        return [c[1] for c in self.calls if c[0] == target]

    @asynccontextmanager
    async def running(self):
        async with serve(self.handle, "127.0.0.1", 0, process_request=self.process_request, max_size=None) as server:
            self.port = server.sockets[0].getsockname()[1]
            yield f"http://127.0.0.1:{self.port}"


class DirectBrowser(FakeBrowser):
    def __init__(self):
        super().__init__(pages=("P1",))
        self.active = True
        self.window_focused = True
        self.pixel = b"\0\0\0"
        self.node_id = 42
        self.reject = False
        self.actions = []
        self.trees[None] = {"frame": {"id": "P1", "loaderId": "L1", "url": "https://example.com/",
                                      "securityOrigin": "https://example.com"}}

    def _answer(self, session, method, params, events):
        if method == "Runtime.releaseObject":
            return {}
        if method == "Page.createIsolatedWorld":
            return {"executionContextId": 1}
        if method == "Runtime.evaluate":
            if params["expression"] == "self.origin":
                return {"result": {"value": "https://example.com"}}
            if "document.hasFocus()" in params["expression"] and not self.window_focused:
                return {"result": {"value": False}}
            if not params["returnByValue"] and self.active:
                return {"result": {"objectId": "active", "subtype": "node"}}
            return {"result": {"value": self.active}}
        if method == "DOM.describeNode":
            return {"node": {"backendNodeId": self.node_id, "nodeName": "INPUT"}}
        if method == "Page.captureScreenshot" and params["format"] == "png":
            png = browser_cdp._png_encode(1, 1, 2, [self.pixel])
            return {"data": base64.b64encode(png).decode()}
        if method.startswith("Input."):
            self.actions.append(method)
            return None if self.reject else {}
        return super()._answer(session, method, params, events)


class CastBrowser(DirectBrowser):
    """스크린캐스트와 탭 알림을 흉내 낸다. `push`는 열린 모든 페이지 연결에 알림을 보낸다."""

    def __init__(self):
        super().__init__()
        self.connections = []

    async def handle(self, ws):
        self.connections.append(ws)
        await super().handle(ws)

    async def push(self, event):
        for ws in self.connections:
            try:
                await ws.send(json.dumps(event))
            except Exception:
                pass

    def _answer(self, session, method, params, events):
        if method == "Page.bringToFront":
            self.active = True
            return {}
        if method in ("Page.enable", "Page.stopScreencast"):
            return {}
        if method == "Page.startScreencast":
            for number in (1, 2):
                if params["format"] == "jpeg":
                    frame = JPEG.replace(b"small", bytes([number]))
                else:
                    frame = browser_cdp._png_encode(1, 1, 2, [bytes([number] * 3)])
                events.append({"method": "Page.screencastFrame",
                               "params": {"data": base64.b64encode(frame).decode(), "sessionId": number,
                                          "metadata": {"deviceWidth": 800, "deviceHeight": 600}}})
            return {}
        if method == "Page.screencastFrameAck":
            return {}
        return super()._answer(session, method, params, events)


class IframeBrowser(CastBrowser):
    """같은 문서 안의 두 iframe(F1·F2) 중 `focused`에 초점이 있다. 프레임 이벤트 없이 초점만 옮길 수 있다."""

    def __init__(self):
        super().__init__()
        self.focused = "F1"
        children = [{"frame": {"id": name, "parentId": "P1", "loaderId": "L" + name, "url": "https://example.com/f",
                               "securityOrigin": "https://example.com"}, "childFrames": []} for name in ("F1", "F2")]
        self.trees[None]["childFrames"] = children
        self._contexts = {"P1": 1, "F1": 2, "F2": 3}

    def _answer(self, session, method, params, events):
        if method == "Page.createIsolatedWorld":
            return {"executionContextId": self._contexts[params["frameId"]]}
        if (method == "Runtime.evaluate" and params["expression"] != "self.origin" and not params["returnByValue"]
                and self.active):
            return {"result": {"objectId": f"o{params['contextId']}", "subtype": "node"}}
        if method == "DOM.describeNode":
            if params["objectId"] == "o1":
                return {"node": {"backendNodeId": 7, "nodeName": "IFRAME", "frameId": self.focused}}
            return {"node": {"backendNodeId": 8, "nodeName": "INPUT"}}
        return super()._answer(session, method, params, events)


@async_test
async def test_activation_requires_verified_binding_and_is_spent_even_if_user_switches():
    cdp = CastBrowser()
    cdp.active = False
    activation = threading.Event()
    async with cdp.running() as url:
        async def open_tab(loader):
            return await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", loader), lambda: True,
                                           activation=activation)

        with pytest.raises(browser_cdp.ScreenStale):
            await open_tab("L2")
        assert not activation.is_set() and not cdp.active
        tab = await open_tab("L1")
        assert cdp.active
        cdp.active = False
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.stream_capture)
        tab.close()
        with pytest.raises(browser_cdp.ScreenStale):
            await open_tab("L1")
        assert not cdp.active and cdp.page_methods().count("Page.bringToFront") == 1
        assert not await browser_cdp.activate_view(url, "P1", cdp.ws("P1"), "L2")
        assert not await browser_cdp.activate_view(url, "P1", cdp.ws("P2"), "L1")
        assert not cdp.active
        assert await browser_cdp.activate_view(url, "P1", cdp.ws("P1"), "L1")
        assert cdp.active


@async_test
async def test_wheel_responses_are_checked_in_write_order_without_retry(monkeypatch):
    wheels = browser_cdp._Wheels()
    broken = []
    wheels.on_break = lambda: broken.append(True)
    loop = asyncio.get_running_loop()
    futures = [loop.create_future() for _ in range(4)]
    for seq, future in enumerate(futures, 1):
        wheels.track(future, seq, lambda: True)
    assert wheels.pending == 4 and wheels.count == 4
    # 응답 대기 4건이면 다음 휠은 응답 하나를 기다리고, 제한 시간 안에 풀리지 않으면 쓰기 전에 거절한다.
    monkeypatch.setattr(browser_cdp, "_WHEEL_WAIT", 0.05)
    with pytest.raises(browser_cdp._Refused):
        await wheels.room()
    futures[0].set_result({})
    await asyncio.sleep(0)
    await wheels.room()
    sent = time.time()
    assert wheels.composed(sent + 0.01) == 1 and not broken
    # 시각을 비교할 수 없는 화면(시각 없음·너무 오래됨·미래)은 순번을 올리지 않는다.
    futures[1].set_result({})
    await asyncio.sleep(0)
    for stamp in (0.0, sent - 10, sent + 10):
        assert wheels.composed(stamp) == 1
    assert wheels.composed(sent - 1) == 1  # 처리 응답 전에 만들어진 화면
    assert wheels.composed(time.time() + 0.01) == 2
    # 순서가 뒤바뀐 응답만으로는 증명을 폐기하지 않는다(입력 순서는 쓰기 순서로 정해진다). 오류는 폐기한다.
    futures[3].set_result({})
    await asyncio.sleep(0)
    assert not broken and wheels.composed(time.time() + 0.01) == 2
    futures[2].set_exception(browser_cdp.CastCommandError("x"))
    await asyncio.sleep(0)
    assert broken == [True] and wheels.pending == 0
    wheels.reset(4)
    assert wheels.composed(time.time()) == 4


@async_test
async def test_preview_stream_pins_tab_and_streams_display_frames(profiles):
    cdp = CastBrowser()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        stream = browser_cdp.PreviewStream(small=True)
        try:
            first = await stream.verified("atlas")
            assert first.jpeg == JPEG and first.focus and stream.target == (url, "P1", cdp.ws("P1"))
            [start] = [p for _, m, p, _ in cdp.calls if m == "Page.startScreencast"]
            assert start["maxWidth"] == start["maxHeight"] == 816 and start["everyNthFrame"] == 1
            [frame] = await stream.next_events(0, 1.0, pointer=False)
            assert frame.image == JPEG.replace(b"small", b"\2") and (frame.width, frame.height) == (800, 600)
            assert stream.valid and stream.latest == frame.seq
            assert await stream.next_events(frame.seq, 0.05, pointer=False) == []
            assert [p["sessionId"] for _, m, p, _ in cdp.calls if m == "Page.screencastFrameAck"] == [1, 2]
            assert (await stream.verified("atlas", target=(url, "P1", cdp.ws("P1")))).jpeg == JPEG
            assert cdp.page_methods().count("Page.startScreencast") == 1
            assert cdp.page_methods().count("Target.setAutoAttach") == 1
            # 탭 알림이 오면 표시 전용 그림을 멈추고, 전체 확인을 통과해야 다시 연다.
            await cdp.push({"method": "Page.frameNavigated", "params": {"frame": {"id": "P1"}}})
            await asyncio.sleep(0.05)
            assert stream.alerted and not stream.valid
            assert await stream.verified("atlas")
            assert stream.valid and not stream.alerted
            cdp.pages = ["P2"]
            assert await stream.verified("atlas") is None
            assert not cdp.page_methods("P2") and not stream.alerted
        finally:
            await stream.close()


@async_test
async def test_direct_stream_reuses_only_unchanged_unspent_frame_and_checks_pixels_before_input():
    cdp = CastBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        try:
            first = await asyncio.to_thread(tab.stream_capture)
            # 입력 가능 화면은 스크린캐스트가 아니라 기존 PNG 단건 캡처다. 표시 전용 그림은 JPEG 스크린캐스트로 따로 받는다.
            assert browser_cdp._png_rows(first["png"])[3] == [b"\0\0\0"]
            assert await asyncio.to_thread(tab.stream_capture) == first
            assert cdp.page_methods().count("Page.captureScreenshot") == 2
            assert cdp.page_methods().count("Page.startScreencast") == 1
            [start] = [p for _, m, p, _ in cdp.calls if m == "Page.startScreencast"]
            assert start["format"] == "jpeg"
            frame, seq = await tab.next_display(0, 1.0)
            assert frame.image == JPEG.replace(b"small", b"\2") and seq == 0
            assert cdp.page_methods().count("Page.screencastFrameAck") == 2
            cdp.node_id += 1
            changed = await asyncio.to_thread(tab.stream_capture)
            assert changed["frame_id"] != first["frame_id"]
            cdp.pixel = b"abc"
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(tab.apply, {"frame_id": changed["frame_id"], "text": "a"})
            assert not cdp.actions
            cdp.pixel = b"\2\2\2"
            current = await asyncio.to_thread(tab.stream_capture)
            body = {"frame_id": current["frame_id"], "text": "a"}
            await asyncio.to_thread(tab.apply, body)
            assert (await asyncio.to_thread(tab.stream_capture))["frame_id"] != current["frame_id"]
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(tab.apply, body)
            assert cdp.actions == ["Input.insertText"]
        finally:
            await asyncio.to_thread(tab.stop_stream)
            tab.close()


@pytest.mark.parametrize("direct", [False, True])
@async_test
async def test_wheel_reuses_separate_connection_and_checks_live_target(profiles, direct):
    cdp = CastBrowser()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        stream = browser_cdp.PreviewStream()
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        if direct:
            first = await asyncio.to_thread(tab.stream_capture)
        else:
            view = await stream.verified("atlas")
        captures = cdp.page_methods().count("Page.captureScreenshot")
        opened = len(cdp.connections)

        async def wheel(seq):
            body = {"scroll_id": "ab" * 16, "scroll_seq": seq, "scroll": 50, "x": .25, "y": .75}
            if direct:
                await asyncio.to_thread(tab.wheel, body)
                await wait_for(lambda: not tab.wheel_pending)  # 쓰기 뒤 바로 돌아온다. 브라우저가 받을 때까지 기다린다.
                return
            try:
                await stream.wheel(stream.target, ("P1", view.loader_id), view.focus, body)
            except browser_cdp._Refused:
                raise browser_cdp.ScreenStale from None
            await stream.settle()  # 쓰기 뒤 바로 돌아오므로 시험에서만 처리 응답을 기다린다

        try:
            await wheel(1)
            cdp.pixel = b"abc"
            cdp.metrics = {"cssVisualViewport": {"clientWidth": 800.4, "clientHeight": 600, "pageY": 50}}
            await wheel(2)
            # 하위 프레임 세션은 입력 연결에 한 번만 붙인다. 휠마다 새 연결·캡처가 없다.
            assert cdp.page_methods().count("Target.setAutoAttach") == 1
            assert cdp.page_methods().count("Page.captureScreenshot") == captures
            assert len(cdp.connections) == opened
            events = [params for _, name, params, _ in cdp.calls if name == "Input.dispatchMouseEvent"]
            assert events == [{"type": "mouseWheel", "x": 200.1, "y": 450, "deltaX": 0, "deltaY": 50}] * 2
            cdp.metrics["cssVisualViewport"]["clientWidth"] = 800
            with pytest.raises(browser_cdp.ScreenStale):
                await wheel(3)
            if direct:
                with pytest.raises(browser_cdp.ScreenStale):
                    await asyncio.to_thread(tab.apply, {"frame_id": first["frame_id"], "text": "x"})
            assert cdp.actions == ["Input.dispatchMouseEvent"] * 2
        finally:
            await stream.close()
            await asyncio.to_thread(tab.stop_stream)
            tab.close()


WHEEL = {"scroll_id": "ab" * 16, "scroll_seq": 1, "scroll": 48, "x": .5, "y": .5}


@pytest.mark.parametrize("change", ["navigate", "origin", "hidden", "viewport", "iframe", "event"])
@async_test
async def test_preview_wheel_checks_target_on_every_wheel(profiles, change):
    """시나리오 14·15: 문서 이동·출처 변경·탭 비활성·뷰포트 크기 변경·iframe 초점 이동·탭 알림 뒤 이전 증명의 휠은 거절한다."""
    cdp = IframeBrowser()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        stream = browser_cdp.PreviewStream()
        try:
            view = await stream.verified("atlas")
            assert [doc.frame_id for doc in view.focus[0]] == ["P1", "F1"]
            await stream.wheel(stream.target, ("P1", "L1"), view.focus, WHEEL)
            if change == "navigate":
                cdp.trees[None]["frame"]["loaderId"] = "L2"
            elif change == "origin":
                cdp.trees[None]["frame"]["securityOrigin"] = "https://localhost"
            elif change == "hidden":
                cdp.active = False
            elif change == "viewport":
                cdp.metrics = {"cssVisualViewport": {"clientWidth": 640, "clientHeight": 600}}
            elif change == "iframe":
                cdp.focused = "F2"  # 프레임 이벤트 없이 같은 문서의 다른 iframe으로 초점만 옮긴다
            else:
                await cdp.push({"method": "Page.frameNavigated", "params": {"frame": {"id": "F1"}}})
                await asyncio.sleep(0.05)
            with pytest.raises(browser_cdp._Refused):
                await stream.wheel(stream.target, ("P1", "L1"), view.focus, dict(WHEEL, scroll_seq=2))
            assert cdp.actions == ["Input.dispatchMouseEvent"]
            if change == "iframe":
                fresh = await stream.verified("atlas")
                assert [doc.frame_id for doc in fresh.focus[0]] == ["P1", "F2"]
                await stream.wheel(stream.target, ("P1", "L1"), fresh.focus, dict(WHEEL, scroll_seq=2))
                await stream.settle()
                assert cdp.actions == ["Input.dispatchMouseEvent"] * 2
        finally:
            await stream.close()


@async_test
async def test_wheel_cdp_error_breaks_proof_without_retry(profiles):
    cdp = CastBrowser()
    async with cdp.running() as url:
        profiles("atlas", {"browser": {"cdp_url": url}})
        stream = browser_cdp.PreviewStream()
        broken = []
        stream.wheels.on_break = lambda: broken.append(True)
        try:
            view = await stream.verified("atlas")
            cdp.reject = True
            # 쓰기가 끝나면 처리 응답을 기다리지 않고 돌아온다. 오류 응답은 뒤에서 확인해 증명을 폐기한다.
            await stream.wheel(stream.target, ("P1", "L1"), view.focus, WHEEL)
            await stream.settle()
            assert broken == [True] and stream.wheels.pending == 0
            assert cdp.actions == ["Input.dispatchMouseEvent"]
        finally:
            await stream.close()


@pytest.mark.parametrize("change", ["hidden", "loader", "origin", "revoked", "stop"])
@async_test
async def test_direct_wheel_refuses_lost_binding_before_dispatch(change):
    cdp = CastBrowser()
    live = True
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: live)
        try:
            await asyncio.to_thread(tab.stream_capture)
            if change == "hidden":
                cdp.active = False
            elif change == "loader":
                cdp.trees[None]["frame"]["loaderId"] = "L2"
            elif change == "origin":
                cdp.trees[None]["frame"]["securityOrigin"] = "https://localhost"
            elif change == "revoked":
                live = False
            else:
                await asyncio.to_thread(tab.stop_stream)
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(tab.wheel, {"scroll": 50, "x": .5, "y": .5})
            assert not cdp.actions
        finally:
            await asyncio.to_thread(tab.stop_stream)
            tab.close()


@async_test
async def test_stream_falls_back_to_capture_when_screencast_unsupported():
    cdp = DirectBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        try:
            first = await asyncio.to_thread(tab.stream_capture)
            assert await asyncio.to_thread(tab.stream_capture) == first
            assert cdp.page_methods().count("Page.captureScreenshot") == 2
            # 표시 전용 그림이 없으면 입력 가능 화면만 보낸다.
            assert await tab.next_display(0, 0.05) is None
            await asyncio.to_thread(tab.stop_stream)
            assert (await asyncio.to_thread(tab.capture))["frame_id"] != first["frame_id"]
        finally:
            tab.close()


@async_test
async def test_direct_preview_requires_same_visible_document_and_discards_prior_input():
    class PopupBrowser(DirectBrowser):
        popup = False
        change = None

        def _answer(self, session, method, params, events):
            if self.popup and method == "DOM.describeNode":
                return {"node": {"backendNodeId": 12, "nodeName": "IFRAME"}}
            if method == "Page.captureScreenshot":
                if self.change == "hide":
                    self.active = False
                if self.change == "navigate":
                    self.trees[None]["frame"]["loaderId"] = "L2"
            return super()._answer(session, method, params, events)

    cdp = PopupBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        cdp.popup = True
        preview = await asyncio.to_thread(tab.capture)
        assert preview == {"state": "preview", "png": frame["png"], "width": 1, "height": 1,
                           "origin": "https://example.com"}
        cdp.popup = False
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "key": "Enter"})
        assert not cdp.actions
        assert "frame_id" in await asyncio.to_thread(tab.capture)
        cdp.popup = True
        for cdp.change in ("hide", "navigate"):
            cdp.active = True
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(tab.capture)


@async_test
async def test_visible_tab_without_window_focus_allows_input_until_hidden():
    cdp = DirectBrowser()
    cdp.window_focused = False
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "scroll": 20})
        view = await browser_cdp.capture_view(url)
        assert await browser_cdp.click(url, "P1", view.ws_url, 10, 10, loader_id="L1")
        assert await browser_cdp.preview_input(url, "P1", view.ws_url, "L1", {"text": "x"}, focus=view.focus)
        frame = await asyncio.to_thread(tab.capture)
        cdp.active = False
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "x": .5, "y": .5})
        assert not await browser_cdp.click(url, "P1", view.ws_url, 10, 10, loader_id="L1")
        assert cdp.actions == ["Input.dispatchMouseEvent"] * 3 + ["Input.insertText"]


@async_test
async def test_direct_input_waits_for_identical_screen_without_repeating_input():
    class BlinkingBrowser(DirectBrowser):
        def _answer(self, session, method, params, events):
            reply = super()._answer(session, method, params, events)
            if method == "Page.captureScreenshot":
                self.pixel = b"\0\0\0"
            return reply

    cdp = BlinkingBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        cdp.pixel = b"\1\1\1"
        await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "x": .5, "y": .5})
        assert cdp.actions == ["Input.dispatchMouseEvent"] * 2


@async_test
async def test_direct_stream_does_not_wait_for_moving_viewport_or_authorize_old_click():
    class MovingBrowser(DirectBrowser):
        offset = 0

        def _answer(self, session, method, params, events):
            if method == "Page.getLayoutMetrics":
                self.offset += 10
                return {"cssVisualViewport": {"clientWidth": 800, "clientHeight": 600, "pageY": self.offset}}
            return super()._answer(session, method, params, events)

    cdp = MovingBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        try:
            frame = await asyncio.to_thread(tab.stream_capture)
            assert cdp.offset == 20
            # 캡처 전후의 보이는 영역이 다르면 입력 가능 화면을 발급하지 않는다(표시만).
            assert frame["state"] == "preview" and "frame_id" not in frame
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(tab.apply, {"frame_id": "old", "x": .5, "y": .5})
            assert not cdp.actions
        finally:
            await asyncio.to_thread(tab.stop_stream)
            tab.close()


@async_test
async def test_direct_capture_waits_for_scroll_to_stop_but_input_rejects_movement():
    class ScrollingBrowser(DirectBrowser):
        offset = 0

        def _answer(self, session, method, params, events):
            if method == "Page.getLayoutMetrics":
                return {"cssVisualViewport": {"clientWidth": 800, "clientHeight": 600, "pageY": self.offset}}
            if method == "Page.captureScreenshot" and self.offset == 0:
                self.offset = 40
            return super()._answer(session, method, params, events)

    cdp = ScrollingBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        assert cdp.page_methods().count("Page.captureScreenshot") == 2
        cdp.offset = 80
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "scroll": 60})
        assert not cdp.actions


@async_test
async def test_direct_scroll_settles_without_capturing_each_intermediate_position():
    class MovingBrowser(DirectBrowser):
        positions = iter((0, 20, 40, 60, 80))
        offset = 0

        def _answer(self, session, method, params, events):
            if method == "Page.getLayoutMetrics":
                self.offset = next(self.positions, 80)
                return {"cssVisualViewport": {"clientWidth": 800, "clientHeight": 600, "pageY": self.offset}}
            return super()._answer(session, method, params, events)

    cdp = MovingBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        assert cdp.offset == 80 and cdp.page_methods().count("Page.captureScreenshot") == 2
        body = {"frame_id": frame["frame_id"], "scroll": 60}
        await asyncio.to_thread(tab.apply, body)
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, body)
        assert cdp.actions == ["Input.dispatchMouseEvent"]


@async_test
async def test_direct_input_rejects_focus_change_during_pixel_retry():
    class ChangingBrowser(DirectBrowser):
        def _answer(self, session, method, params, events):
            reply = super()._answer(session, method, params, events)
            if method == "Page.captureScreenshot" and self.pixel == b"abc":
                self.node_id += 1
                self.pixel = b"\0\0\0"
            return reply

    cdp = ChangingBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        frame = await asyncio.to_thread(tab.capture)
        cdp.pixel = b"abc"
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "scroll": 60})
        assert not cdp.actions


@async_test
async def test_direct_tab_rejects_background_ambiguous_and_changed_pixels():
    cdp = DirectBrowser()
    async with cdp.running() as url:
        def open_tab():
            return browser_cdp.DirectTab(url, ("P1", "L1"), lambda: True)

        cdp.pages.append("P1")
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(open_tab)
        cdp.pages.pop()
        cdp.active = False
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(open_tab)
        cdp.active = True
        tab = await asyncio.to_thread(open_tab)
        frame = await asyncio.to_thread(tab.capture)
        body = {"frame_id": frame["frame_id"], "text": "test"}
        cdp.pixel = b"\1\1\1"
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, body)
        cdp.pixel = b"\0\0\0"
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.apply, body)
        assert cdp.actions == []
        cdp.reject = True
        body["frame_id"] = (await asyncio.to_thread(tab.capture))["frame_id"]
        with pytest.raises(browser_cdp.ScreenUnconfirmed):
            await asyncio.to_thread(tab.apply, body)
        assert cdp.actions == ["Input.insertText"]
        released = []
        tab.on_closed = lambda: released.append(True)
        tab.close()
        tab.close()
        assert released == [True]
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.capture)


@async_test
async def test_direct_tab_revocation_stops_between_events():
    cdp = DirectBrowser()
    async with cdp.running() as url:
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: not cdp.actions)
        frame = await asyncio.to_thread(tab.capture)
        with pytest.raises(browser_cdp.ScreenUnconfirmed):
            await asyncio.to_thread(tab.apply, {"frame_id": frame["frame_id"], "key": "Enter"})
        assert cdp.actions == ["Input.dispatchKeyEvent"]
        with pytest.raises(browser_cdp.ScreenStale):
            await asyncio.to_thread(tab.capture)


@async_test
async def test_direct_tab_normalizes_https_authority_without_changing_origin():
    cdp = DirectBrowser()
    async with cdp.running() as url:
        frame = cdp.trees[None]["frame"]
        frame["url"] = "https://EXAMPLE.com:443/pay"
        tab = await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)
        assert tab.origin == "https://example.com"
        tab.close()
        for frame["url"] in ("https://example.com:444/", "https://example.com:0/", "https://localhost/"):
            with pytest.raises(browser_cdp.ScreenStale):
                await asyncio.to_thread(browser_cdp.DirectTab, url, ("P1", "L1"), lambda: True)


@pytest.mark.parametrize("value, expected", [
    ("https://example.com", "https://example.com"), ("http://127.0.0.1:8080", "http://127.0.0.1:8080"),
    (None, None), ("null", None), ("://", None), (7, None), ("file://", None), ("chrome://settings", None),
    ("https://example.com/pay?id=1", None), ("https://user@example.com", None), ("https://example.com:x", None),
])
@async_test
async def test_view_carries_only_the_top_origin_and_never_fails_for_it(value, expected):
    """출처를 읽지 못하면 필드만 없고 화면과 입력 대상은 그대로다."""
    cdp = DirectBrowser()
    cdp.trees[None]["frame"]["url"] = "https://example.com/pay?id=1#secret"
    async with cdp.running() as url:
        cdp.trees[None]["frame"]["securityOrigin"] = value
        view = await browser_cdp.capture_view(url)
    assert view is not None and view.jpeg == JPEG and view.loader_id == "L1"
    assert view.origin == expected


@async_test
async def test_preview_rejects_navigation_during_capture():
    class NavigatingBrowser(DirectBrowser):
        def _answer(self, session, method, params, events):
            if method == "Page.captureScreenshot":
                self.trees[None]["frame"]["loaderId"] = "L2"
            return super()._answer(session, method, params, events)

    cdp = NavigatingBrowser()
    async with cdp.running() as url:
        assert await browser_cdp.capture_view(url) is None
        assert not cdp.actions


@async_test
async def test_preview_checks_document_focus_and_scroll_position():
    cdp = DirectBrowser()
    async with cdp.running() as url:
        view = await browser_cdp.capture_view(url)
        assert view.loader_id == "L1" and view.focus

        async def send(**body):
            return await browser_cdp.preview_input(url, view.target_id, view.ws_url, view.loader_id,
                                                   body, focus=view.focus)

        assert await send(scroll=-80, x=.25, y=.75)
        assert cdp.calls[-1][2] == {"type": "mouseWheel", "x": 200.1, "y": 450, "deltaX": 0, "deltaY": -80}
        assert await send(key="Backspace")
        assert await send(text="가")
        assert not await send(x=.25, y=.75)
        cdp.active = False
        assert not await send(text="abc")
        cdp.active = True
        cdp.node_id += 1
        assert not await send(text="abc")
        cdp.node_id -= 1
        cdp.trees[None]["frame"]["loaderId"] = "L2"
        assert not await send(key="Enter")
        assert cdp.actions == ["Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "Input.dispatchKeyEvent",
                               "Input.insertText"]


@async_test
async def test_attached_page_is_preferred_with_viewport_size():
    cdp = FakeBrowser(attached={"P2"})
    async with cdp.running() as url:
        view = await browser_cdp.capture_view(url)
        assert view == browser_cdp.View(JPEG, url, "P2", cdp.ws("P2"), 800, 600, "L1")
        assert await browser_cdp.capture(url) == JPEG  # 기존 화면 읽기도 같은 탭을 고른다
    assert cdp.page_methods("P2") == ["Page.getFrameTree", "Page.getLayoutMetrics", "Target.setAutoAttach",
                                      "Page.getLayoutMetrics", "Target.getTargetInfo", "Page.captureScreenshot",
                                      "Page.getFrameTree", "Page.captureScreenshot"]
    assert cdp.page_methods("P1") == [] and [c[1] for c in cdp.calls if c[0] == "B"] == ["Target.getTargets"] * 2


@async_test
async def test_without_attached_page_or_browser_endpoint_falls_back_to_first_page():
    for options in ({}, {"version": False}, {"attached": {"P2"}, "version_ws": "ws://127.0.0.1:1/devtools/browser/B"},
                    {"attached": {"P2"}, "version_ws": "ws://example.com/devtools/browser/B"}):
        cdp = FakeBrowser(**options)
        async with cdp.running() as url:
            view = await browser_cdp.capture_view(url)
        assert view is not None and view.target_id == "P1" and view.ws_url == cdp.ws("P1"), options
        assert cdp.page_methods("P2") == []


@async_test
async def test_viewport_falls_back_to_layout_viewport_and_missing_size_gives_no_view():
    cdp = FakeBrowser(metrics={"layoutViewport": {"clientWidth": 1024, "clientHeight": 700}})
    async with cdp.running() as url:
        view = await browser_cdp.capture_view(url)
    assert (view.width, view.height) == (1024, 700)
    for metrics in ({}, {"cssVisualViewport": {"clientWidth": 0, "clientHeight": 600}},
                    {"cssVisualViewport": {"clientWidth": True, "clientHeight": 600}}):
        cdp = FakeBrowser(metrics=metrics)
        async with cdp.running() as url:
            assert await browser_cdp.capture_view(url) is None
        assert "Page.captureScreenshot" not in cdp.page_methods()


@async_test
async def test_click_sends_left_press_and_release_at_point():
    cdp = FakeBrowser()
    async with cdp.running() as url:
        view = await browser_cdp.capture_view(url)
        assert await browser_cdp.click(url, view.target_id, view.ws_url, 0.5 * view.width, 0.75 * view.height) is True
    assert cdp.mouse == [("mousePressed", 400.0, 450.0, "left", 1), ("mouseReleased", 400.0, 450.0, "left", 1)]


@async_test
async def test_click_refused_when_target_gone_or_address_differs():
    cdp = FakeBrowser()
    async with cdp.running() as url:
        view = await browser_cdp.capture_view(url)
        cdp.pages = ["P2"]  # 대상 탭이 닫혔다
        assert await browser_cdp.click(url, view.target_id, view.ws_url, 10, 10) is False
        cdp.pages = ["P1", "P2"]
        assert await browser_cdp.click(url, "P1", cdp.ws("P2"), 10, 10) is False
        assert await browser_cdp.click(url, "P1", "ws://example.com:1/devtools/page/P1", 10, 10) is False
        assert await browser_cdp.click("http://example.com:9", "P1", view.ws_url, 10, 10) is False
        assert await browser_cdp.click(url, "P1", view.ws_url, float("nan"), 10) is False
    assert cdp.mouse == []
    assert await browser_cdp.click(url, "P1", view.ws_url, 1, 1) is False  # 서버가 닫힌 뒤


def keypad_world(cdp: FakeBrowser):
    """최상위 F0(1·2), 같은 프로세스 하위 F1(3·4, 내용 상자 100,200), 교차 출처 OOPIF T1(세션 S1, 내용 상자 300,0: 5·6)과
    그 안의 F2(내용 상자 10,10: 7·8·9·0). 최상위 나무에도 T1이 나오지만 자기 세션에서만 읽는다."""
    cdp.trees = {None: {"frame": {"id": "F0"}, "childFrames": [{"frame": {"id": "F1"}}, {"frame": {"id": "T1"}}]},
                 "S1": {"frame": {"id": "T1"}, "childFrames": [{"frame": {"id": "F2"}}]}}
    cdp.oopifs = {None: [("S1", "T1")]}
    cdp.owners = {(None, "F1"): (100, 200), (None, "T1"): (300, 0), ("S1", "F2"): (10, 10)}
    cdp.scans = {(None, "F0"): {"1": [[10, 10]], "2": [[20, 10]]}, (None, "F1"): {"3": [[1, 1]], "4": [[2, 2]]},
                 ("S1", "T1"): {"5": [[5, 5]], "6": [[6, 6]]}, ("S1", "F2"): {"7": [[7, 7]], "8": [[8, 8]], "9": [[9, 9]], "0": [[0, 0]]}}


async def press(url, digits, width=800, height=600):
    return await browser_cdp.press_digits(url, "P1", f"ws://127.0.0.1:{urlsplit(url).port}/devtools/page/P1", digits, width, height)


@async_test
async def test_keypad_finds_digits_across_frames_and_presses_in_order(caplog):
    caplog.set_level("DEBUG")
    cdp = FakeBrowser()
    keypad_world(cdp)
    async with cdp.running() as url:
        assert await press(url, "1357911") == 7
    presses = [(x, y) for kind, x, y, *_ in cdp.mouse if kind == "mousePressed"]
    assert presses == [(10, 10), (101, 201), (305, 5), (317, 17), (319, 19), (10, 10), (10, 10)]
    assert [kind for kind, *_ in cdp.mouse] == ["mousePressed", "mouseReleased"] * 7
    evaluated = [c[2] for c in cdp.calls if c[1] == "Runtime.evaluate"]
    assert evaluated and all(p["expression"] == browser_cdp._KEYPAD_JS for p in evaluated)
    assert not any("1357911" in json.dumps(c[2]) for c in cdp.calls) and "1357911" not in caplog.text
    assert ("S1", "T1") in {(c[3], c[2].get("frameId")) for c in cdp.calls if c[1] == "Page.createIsolatedWorld"}


@pytest.mark.parametrize("case", ["duplicate", "missing", "duplicate_across_frames", "outside", "frame_error"])
@async_test
async def test_keypad_ambiguity_presses_nothing(case):
    cdp = FakeBrowser()
    keypad_world(cdp)
    if case == "duplicate":
        cdp.scans[(None, "F0")]["1"] = [[10, 10], [50, 50]]
    elif case == "missing":
        del cdp.scans[("S1", "F2")]["9"]
    elif case == "duplicate_across_frames":
        cdp.scans[(None, "F1")]["9"] = [[1, 1]]  # F2의 9와 겹친다
    elif case == "outside":
        cdp.scans[(None, "F0")]["1"] = [[900, 10]]
    else:
        cdp.scans[(None, "F1")] = "broken"  # 보이는 하위 프레임을 읽지 못함 → 중복을 가릴 수 없다
    async with cdp.running() as url:
        assert await press(url, "1290") == browser_cdp.KEYPAD_NOT_FOUND
    assert cdp.mouse == []


@async_test
async def test_separate_digit_frames_cannot_issue_a_secure_keypad():
    cdp = FakeBrowser()
    cdp.trees = {None: {"frame": {"id": "P1", "loaderId": "L0", "securityOrigin": "https://example.com"},
                        "childFrames": [{"frame": {"id": "F1", "parentId": "P1"}}]}}
    cdp.owners = {(None, "F1"): (100, 100)}
    cdp.scans = {(None, "P1"): {"1": [[10, 10, "first"]]}, (None, "F1"): {"2": [[10, 10, "second"]]}}
    async with cdp.running() as url:
        assert await browser_cdp.focus_snapshot(url, binding=("P1", "L0"), element=False) is None
    assert cdp.page_methods().count("Runtime.evaluate") == 2
    assert "DOM.getNodeForLocation" not in cdp.page_methods() and cdp.mouse == []


@async_test
async def test_keypad_skips_frames_without_box():
    """상자가 없는(숨은) iframe 안의 같은 숫자는 보이지 않으므로 중복으로 세지 않는다."""
    cdp = FakeBrowser()
    keypad_world(cdp)
    cdp.scans[(None, "F1")]["1"] = [[1, 1]]
    cdp.scans[("S1", "T1")]["2"] = [[1, 1]]
    cdp.owners.pop((None, "F1"))
    cdp.owners.pop((None, "T1"))  # OOPIF와 그 안의 F2도 함께 건너뛴다
    async with cdp.running() as url:
        assert await press(url, "12") == 2
        assert await press(url, "9") == browser_cdp.KEYPAD_NOT_FOUND
    assert [(x, y) for kind, x, y, *_ in cdp.mouse if kind == "mousePressed"] == [(10, 10), (20, 10)]


@async_test
async def test_keypad_rescans_each_press_and_stops_if_layout_changes():
    cdp = FakeBrowser()
    cdp.trees[None] = {"frame": {"id": "F0"}}
    cdp.scans[(None, "F0")] = lambda pressed: {"1": [[10 + pressed, 10]], "2": [[20, 10]]}
    async with cdp.running() as url:
        assert await press(url, "112") == 3
    assert [(x, y) for kind, x, y, *_ in cdp.mouse if kind == "mousePressed"] == [(10, 10), (11, 10), (20, 10)]
    cdp = FakeBrowser()
    cdp.trees[None] = {"frame": {"id": "F0"}}
    cdp.scans[(None, "F0")] = lambda pressed: {"1": [[10, 10]], "2": [[20, 10]]} if pressed == 0 else {"2": [[20, 10]]}
    async with cdp.running() as url:
        assert await press(url, "121") is None  # 첫 숫자 뒤 1이 사라졌다
    assert [kind for kind, *_ in cdp.mouse] == ["mousePressed", "mouseReleased", "mousePressed", "mouseReleased"]


@async_test
async def test_keypad_target_gone_or_bad_input_is_none():
    cdp = FakeBrowser(pages=("P2",))
    async with cdp.running() as url:
        assert await press(url, "1") is None
        cdp.pages = ["P1"]
        for digits in ("", "1a", "١", None):
            assert await press(url, digits) is None
    assert cdp.mouse == [] and "Runtime.evaluate" not in cdp.page_methods()


def test_wheel_responses_may_arrive_out_of_order_without_dropping_the_grant():
    """브라우저가 처리 응답을 쓴 순서와 다르게 돌려줘도 증명을 폐기하지 않고, 반영 순번은 빠짐없이 응답받은 데까지만 센다."""
    async def run():
        wheels = browser_cdp._Wheels()
        broken = []
        wheels.on_break = lambda: broken.append(True)
        loop = asyncio.get_running_loop()
        first, second, third = (loop.create_future() for _ in range(3))
        for seq, future in enumerate((first, second, third), 1):
            wheels.track(future, seq, lambda: True)
        third.set_result({})
        second.set_result({})
        await asyncio.sleep(0)
        assert not broken and wheels.pending == 1
        assert wheels.composed(time.time() + 0.5) == 0      # 1번 응답이 없으면 2·3번도 반영으로 세지 않는다
        first.set_result({})
        await asyncio.sleep(0)
        assert not broken and wheels.pending == 0
        assert wheels.composed(time.time() + 0.5) == 3
        failed = loop.create_future()
        wheels.track(failed, 4, lambda: True)
        failed.set_exception(RuntimeError("cdp"))
        await asyncio.sleep(0)
        assert broken == [True]                              # 오류는 여전히 폐기 사유다

    asyncio.run(run())
