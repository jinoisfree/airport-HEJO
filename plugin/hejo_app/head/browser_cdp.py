"""프로필의 Hermes 브라우저 설정(`browser.cdp_url`)이 가리키는 CDP 주소에서 현재 페이지 화면만 메모리로 읽고, 미리보기에서 사용자가 누른 자리를 그 페이지에 누른다.

특정 브라우저 제품에 묶이지 않는다(CDP를 여는 브라우저면 된다). 루프백 주소만 쓰고, 화면·좌표·숫자는 DB·디스크·로그에 남기지 않는다.
미리보기는 다른 클라이언트가 붙은 http(s) 페이지를 우선한다. 보안 입력은 지정된 최상위 프레임·문서만 쓴다.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import hashlib
import json
import logging
import math
import os
import re
import secrets
import ssl
import struct
import threading
import time
import zlib
from collections.abc import Callable
from contextlib import aclosing
from dataclasses import dataclass, field
from pathlib import Path
from urllib.parse import urlsplit

from .browser_control import IDLE_SECONDS
from .secure_input import ENTERED, UNCONFIRMED
from .secure_screen_protocol import ScreenStale, ScreenUnavailable, ScreenUnconfirmed

log = logging.getLogger(__name__)

MAX_FRAME_BYTES = 512 * 1024
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})
_QUALITY = 60
_RETRY_QUALITY = 30
_MAX_LIST_BYTES = 1024 * 1024        # `/json/list` 응답 한도
_MAX_MESSAGE_BYTES = 16 * 1024 * 1024  # 한 번 넘쳐도 같은 연결에서 낮은 품질로 다시 찍을 수 있게 넉넉히 받는다
_HTTP_SCHEMES = {"http": False, "https": True, "ws": False, "wss": True}
_MAX_VIEWPORT = 100_000               # 보이는 영역 한 변의 상한(CSS 픽셀)
_MAX_FRAMES = 64                      # 키패드를 찾을 프레임 수 상한
_MAX_EVENTS = 256                     # 연결 하나에 쌓아 둘 하위 프레임 붙음 알림 상한
_WHEEL_CAST_WAIT = 2 / 60             # 60Hz 기준 두 화면 주기까지만 새 합성 화면을 기다린다.
_DIGITS = frozenset("0123456789")


class _Refused(Exception):
    """조건이 맞지 않아 화면을 읽지·누르지 않는다(원인 문구는 로그에 쓰지 않는다)."""


class _NoKeypad(_Refused):
    """모든 보이는 프레임을 끝까지 읽었고 글자 숫자판이 하나도 없다(그림 숫자판을 찾아볼 수 있는 유일한 경우)."""


class _CommandError(_Refused):
    """브라우저가 명령을 지원하지 않거나 실행을 거절했다."""


@dataclass(frozen=True)
class View:
    """화면 한 장과 그 화면을 찍은 CDP 대상 페이지. `width`·`height`는 보이는 영역(CSS 픽셀)."""

    jpeg: bytes
    cdp_url: str
    target_id: str
    ws_url: str
    width: int
    height: int
    loader_id: str = ""
    focus: tuple | None = field(default=None, repr=False)

    @property
    def scroll_target(self):
        return _wheel_target(self.focus) if self.focus else None


def _endpoint(cdp_url: str) -> tuple[str, int, bool] | None:
    """CDP 주소 → (호스트, 포트, TLS). 루프백 http(s)/ws(s)가 아니면 None."""
    if not isinstance(cdp_url, str) or not cdp_url.strip():
        return None
    try:
        parts = urlsplit(cdp_url.strip())
        port = parts.port
    except ValueError:
        return None
    scheme = parts.scheme.lower()
    host = (parts.hostname or "").lower()
    if scheme not in _HTTP_SCHEMES or host not in LOOPBACK_HOSTS or parts.username or parts.password:
        return None
    secure = _HTTP_SCHEMES[scheme]
    return host, port or (443 if secure else 80), secure


def _host_header(host: str, port: int) -> str:
    return f"[{host}]:{port}" if ":" in host else f"{host}:{port}"


def _complete(raw: bytes) -> bool:
    """머리와 Content-Length만큼의 본문을 모두 받았는가. 길이가 없으면 연결이 닫힐 때까지 읽는다."""
    head, sep, body = raw.partition(b"\r\n\r\n")
    if not sep:
        return False
    for line in head.split(b"\r\n")[1:]:
        name, _, value = line.partition(b":")
        if name.strip().lower() == b"content-length":
            try:
                return len(body) >= int(value.strip())
            except ValueError:
                return False
    return False


async def _get_json(host: str, port: int, secure: bool, path: str) -> object:
    """루프백 CDP의 HTTP 목록 하나를 읽는다(프록시 환경 변수를 따르지 않는다)."""
    context = ssl.create_default_context() if secure else None
    reader, writer = await asyncio.open_connection(host, port, ssl=context, server_hostname=host if secure else None)
    try:
        writer.write((f"GET {path} HTTP/1.1\r\nHost: {_host_header(host, port)}\r\nAccept: application/json\r\n"
                      "Connection: close\r\n\r\n").encode("ascii"))
        await writer.drain()
        raw = await reader.read(_MAX_LIST_BYTES + 1)
        # Chrome 계열은 `Connection: close`를 받아도 연결을 열어 둔다. Content-Length만큼 받으면 멈춘다.
        while raw and len(raw) <= _MAX_LIST_BYTES and not _complete(raw):
            more = await reader.read(_MAX_LIST_BYTES + 1 - len(raw))
            if not more:
                break
            raw += more
    finally:
        writer.close()
        try:
            await writer.wait_closed()
        except (OSError, ssl.SSLError):
            pass
    if len(raw) > _MAX_LIST_BYTES:
        raise _Refused("list too large")
    head, sep, body = raw.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0].split()
    if not sep or len(status) < 2 or status[1] != b"200":
        raise _Refused("list status")
    if b"transfer-encoding: chunked" in head.lower():
        raise _Refused("chunked list")
    return json.loads(body.decode("utf-8"))


def _ws_ok(ws_url: object, host: str, port: int, secure: bool) -> bool:
    """디버거 주소가 같은 루프백 호스트·포트의 ws(s)인가."""
    if not isinstance(ws_url, str):
        return False
    try:
        parts = urlsplit(ws_url)
        ws_port = parts.port
    except ValueError:
        return False
    return (parts.scheme.lower() == ("wss" if secure else "ws") and (parts.hostname or "").lower() == host
            and (ws_port or (443 if secure else 80)) == port and not parts.username and not parts.password)


def _http_page(target: object) -> bool:
    if not isinstance(target, dict) or target.get("type") != "page":
        return False
    url = target.get("url")
    return isinstance(url, str) and urlsplit(url).scheme.lower() in ("http", "https")


def _pick_target(targets: object, host: str, port: int, secure: bool,
                 attached: frozenset[str] = frozenset()) -> tuple[str, str] | None:
    """`(대상 id, 디버거 주소)`. 붙어 조작 중인(`attached`) http(s) 페이지가 있으면 그중 첫 대상을, 없으면 첫 http(s) 페이지(Chrome은 최근
    활성 순)를 고른다. 고른 대상의 디버거 주소가 다른 호스트·포트면 None."""
    if not isinstance(targets, list):
        return None
    pages = [t for t in targets if _http_page(t)]
    preferred = [t for t in pages if isinstance(t.get("id"), str) and t["id"] in attached]
    for target in (preferred or pages)[:1]:
        ws_url = target.get("webSocketDebuggerUrl")
        if not _ws_ok(ws_url, host, port, secure):
            return None
        target_id = target.get("id")
        return (target_id if isinstance(target_id, str) else ""), ws_url
    return None


def _pick(targets: object, host: str, port: int, secure: bool) -> str | None:
    """첫 http(s) 페이지의 디버거 주소(붙음 정보 없이). 다른 호스트·포트면 None."""
    picked = _pick_target(targets, host, port, secure)
    return picked[1] if picked else None


def _jpeg(data: object) -> bytes | None:
    if not isinstance(data, str):
        return None
    try:
        frame = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not frame.startswith(b"\xff\xd8\xff") or not frame.endswith(b"\xff\xd9"):
        return None
    return frame


def _connect(ws_url: str, logger: logging.Logger | None = None):
    from websockets.asyncio.client import connect  # 플러그인 의존성(plugin/pyproject.toml)

    # Origin을 보내지 않고 프록시 환경 변수를 따르지 않는다(루프백 직접 연결).
    return connect(ws_url, proxy=None, compression=None, max_size=_MAX_MESSAGE_BYTES, open_timeout=None,
                   ping_interval=None, close_timeout=1, logger=logger or _quiet)


# 보안 입력 값을 싣는 연결의 로거. websockets는 로거가 DEBUG를 받으면 보낸 프레임 앞부분을 기록하므로, 이 로거는 늘 꺼 둔다.
_quiet = logging.getLogger(__name__ + ".secure")
_quiet.setLevel(logging.CRITICAL + 1)
_quiet.propagate = False


class _Conn:
    """요청·응답을 짝짓고, 호출자가 지정한 중단 알림은 내용 기록 없이 거절한다."""

    def __init__(self, ws, *, refuse_events: frozenset[str] = frozenset(), secure_input: bool = False):
        self._ws = ws
        self._refuse_events = refuse_events
        self.secure_input = secure_input
        self._next = 0
        self.attached: list[dict] = []
        self.cast: _Cast | None = None
        self.sessions: _FrameSessions | None = None

    async def frames(self) -> _FrameSessions:
        if self.sessions is None:
            sessions = _FrameSessions(self)
            await sessions.attach()
            self.sessions = sessions
        return self.sessions

    async def call(self, method: str, params: dict | None = None, session: str | None = None) -> dict:
        self._next += 1
        call_id = self._next
        message: dict = {"id": call_id, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._ws.send(json.dumps(message))
        return await self._receive(method, session, call_id)

    async def _receive(self, method=None, session=None, call_id=None):
        # 휠 직후에는 새 명령 없이 같은 수신 경로로 합성 화면과 탭 변경 알림을 처리한다.
        deadline = asyncio.get_running_loop().time() + _WHEEL_CAST_WAIT if call_id is None else None
        while True:
            if deadline is not None:
                if asyncio.get_running_loop().time() >= deadline:
                    return
                try:
                    async with asyncio.timeout_at(deadline):
                        raw = await self._ws.recv()
                except TimeoutError:
                    return
            else:
                raw = await self._ws.recv()
            reply = json.loads(raw)
            if not isinstance(reply, dict):
                continue
            if call_id is not None and reply.get("id") == call_id:
                if self.secure_input and (type(reply["id"]) is not int or reply.get("sessionId") != session):
                    raise _Refused("wrong response session")
                result = reply.get("result")
                if "error" in reply:
                    raise _CommandError("cdp error")
                if not isinstance(result, dict):
                    raise _Refused("cdp error")
                return result
            if reply.get("method") == "Page.screencastFrame" and self.cast and "sessionId" not in reply:
                params = reply["params"]
                number = params["sessionId"]
                if type(number) is not int:
                    raise _Refused("invalid cast session")
                # 같은 수신 루프에서 ACK 응답을 기다리면 다음 프레임이 재귀적으로 쌓인다.
                self._next += 1
                await self._ws.send(json.dumps({"id": self._next, "method": "Page.screencastFrameAck",
                                                "params": {"sessionId": number}}))
                # 입력 연결과 별도로 도착한 휠 전 합성 화면은 새 그림으로 쓰지 않는다.
                stamp = params.get("metadata", {}).get("timestamp", 0)
                if not self.cast.after_wheel or stamp >= self.cast.after_wheel:
                    self.cast.latest = params.get("data")
                    self.cast.latest_stamp = stamp
                    if call_id is None:
                        return
                continue
            if self._refuse_events and reply.get("method") in self._refuse_events:
                raise _Refused("cdp event")
            if reply.get("method") == "Target.attachedToTarget":
                if self.secure_input:
                    info = reply["params"]["targetInfo"]
                    if info["type"] != "iframe":
                        continue
                    if (method != "Target.setAutoAttach" or reply.get("sessionId") != session
                            or len(self.attached) >= _MAX_EVENTS):
                        raise _Refused("changed frame sessions")
                if len(self.attached) < _MAX_EVENTS:
                    self.attached.append(reply)
            elif self.secure_input and reply.get("method") == "Target.detachedFromTarget":
                if any(event["params"]["sessionId"] == reply["params"]["sessionId"] for event in self.attached):
                    raise _Refused("detached frame")


class _Cast:
    """화면 연결의 마지막 한 장만 보관한다. 정지·미지원 브라우저는 단건 캡처로 확인한다."""

    def __init__(self, binding: tuple[str, str]):
        self.binding = binding
        self.latest = None
        self.latest_stamp = 0.0
        self.supported = True
        self.cached = None
        self.state = None
        self.refresh = 0.0
        self.invalid = False
        self.after_wheel = 0.0

    def scrolled(self, started: float):
        self.cached = None
        if self.latest_stamp < started:
            self.latest = None
        self.after_wheel = started

    def invalidate(self):
        self.latest = self.cached = None
        self.invalid = True

    async def take(self, conn, state):
        if self.supported and self.after_wheel and not self.invalid and self.latest is None and self.cached is None:
            await conn._receive()
        picture, self.latest = self.latest, None
        if self.invalid or (self.cached is not None and self.state != state
                            and not _same_wheel_target(self.state, state)):
            self.invalid = False
            return None
        if picture is not None:
            return picture
        if self.state == state and time.monotonic() < self.refresh:
            return self.cached
        return None

    def save(self, state, picture):
        if self.cached is not picture:
            self.refresh = time.monotonic() + 0.5
        self.cached = picture
        self.state = state


async def _start_cast(conn: _Conn, binding: tuple[str, str], image_format: str):
    if conn.cast is None:
        conn.cast = _Cast(binding)
        options = {"format": image_format, "everyNthFrame": 1}
        if image_format == "jpeg":
            options["quality"] = _QUALITY
        try:
            await conn.call("Page.startScreencast", options)
        except _CommandError:
            # CDP 구현에 따라 스크린캐스트가 없을 수 있다.
            conn.cast.supported = False
            log.debug("브라우저 연속 캡처를 지원하지 않아 단건 캡처를 사용합니다")
    if conn.cast.binding != binding:
        raise _Refused("changed cast document")
    return conn.cast


async def _attached_pages(host: str, port: int, secure: bool) -> frozenset[str]:
    """브라우저 연결의 `Target.getTargets`에서 다른 클라이언트가 붙어 있는 http(s) 페이지 id. 읽지 못하면 빈 집합."""
    try:
        version = await _get_json(host, port, secure, "/json/version")
        ws_url = version.get("webSocketDebuggerUrl") if isinstance(version, dict) else None
        if not _ws_ok(ws_url, host, port, secure):
            return frozenset()
        async with _connect(ws_url) as ws:
            result = await _Conn(ws).call("Target.getTargets")
    except asyncio.CancelledError:
        raise
    except Exception as exc:  # noqa: BLE001 - 붙음 정보가 없으면 첫 페이지로 고른다
        log.debug("브라우저 대상 목록을 읽지 못했습니다: %s", type(exc).__name__)
        return frozenset()
    infos = result.get("targetInfos")
    if not isinstance(infos, list):
        return frozenset()
    return frozenset(info["targetId"] for info in infos
                     if isinstance(info, dict) and info.get("attached") is True and isinstance(info.get("targetId"), str)
                     and _http_page({"type": info.get("type"), "url": info.get("url")}))


async def _choose(cdp_url: str) -> tuple[tuple[str, int, bool], str, str] | None:
    endpoint = _endpoint(cdp_url)
    if endpoint is None:
        return None
    host, port, secure = endpoint
    targets = await _get_json(host, port, secure, "/json/list")
    attached = await _attached_pages(host, port, secure) if isinstance(targets, list) and targets else frozenset()
    picked = _pick_target(targets, host, port, secure, attached)
    if picked is None:
        return None
    return endpoint, picked[0], picked[1]


async def _shoot(conn: _Conn) -> bytes | None:
    for quality in (_QUALITY, _RETRY_QUALITY):
        result = await conn.call("Page.captureScreenshot",
                                 {"format": "jpeg", "quality": quality, "captureBeyondViewport": False})
        frame = _jpeg(result.get("data"))
        if frame is None:
            return None
        if len(frame) <= MAX_FRAME_BYTES:
            return frame
    return None


def _viewport(metrics: dict) -> tuple[int, int] | None:
    """`Page.getLayoutMetrics`의 보이는 영역(CSS 픽셀). `cssVisualViewport`, 없으면 `cssLayoutViewport`·`layoutViewport`."""
    for key in ("cssVisualViewport", "cssLayoutViewport", "layoutViewport"):
        box = metrics.get(key)
        if not isinstance(box, dict):
            continue
        width, height = box.get("clientWidth"), box.get("clientHeight")
        if any(isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) for v in (width, height)):
            continue
        width, height = round(width), round(height)
        if 0 < width <= _MAX_VIEWPORT and 0 < height <= _MAX_VIEWPORT:
            return width, height
    return None


async def _capture(cdp_url: str) -> bytes | None:
    chosen = await _choose(cdp_url)
    if chosen is None:
        return None
    async with _connect(chosen[2]) as ws:
        return await _shoot(_Conn(ws))


async def _capture_view(cdp_url: str) -> View | None:
    chosen = await _choose(cdp_url)
    if chosen is None or not chosen[1]:
        return None
    target_id, ws_url = chosen[1], chosen[2]
    async with _connect(ws_url) as ws:
        return await _view(_Conn(ws, secure_input=True), cdp_url, target_id, ws_url)


async def _view(conn: _Conn, cdp_url: str, target_id: str, ws_url: str, *, streaming=False) -> View | None:
    before = await _top_document(conn)
    if not before or before[0] != target_id:
        return None
    size = None if streaming else _viewport(await conn.call("Page.getLayoutMetrics"))
    if not streaming and size is None:
        return None
    focus = None
    try:
        sessions = await conn.frames()
        initial = await _input_state(conn, sessions, before)
        if streaming:
            size = _viewport({"cssVisualViewport": initial[2]})
    except _Refused:
        # 비활성 화면은 기존 조회·클릭 경로에서만 쓸 수 있다.
        if streaming:
            await _bound_tree(conn, before)
            size = _viewport(await conn.call("Page.getLayoutMetrics"))
        initial = None
    if size is None:
        return None
    cast = await _start_cast(conn, before, "jpeg") if streaming else None
    data = await cast.take(conn, initial) if cast else None
    frame = _jpeg(data)
    if frame is None or len(frame) > MAX_FRAME_BYTES:
        wheel = cast.after_wheel if cast else None
        frame = await _shoot(conn)
        if cast and frame and wheel == cast.after_wheel:
            cast.save(initial, base64.b64encode(frame).decode())
    elif cast:
        cast.save(initial, data)
    if initial is not None:
        try:
            current = await _input_state(conn, sessions, before)
            if ((initial == current or streaming and _same_wheel_target(initial, current))
                    and _viewport({"cssVisualViewport": initial[2]}) == size):
                focus = current
        except _Refused:
            pass
    if frame is None or await _top_document(conn) != before:
        return None
    return View(frame, cdp_url, target_id, ws_url, *size, before[1], focus)


class PreviewStream:
    """최초 확인한 프로필·탭에만 연결한다. 다른 탭을 대신 선택하지 않는다."""

    def __init__(self):
        self._profile = None
        self._target = None
        self._conn = None
        self._wheel_conn = None
        self._wheel_lock = asyncio.Lock()

    async def read(self, profile: str, target: tuple[str, str, str] | None = None) -> View | None:
        async def read_bound():
            cdp_url = cdp_url_for(profile)
            if not cdp_url:
                return None
            if self._target is None:
                if target is None:
                    chosen = await _choose(cdp_url)
                    if not chosen:
                        return None
                    self._target = cdp_url, chosen[1], chosen[2]
                else:
                    self._target = target
                self._profile = profile
            if profile != self._profile or (target is not None and target != self._target):
                return None
            address, tab, ws_url = self._target
            if address != cdp_url or await _bound_url(cdp_url, tab) != ws_url:
                return None
            if self._conn is None:
                self._conn = _Conn(await _connect(ws_url), secure_input=True)
            return await _view(self._conn, *self._target, streaming=True)

        view = await _guarded(read_bound(), 4.0, "브라우저 연속 화면을 읽지 못했습니다", None)
        if view is None:
            await self.close()
        return view

    def invalidate(self):
        if self._conn and self._conn.cast:
            self._conn.cast.invalidate()

    async def close(self):
        conn, self._conn = self._conn, None
        async with self._wheel_lock:
            wheel, self._wheel_conn = self._wheel_conn, None
            await asyncio.gather(*(c._ws.close() for c in (conn, wheel) if c))


async def activate_view(cdp_url: str, target_id: str, ws_url: str, loader_id: str) -> bool:
    async def activate():
        if not loader_id or await _bound_url(cdp_url, target_id) != ws_url:
            return False
        binding = target_id, loader_id
        async with _connect(ws_url) as ws:
            conn = _Conn(ws, secure_input=True)
            tree = await _bound_tree(conn, binding)
            doc, context = await _document(conn, None, tree)
            if not await _visible(conn, context):
                await _bound_tree(conn, binding)
                await conn.call("Page.bringToFront")
            current, context = await _document(conn, None, await _bound_tree(conn, binding))
            return current == doc and await _visible(conn, context) and await _top_document(conn) == binding

    return await _guarded(activate(), 4.0, "작업 탭 활성화 중단", False)


async def _guarded(work, timeout: float, what: str, default):
    try:
        async with asyncio.timeout(timeout):
            return await work
    except asyncio.CancelledError:
        raise
    except Exception as exc:  # noqa: BLE001 - 원인 문구(주소·페이지 값이 섞일 수 있음)는 남기지 않는다
        log.debug("%s: %s", what, type(exc).__name__)
        return default


async def capture(cdp_url: str, *, timeout: float = 4.0) -> bytes | None:
    """루프백 CDP 주소의 현재 페이지 JPEG(최대 `MAX_FRAME_BYTES`). 거절·실패·시간 초과·크기 초과는 None."""
    return await _guarded(_capture(cdp_url), timeout, "브라우저 화면을 읽지 못했습니다", None)


async def capture_view(cdp_url: str, *, timeout: float = 4.0) -> View | None:
    """`capture`와 같은 화면에 찍은 대상 페이지 id·디버거 주소·보이는 영역 크기를 함께 돌려준다. 실패는 None."""
    return await _guarded(_capture_view(cdp_url), timeout, "브라우저 화면을 읽지 못했습니다", None)


# -- 누르기 -----------------------------------------------------------------------------------------------------
async def _same_target(cdp_url: str, target_id: str, ws_url: str) -> bool:
    """찍은 대상 페이지가 아직 같은 디버거 주소의 페이지로 남아 있는가."""
    endpoint = _endpoint(cdp_url)
    if endpoint is None or not target_id or not _ws_ok(ws_url, *endpoint):
        return False
    targets = await _get_json(*endpoint, "/json/list")
    return isinstance(targets, list) and any(
        isinstance(t, dict) and t.get("id") == target_id and t.get("type") == "page"
        and t.get("webSocketDebuggerUrl") == ws_url for t in targets)


async def _press(conn: _Conn, x: float, y: float) -> None:
    for kind, buttons in (("mousePressed", 1), ("mouseReleased", 0)):
        await conn.call("Input.dispatchMouseEvent", {"type": kind, "x": x, "y": y, "button": "left",
                                                     "buttons": buttons, "clickCount": 1})


async def _click(cdp_url: str, target_id: str, ws_url: str, x: float, y: float, loader_id: str) -> bool:
    if not await _same_target(cdp_url, target_id, ws_url):
        return False
    async with _connect(ws_url) as ws:
        conn = _Conn(ws, secure_input=bool(loader_id))
        if loader_id:
            tree = await _bound_tree(conn, (target_id, loader_id))
            _, context = await _document(conn, None, tree)
            if not await _visible(conn, context) or await _top_document(conn) != (target_id, loader_id):
                return False
        await _press(conn, x, y)
    return True


def _finite(value: object) -> bool:
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


def _point(x: object, y: object) -> bool:
    return all(_finite(v) and v >= 0 for v in (x, y))


async def click(cdp_url: str, target_id: str, ws_url: str, x: float, y: float, *, loader_id: str = "",
                timeout: float = 4.0) -> bool:
    """대상 페이지가 남아 있으면 CSS 픽셀 `(x, y)`에 왼쪽 단추 누름·뗌 한 번. 대상 없음·실패·시간 초과는 False."""
    if not _point(x, y):
        return False
    return await _guarded(_click(cdp_url, target_id, ws_url, x, y, loader_id), timeout, "브라우저를 누르지 못했습니다", False)


# 숫자 키패드 찾기. 숫자 값은 식에 넣지 않고, 프레임마다 숫자별 가운데 좌표 표만 받아 서버가 고른다.
_KEYPAD_SCAN = r"""(identify => {
  const vw = window.innerWidth, vh = window.innerHeight;
  const pressable = (el, style) => {
    const tag = el.tagName;
    if (tag === 'BUTTON') return true;
    if (tag === 'A') return !identify;
    if (tag === 'INPUT') { const t = (el.getAttribute('type') || '').toLowerCase(); return t === 'button' || t === 'submit'; }
    if ((el.getAttribute('role') || '').toLowerCase() === 'button') return true;
    if (identify) return false;
    if (el.hasAttribute('onclick')) return true;
    return style.cursor === 'pointer';
  };
  const label = (el) => el.tagName === 'INPUT' ? (el.value || '') : (el.innerText || '');
  const roots = [document], found = [], hits = new Set();
  for (let i = 0; i < roots.length && i < 256; i++) {
    for (const el of roots[i].querySelectorAll('*')) {
      if (el.shadowRoot) roots.push(el.shadowRoot);
      if (el.tagName === 'INPUT' && !pressable(el)) continue;
      if (identify && (!pressable(el) || el.matches(':disabled,[aria-disabled="true"]') ||
                       !el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true}))) continue;
      const raw = el.tagName === 'INPUT' ? (el.value || '') : (el.textContent || '');
      if (!/^\s*[0-9]\s*$/.test(raw)) continue;
      const text = label(el).trim();
      if (!/^[0-9]$/.test(text) || el.disabled) continue;
      const style = getComputedStyle(el);
      if (!pressable(el, style) || style.visibility !== 'visible' || style.display === 'none' || parseFloat(style.opacity) === 0) continue;
      const r = el.getBoundingClientRect();
      if (!(r.width > 0 && r.height > 0)) continue;
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      if (!(cx >= 0 && cy >= 0 && cx < vw && cy < vh)) continue;
      const root = el.getRootNode();
      const hit = (typeof root.elementFromPoint === 'function' ? root : document).elementFromPoint(cx, cy);
      if (!hit || !(hit === el || el.contains(hit))) continue;
      found.push([el, text, cx, cy]);
      hits.add(el);
    }
  }
  if (identify && roots.length > 256) return null;
  const out = {};
  let group;
  for (const [el, text, cx, cy] of found) {
    let up = el.parentElement, inner = false;
    while (up) { if (hits.has(up)) { inner = true; break; } up = up.parentElement; }
    if (inner) continue;
    if (identify) {
      if (group && group !== el.parentNode) return null;
      group = el.parentNode;
    }
    (out[text] = out[text] || []).push(identify ? [cx, cy, identify(el, text, cx, cy)] : [cx, cy]);
  }
  return out;
})"""
_KEYPAD_JS = _KEYPAD_SCAN + "()"
# 버튼이 같은 자리에 새로 생기거나 문서가 바뀌어도 다른 표지가 붙는다. 노드를 붙잡아 두지 않는다.
_IDENTIFY_JS = r"""((el, text, cx, cy) => {
  const ids = globalThis.hejoButtons ??= new WeakMap();
  const old = ids.get(el);
  if (!old || old.text !== text || old.cx !== cx || old.cy !== cy) {
    ids.set(el, {id: crypto.getRandomValues(new Uint32Array(4)).join('-'), text, cx, cy});
  }
  return ids.get(el).id;
})"""
_SECURE_KEYPAD_JS = _KEYPAD_SCAN + _IDENTIFY_JS

# 그림 숫자판(`a.pad-key`) 찾기. 프레임마다 그림 키의 [가운데 x, y, 표지, 그림 지문, 내부 상자 x, y, 너비, 높이] 목록을 받는다.
# 이동 링크·숨은 키·글자가 있는 기능 키·그림이 없는 빈 칸은 빼고, 겹친 키·가린 키·화면 밖 키·읽을 수 없는 그림이 하나라도
# 있으면 null(거절)이다. 그림 지문은 같은 노드의 그림이 바뀌면 달라지고, 바뀌면 표지도 새로 붙는다.
_PICTURE_SCAN = r"""(identify => {
  const vw = window.innerWidth, vh = window.innerHeight;
  const roots = [document], found = [];
  for (let i = 0; i < roots.length && i < 256; i++) {
    for (const el of roots[i].querySelectorAll('*')) {
      if (el.shadowRoot) roots.push(el.shadowRoot);
      if (el.matches('a.pad-key')) found.push(el);
    }
  }
  if (roots.length > 256) return null;
  const props = ['background-image', 'background-position', 'background-size', 'background-repeat',
                 'background-origin', 'background-clip', 'background-color', 'mask-image', 'content', 'color',
                 'opacity', 'filter', 'transform', 'visibility', 'display', 'object-fit', 'object-position',
                 'clip-path'];
  const picture = key => {
    const parts = [key.innerHTML];
    let drawn = false;
    for (const el of [key, ...key.querySelectorAll('*')]) {
      for (const pseudo of [null, '::before', '::after']) {
        const s = getComputedStyle(el, pseudo);
        if (pseudo && (s.content === 'none' || s.content === 'normal')) continue;
        if (/url\(/.test(s.backgroundImage) || /url\(/.test(s.maskImage || '')) drawn = true;
        parts.push(props.map(p => s.getPropertyValue(p)).join('\u0001'));
      }
      const tag = el.tagName.toUpperCase();
      if (tag === 'IMG') {
        if (!el.complete || !el.naturalWidth) return null;
        parts.push(el.currentSrc);
        drawn = true;
      } else if (tag === 'CANVAS') {
        try { parts.push(el.toDataURL()); } catch { return null; }
        drawn = true;
      } else if (tag === 'VIDEO' || tag === 'IFRAME' || tag === 'OBJECT' || tag === 'EMBED') {
        return null;
      } else if (el.namespaceURI === 'http://www.w3.org/2000/svg') {
        drawn = true;
      }
    }
    const text = parts.join('\u0002');
    return !drawn ? '' : text.length > 262144 ? null : text;
  };
  const out = [];
  for (const el of found) {
    if (found.some(other => other !== el && other.contains(el))) return null;
    const href = (el.getAttribute('href') ?? '').trim();
    if (href && href !== '#' && !/^javascript:/i.test(href)) continue;
    if (el.matches('[aria-disabled="true"]') ||
        !el.checkVisibility({checkOpacity:true, checkVisibilityCSS:true})) continue;
    if ((el.innerText || '').trim() || el.querySelector('input,select,textarea,button')) continue;
    const image = picture(el);
    if (image === null) return null;
    if (!image) continue;
    const r = el.getBoundingClientRect();
    if (!(r.width > 0 && r.height > 0)) continue;
    const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    if (!(cx >= 0 && cy >= 0 && cx < vw && cy < vh)) return null;
    const root = el.getRootNode();
    const hit = (typeof root.elementFromPoint === 'function' ? root : document).elementFromPoint(cx, cy);
    if (!hit || !(hit === el || el.contains(hit))) return null;
    const inner = el.clientWidth > 0 && el.clientHeight > 0
      ? [r.left + el.clientLeft, r.top + el.clientTop, el.clientWidth, el.clientHeight]
      : [r.left, r.top, r.width, r.height];
    out.push([cx, cy, identify(el, image, cx, cy), image, ...inner]);
  }
  return out;
})"""
_PICTURE_JS = _PICTURE_SCAN + _IDENTIFY_JS


def _frames(tree: object, *, strict: bool = False) -> dict[str, dict]:
    ids: dict[str, dict] = {}
    stack = [tree]
    while stack and len(ids) < _MAX_FRAMES:
        node = stack.pop()
        frame = node.get("frame") if isinstance(node, dict) else None
        fid = frame.get("id") if isinstance(frame, dict) else None
        children = node.get("childFrames", []) if isinstance(node, dict) else None
        if strict and (not isinstance(fid, str) or not fid or fid in ids or not isinstance(children, list)):
            raise _Refused("invalid frame tree")
        if isinstance(fid, str):
            ids[fid] = frame
        if isinstance(children, list):
            stack.extend(reversed(children))
    if strict and (stack or not ids):
        raise _Refused("incomplete frame tree")
    return ids


async def _owner_origin(conn: _Conn, session: str | None, frame_id: str) -> tuple[float, float] | None:
    """하위 프레임을 담은 iframe 요소의 내용 상자 왼쪽 위(그 세션의 최상위 보이는 영역 기준). 상자가 없으면(숨은 iframe 등) None:
    보이지 않는 프레임의 버튼은 누를 수 없으므로 그 프레임은 건너뛴다."""
    try:
        owner = await conn.call("DOM.getFrameOwner", {"frameId": frame_id}, session)
        node = owner.get("backendNodeId")
        if isinstance(node, bool) or not isinstance(node, int):
            return None
        model = (await conn.call("DOM.getBoxModel", {"backendNodeId": node}, session)).get("model")
    except _Refused:
        return None
    quad = model.get("content") if isinstance(model, dict) else None
    if not isinstance(quad, list) or len(quad) != 8 or not all(_finite(v) for v in quad):
        return None
    return min(quad[0::2]), min(quad[1::2])


class _FrameSessions:
    """한 연결에서만 유효한 별도 프로세스 프레임(OOPIF) 세션과 부모 관계."""

    def __init__(self, conn: _Conn):
        self._conn = conn
        self._sessions: dict[str, tuple[str | None, str]] = {}   # 하위 세션 → (부모 세션, 그 세션의 최상위 프레임 id)

    async def attach(self) -> None:
        pending: list[str | None] = [None]
        while pending:
            session = pending.pop()
            seen = len(self._conn.attached)
            await self._conn.call("Target.setAutoAttach", {"autoAttach": True, "waitForDebuggerOnStart": False,
                                                           "flatten": True}, session)
            for event in self._conn.attached[seen:]:
                params = event.get("params")
                info = params.get("targetInfo") if isinstance(params, dict) else None
                child = params.get("sessionId") if isinstance(params, dict) else None
                if (not isinstance(info, dict) or info.get("type") != "iframe" or not isinstance(child, str)
                        or not isinstance(info.get("targetId"), str) or child in self._sessions
                        or len(self._sessions) >= _MAX_FRAMES):
                    if self._conn.secure_input:
                        raise _Refused("incomplete frame sessions")
                    continue
                if self._conn.secure_input and (not child or not info["targetId"] or
                        any(root == info["targetId"] for _, root in self._sessions.values())):
                    raise _Refused("ambiguous frame sessions")
                parent = event.get("sessionId") if isinstance(event.get("sessionId"), str) else None
                self._sessions[child] = (parent, info["targetId"])
                pending.append(child)

    def child(self, session: str | None, frame_id: str) -> str | None:
        children = [sid for sid, (_, root) in self._sessions.items() if root == frame_id]
        if not children:
            return None
        if len(children) != 1 or self._sessions[children[0]][0] != session:
            raise _Refused("ambiguous frame session")
        return children[0]


@dataclass(frozen=True)
class _Button:
    frame: str
    session: str | None
    context: int
    marker: str
    x: float
    y: float


class _Keypad(_FrameSessions):
    """대상 페이지(교차 출처 하위 프레임 포함)의 숫자 버튼 좌표를 찾는다."""

    _script = _SECURE_KEYPAD_JS   # 보안 입력에서 프레임마다 돌릴 식
    _shape: type = dict           # 그 식이 돌려줄 값의 형태

    def __init__(self, conn: _Conn):
        super().__init__(conn)
        self._worlds: dict[tuple[str | None, str], int] = {}
        self.frames: dict[str, tuple[str | None, dict]] = {}
        self.layout: dict = {}
        self.buttons: dict[str, _Button] | None = {} if conn.secure_input else None

    async def _origin(self, session: str | None) -> tuple[float, float] | None:
        """그 세션 최상위 프레임의 왼쪽 위(대상 페이지 보이는 영역 기준). 중간에 보이지 않는 iframe이 있으면 None."""
        x = y = 0.0
        depth = 0
        while session is not None:
            parent, root_frame = self._sessions[session]
            origin = await _owner_origin(self._conn, parent, root_frame)
            if origin is None:
                return None
            x, y, session = x + origin[0], y + origin[1], parent
            depth += 1
            if depth > _MAX_FRAMES:
                raise _Refused("frame depth")
        return x, y

    async def _scan_frame(self, session: str | None, frame_id: str) -> dict:
        key = (session, frame_id)
        if key not in self._worlds:
            world = await self._conn.call("Page.createIsolatedWorld", {"frameId": frame_id, "worldName": "hejo_keypad"},
                                          session)
            context = world.get("executionContextId")
            if isinstance(context, bool) or not isinstance(context, int):
                raise _Refused("world")
            self._worlds[key] = context
        script = _KEYPAD_JS if self.buttons is None else self._script
        shape = dict if self.buttons is None else self._shape
        result = await self._conn.call("Runtime.evaluate", {"expression": script, "contextId": self._worlds[key],
                                                            "returnByValue": True, "silent": True}, session)
        value = result.get("result")
        if "exceptionDetails" in result or not isinstance(value, dict) or not isinstance(value.get("value"), shape):
            raise _Refused("keypad script")
        return value["value"]

    async def _layouts(self):
        """보이는 프레임마다 `(프레임 id, 세션, 최상위 보이는 영역 기준 왼쪽, 위, 식 결과)`를 차례로 낸다."""
        if self.buttons is not None:
            self.buttons.clear()
            self.frames.clear()
        oopif_frames = {root for _parent, root in self._sessions.values()}
        frames = 0
        for session in [None, *self._sessions]:
            base = await self._origin(session)
            if base is None:
                continue
            tree = (await self._conn.call("Page.getFrameTree", None, session)).get("frameTree")
            ids = _frames(tree, strict=self.buttons is not None)
            for index, frame_id in enumerate(ids):
                if index and frame_id in oopif_frames:
                    continue  # 다른 프로세스 프레임은 자기 세션에서 읽는다(두 번 세지 않는다)
                if self.buttons is not None:
                    if frame_id in self.frames or index == 0 and session and self._sessions[session][1] != frame_id:
                        raise _Refused("unexpected frame")
                    self.frames[frame_id] = (session, ids[frame_id])
                frames += 1
                if frames > _MAX_FRAMES:
                    raise _Refused("too many frames")
                offset = (0.0, 0.0) if index == 0 else await _owner_origin(self._conn, session, frame_id)
                if offset is None:
                    continue
                left, top = base[0] + offset[0], base[1] + offset[1]
                yield frame_id, session, left, top, await self._scan_frame(session, frame_id)

    async def scan(self) -> dict[str, list[tuple[float, float]]]:
        """숫자 → 최상위 보이는 영역 기준 가운데 좌표 목록."""
        found: dict[str, list[tuple[float, float]]] = {}
        async with aclosing(self._layouts()) as layouts:
            async for frame_id, session, left, top, layout in layouts:
                if layout and self.buttons is not None:
                    if self.buttons:
                        raise _Refused("multiple keypad frames")
                    self.layout = layout
                for digit, points in layout.items():
                    if digit not in _DIGITS or not isinstance(points, list):
                        raise _Refused("keypad shape")
                    if self.buttons is not None and len(points) != 1:
                        raise _Refused("ambiguous digit")
                    for point in points:
                        count = 2 if self.buttons is None else 3
                        if not isinstance(point, list) or len(point) != count or not _point(*point[:2]):
                            raise _Refused("keypad shape")
                        x, y = left + point[0], top + point[1]
                        found.setdefault(digit, []).append((x, y))
                        if self.buttons is not None:
                            if not isinstance(point[2], str) or not point[2]:
                                raise _Refused("button identity")
                            self.buttons[digit] = _Button(frame_id, session, self._worlds[session, frame_id],
                                                          point[2], x, y)
        return found


_PICTURE_KEYS = 10                    # 그림 숫자판의 키 수
_PICTURE_CELLS = frozenset({(r, c) for r in range(3) for c in range(3)} | {(3, 1)})
_MAX_PICTURE_SIDE = 256               # 키 그림 한 변(픽셀) 상한
_MAX_PICTURE_BYTES = 64 * 1024        # 키 그림 하나(PNG) 상한
_MAX_PICTURE_JSON = 1024 * 1024       # 키 목록 JSON 전체 상한
_MAX_PICTURE_PRESSES = 64             # 한 번에 누를 수 있는 키 수 상한(서버는 여섯 개만 받는다)


def _clusters(values: list[float], tolerance: float) -> list[int] | None:
    """값마다 몇 번째 무리인지. 무리 안 폭이 `tolerance` 이하이고 무리 사이가 그 두 배 이상 떨어질 때만 구분한다."""
    order = sorted(range(len(values)), key=values.__getitem__)
    groups: list[list[int]] = []
    for i in order:
        if groups and values[i] - values[groups[-1][0]] <= tolerance:
            groups[-1].append(i)
        elif groups and values[i] - values[groups[-1][-1]] < 2 * tolerance:
            return None
        else:
            groups.append([i])
    labels = [0] * len(values)
    for number, group in enumerate(groups):
        for i in group:
            labels[i] = number
    return labels


def _grid(boxes: list[tuple[float, float, float, float]]) -> list[tuple[int, int]] | None:
    """키 가운데·크기 `(x, y, 너비, 높이)` → `(줄, 칸)`. 3열에 첫 세 줄이 가득하고 마지막 줄은 가운데만 있을 때만."""
    if len(boxes) != _PICTURE_KEYS or not all(_finite(v) for box in boxes for v in box):
        return None
    size = min(min(w, h) for _x, _y, w, h in boxes)
    if not size > 0:
        return None
    tolerance = size / 4
    columns = _clusters([b[0] for b in boxes], tolerance)
    rows = _clusters([b[1] for b in boxes], tolerance)
    if columns is None or rows is None or max(columns) != 2 or max(rows) != 3:
        return None
    cells = list(zip(rows, columns))
    if len(set(cells)) != _PICTURE_KEYS or set(cells) != _PICTURE_CELLS:
        return None
    return cells


class _PictureKeypad(_Keypad):
    """그림 숫자판(`a.pad-key` 그림 키 열 개)을 찾는다. 버튼 번호는 줄·칸 순서(0~9)다."""

    _script = _PICTURE_JS
    _shape = list

    def __init__(self, conn: _Conn, sessions: _FrameSessions | None = None):
        super().__init__(conn)
        if sessions is not None:
            self._sessions = sessions._sessions  # 같은 연결에서 이미 붙인 프레임 세션을 그대로 쓴다
        self.layout: list = []
        self.keys: dict[int, tuple] = {}   # 번호 → (줄, 칸, 지역 x, 지역 y, 그림 지문 요약, 최상위 기준 내부 상자)

    async def scan(self) -> None:
        self.keys = {}
        entries = None
        async with aclosing(self._layouts()) as layouts:
            async for frame_id, session, left, top, layout in layouts:
                if not layout:
                    continue
                if entries is not None:
                    raise _Refused("multiple picture frames")
                entries = (frame_id, session, left, top, layout)
        if entries is None:
            raise _Refused("missing picture keypad")
        frame_id, session, left, top, layout = entries
        if len(layout) != _PICTURE_KEYS:
            raise _Refused("picture key count")
        boxes, images = [], []
        for entry in layout:
            if (not isinstance(entry, list) or len(entry) != 8 or not _point(*entry[:2])
                    or not isinstance(entry[2], str) or not entry[2] or not isinstance(entry[3], str) or not entry[3]
                    or not all(_finite(v) for v in entry[4:]) or not (entry[6] > 0 and entry[7] > 0)):
                raise _Refused("picture key shape")
            boxes.append((entry[0], entry[1], entry[6], entry[7]))
            images.append(hashlib.sha256(entry[3].encode("utf-8", "surrogatepass")).hexdigest())
        cells = _grid(boxes)
        if cells is None or len(set(images)) != _PICTURE_KEYS:
            raise _Refused("ambiguous picture keypad")
        self.layout = layout
        context = self._worlds[session, frame_id]
        for index, (entry, cell, image) in enumerate(sorted(zip(layout, cells, images), key=lambda item: item[1])):
            self.buttons[index] = _Button(frame_id, session, context, entry[2], left + entry[0], top + entry[1])
            box = (left + entry[4], top + entry[5], float(entry[6]), float(entry[7]))
            self.keys[index] = (*cell, entry[0], entry[1], image, box)


def _only(found: dict[str, list[tuple[float, float]]], digit: str, width: int, height: int) -> tuple[float, float] | None:
    """그 숫자의 버튼이 정확히 하나이고 최상위 보이는 영역 안이면 그 가운데."""
    points = found.get(digit, [])
    if len(points) != 1 or not (points[0][0] < width and points[0][1] < height):
        return None
    return points[0]


KEYPAD_NOT_FOUND = 0


async def _press_digits(cdp_url: str, target_id: str, ws_url: str, digits: str, width: int, height: int) -> int | None:
    if not await _same_target(cdp_url, target_id, ws_url):
        return None
    async with _connect(ws_url) as ws:
        conn = _Conn(ws)
        keypad = _Keypad(conn)
        try:
            await keypad.attach()
            found = await keypad.scan()
        except _Refused:
            return KEYPAD_NOT_FOUND  # 읽지 못한 프레임이 있으면 중복을 가릴 수 없다(아무것도 누르지 않는다)
        if any(_only(found, digit, width, height) is None for digit in set(digits)):
            return KEYPAD_NOT_FOUND
        for index, digit in enumerate(digits):
            if index:
                # 누를 때마다 자리를 바꾸는 키패드가 있어 매번 다시 찾는다. 중간에 사라지면 화면이 바뀐 것이다.
                found = await keypad.scan()
            point = _only(found, digit, width, height)
            if point is None:
                return None
            await _press(conn, *point)
        return len(digits)


async def press_digits(cdp_url: str, target_id: str, ws_url: str, digits: str, width: int, height: int, *,
                       timeout: float = 8.0) -> int | None:
    """대상 페이지에서 숫자마다 정확히 하나인 숫자 버튼을 차례로 누른다. 누른 수, 찾지 못하면 아무것도 누르지 않고
    `KEYPAD_NOT_FOUND`(0), 대상 없음·실패·시간 초과·도중 변경은 None. 숫자·좌표는 로그에 쓰지 않는다."""
    if not isinstance(digits, str) or not digits or not set(digits) <= _DIGITS:
        return None
    return await _guarded(_press_digits(cdp_url, target_id, ws_url, digits, width, height), timeout,
                          "브라우저 숫자 버튼을 누르지 못했습니다", None)


# -- 보안 입력 -----------------------------------------------------------------------------------------------------
STALE = "stale"
REJECTED = "rejected"
SECURE_KEYPAD_NOT_FOUND = "keypad_not_found"

# 문서마다 격리 세계에서 초점이 있는 한 요소만 얻는다. iframe 경계는 CDP에서 따라간다.
_ACTIVE_JS = r"""
  const active = () => {
    let el = document.activeElement;
    for (let depth = 0; el && depth < 32; depth++) {
      const inner = el.shadowRoot && el.shadowRoot.activeElement;
      if (!inner) return el;
      el = inner;
    }
    return null;
  };
"""
_FOCUS_JS = "(() => {" + _ACTIVE_JS + " return active(); })()"
_USABLE_JS = _ACTIVE_JS + r"""
  const usable = () => {
    if (!this.isConnected || this.ownerDocument !== document || active() !== this) return false;
    if (this.tagName !== 'INPUT' && this.tagName !== 'TEXTAREA') return this.isContentEditable === true;
    const types = ['text', 'tel', 'number', 'email', 'password', 'search', 'url'];
    return !this.matches(':disabled') && !this.readOnly && (this.tagName === 'TEXTAREA' || types.includes(this.type));
  };
"""
_USABLE_FN = "function () {" + _USABLE_JS + "return usable(); }"

# 값은 이 동기 호출의 인자 하나로만 넘긴다. beforeinput 핸들러가 상태를 바꿀 수 있어
# 호출 전후에 같은 요소, 원래 값과 선택 범위를 검사한다.
# 고정한 요소가 `maxlength=1`이고 같은 폼에서 DOM 순서로 이어진 `maxlength=1` 칸이 N(2 이상)개면 값의 길이가
# N일 때만 칸마다 한 글자씩 같은 검사로 넣는다. 길이가 다르면 아무것도 넣지 않는다(rejected).
# 비밀번호 칸이 아니면 쓴 직후 그 요소에 `-webkit-text-security: disc`를 걸어 화면 캡처에 값이 보이지 않게 한다.
_INSERT_FN = "function (value) {" + _USABLE_JS + r"""
  const types = ['text', 'tel', 'number', 'email', 'password', 'search', 'url'];
  // 초점과 무관한 편집 가능 여부(분리 입력칸의 나머지 칸).
  const editable = el => {
    if (!el.isConnected || el.ownerDocument !== document) return false;
    if (el.tagName !== 'INPUT' && el.tagName !== 'TEXTAREA') return el.isContentEditable === true;
    return !el.matches(':disabled') && !el.readOnly && (el.tagName === 'TEXTAREA' || types.includes(el.type));
  };
  const mask = (el, type) => {
    if (el.tagName === 'INPUT' && type === 'password') return;
    el.style.setProperty('-webkit-text-security', 'disc', 'important');
  };
  // ok: 쓰기 전과 쓴 직후의 검사, after: input 이벤트 뒤의 검사(분리 입력칸은 사이트가 그 사이 초점을 옮길 수 있다).
  const put = (el, value, ok, after = ok) => {
    if (!ok()) return 'stale';
    const focused = document.hasFocus();
    const rich = !el.matches('input,textarea');
    const read = () => rich ? el.textContent : el.value;
    const original = read();
    const type = el.type;
    const whole = el.tagName === 'INPUT' && ['email','number'].includes(type);
    // 선택 범위를 알 수 없는 칸은 비어 있을 때만 허용한다. 잘못된 숫자를 대입하면
    // 브라우저 콘솔에 값이 출력될 수 있으므로 대입 전 문법과 유한성을 검사한다.
    const multiple = el.multiple;
    if (whole && (original !== '' || el.validity.badInput)) return 'rejected';
    if (type === 'number' && (!/^-?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(value) ||
                              !Number.isFinite(Number(value)))) return 'rejected';
    if (type === 'email' && (multiple ? value.split(',') : [value]).some(v => v.trim() !== v)) return 'rejected';
    const selection = () => {
      if (!ok() || (focused && !document.hasFocus()) || el.type !== type ||
          el.multiple !== multiple || read() !== original) return null;
      if (whole) return el.validity.badInput ? null : {start:0, end:0};
      if (!rich) {
        const start = el.selectionStart, end = el.selectionEnd;
        if (!Number.isInteger(start) || !Number.isInteger(end)) return null;
        return {start, end};
      }
      const sel = window.getSelection();
      if (sel.rangeCount !== 1) return null;
      const range = sel.getRangeAt(0).cloneRange();
      const node = range.startContainer;
      // 여러 요소를 삭제하면 사용자 정의 요소의 콜백이 삽입 도중 실행될 수 있다.
      if (!el.contains(node) || node !== range.endContainer ||
          (node !== el && (!node.parentElement?.isContentEditable || node.nodeType !== Node.TEXT_NODE)) ||
          (!range.collapsed && node === el)) return null;
      const prefix = document.createRange();
      prefix.selectNodeContents(el);
      prefix.setEnd(node, range.startOffset);
      const start = prefix.toString().length;
      return {start, end:start + range.toString().length, range, node, offset:range.startOffset};
    };
    const fits = ({start, end}) => rich || el.maxLength < 0 ||
        original.length - (end - start) + value.length <= el.maxLength;
    const first = selection();
    if (!first) return 'stale';
    if (!fits(first)) return 'rejected';
    const options = {bubbles:true, composed:true, inputType:'insertText'};
    const dispatch = event => {
      let received = false;
      const observe = e => { if (e === event) received = true; };
      el.addEventListener(event.type, observe);
      try {
        return el.dispatchEvent(event) && received;
      } finally {
        el.removeEventListener(event.type, observe);
      }
    };
    if (!dispatch(new InputEvent('beforeinput', {...options, cancelable:true}))) return 'unconfirmed';
    const next = selection();
    if (!next || first.start !== next.start || first.end !== next.end ||
        first.node !== next.node || first.offset !== next.offset) return 'stale';
    if (!fits(next)) return 'rejected';
    const {start, end, range} = next;
    const expected = original.slice(0, start) + value + original.slice(end);
    if (rich) {
      range.deleteContents();
      const text = document.createTextNode(value);
      range.insertNode(text);
      window.getSelection().collapse(text, value.length);
    } else if (whole) {
      el.value = value;
    } else {
      el.setRangeText(value, start, end, 'end');
    }
    mask(el, type);
    if (read() !== expected || !ok()) return 'unconfirmed';
    const done = dispatch(new InputEvent('input', options)) && after() && read() === expected;
    if (el.isConnected) mask(el, type);
    return done ? 'entered' : 'unconfirmed';
  };
  if (!usable()) return 'stale';
  let boxes = [this];
  if (this.tagName === 'INPUT' && this.maxLength === 1) {
    const all = [...this.getRootNode().querySelectorAll('input')]
      .filter(el => el.type !== 'hidden' && el.form === this.form);
    let start = all.indexOf(this), end = start;
    if (start < 0) return 'stale';
    while (start > 0 && all[start - 1].maxLength === 1) start--;
    while (end + 1 < all.length && all[end + 1].maxLength === 1) end++;
    boxes = all.slice(start, end + 1);
  }
  if (boxes.length === 1) return put(this, value, usable);
  const chars = [...value];
  if (chars.length !== boxes.length || chars.some(c => c.length !== 1) ||
      boxes.some(el => !editable(el) || el.maxLength !== 1 || el.value !== '')) return 'rejected';
  for (let i = 0; i < boxes.length; i++) {
    const el = boxes[i];
    // 첫 칸이 고정한 요소면 쓰기까지 초점을 확인한다. input 이벤트 뒤와 이후 칸은 사이트가 초점을 옮길 수 있어
    // 편집 가능 여부만 본다.
    const box = () => editable(el) && el.maxLength === 1;
    const result = put(el, chars[i], el === this && i === 0 ? usable : box, box);
    if (result !== 'entered') return i === 0 && (result === 'stale' || result === 'rejected') ? result : 'unconfirmed';
  }
  return boxes.every((el, i) => editable(el) && el.value === chars[i]) ? 'entered' : 'unconfirmed';
}"""

# 중앙에 겹친 자식 노드에서 스캔 당시의 실제 버튼까지 올라간다.
_BUTTON_FN = r"""function (marker) {
  let button = this;
  const ids = globalThis.hejoButtons;
  while (button && ids.get(button)?.id !== marker) button = button.parentElement;
  return button;
}"""

# 응답이 끊겨도 관찰만 끝난다. 변화가 없어도 두 번째 표본을 얻도록 관찰자를 새로 만든다.
_VISIBILITY_FN = r"""function () {
  const delay = 100; // trackVisibility 최소 간격(ms)
  const limit = 1000;
  const deadline = performance.now() + limit;
  return new Promise(resolve => {
    let observer, next, first, closed = false;
    const timeout = setTimeout(() => finish(false), limit);
    function finish(ok) {
      if (closed) return;
      closed = true;
      clearTimeout(timeout);
      clearTimeout(next);
      observer?.disconnect();
      resolve(ok);
    }
    const sample = () => {
      if (closed || performance.now() >= deadline) return finish(false);
      try {
        observer = new IntersectionObserver((entries, source) => {
          if (closed) return;
          source.disconnect();
          const entry = entries[0];
          if (source !== observer || entries.length !== 1 || entry.target !== this || !this.isConnected ||
              entry.isVisible !== true || !entry.isIntersecting || entry.intersectionRatio !== 1 ||
              !Number.isFinite(entry.time) || performance.now() >= deadline) return finish(false);
          if (first !== undefined) return finish(entry.time - first >= delay);
          first = entry.time;
          next = setTimeout(sample, delay);
        }, {trackVisibility: true, threshold: 1, delay});
        if (observer.trackVisibility !== true) return finish(false);
        observer.observe(this);
      } catch {
        finish(false);
      }
    };
    sample();
  });
}"""

# 좌표에 단순히 원점을 더할 수 있는 프레임만 허용한다. 격리된 부모 세션과 동기 검사에서 공유한다.
_FRAME_POINT_JS = r"""(frame, view, x, y) => {
  if (!frame.isConnected || !frame.contentWindow || frame.getRootNode() !== view.document) return null;
  for (let el = frame; el; el = el.parentElement) {
    const style = view.getComputedStyle(el);
    if (style.zoom !== '1' || style.transform !== 'none' || style.translate !== 'none' ||
        style.rotate !== 'none' || style.scale !== 'none' || style.perspective !== 'none' ||
        style.offsetPath !== 'none') return null;
  }
  const r = frame.getBoundingClientRect(), style = view.getComputedStyle(frame);
  x += r.left + parseFloat(style.borderLeftWidth) + parseFloat(style.paddingLeft);
  y += r.top + parseFloat(style.borderTopWidth) + parseFloat(style.paddingTop);
  if (!(x >= 0 && y >= 0 && x < view.innerWidth && y < view.innerHeight) ||
      view.document.elementFromPoint(x, y) !== frame) return null;
  return [x, y];
}"""
_FRAME_POINT_FN = "function (x, y) { return (" + _FRAME_POINT_JS + ")(this, window, x, y); }"


def _click_fn(scan: str, *, prevented_ok: bool = False) -> str:
    """누르기 직전에 같은 동기 호출 안에서 숫자판 전체(`scan`)·프레임 위치를 다시 확인하고 그 요소만 누르는 함수.
    `prevented_ok`면 그 요소에서 클릭 이벤트가 관측된 것만으로 전달로 본다(그림 키 링크는 사이트가 기본 동작을
    막는 것이 보통이라 `defaultPrevented`가 수락 여부를 말해 주지 않는다)."""
    accepted = "clicks === 1" if prevented_ok else "clicks === 1 && !event.defaultPrevented"
    return "function (layout, marker, depth, external, expected) {" + r"""
  if (!this.isConnected || this.ownerDocument !== document || this.matches(':disabled') ||
      globalThis.hejoButtons.get(this)?.id !== marker) return 'stale';
  const current = """ + scan + r""";
  if (JSON.stringify(current) !== JSON.stringify(layout)) return 'stale';
  // 같은 출처 구간은 마지막 히트 검사와 누름 사이에 제어를 넘기지 않는다.
  try {
    const framePoint = """ + _FRAME_POINT_JS + r""";
    let view = window;
    const point = globalThis.hejoButtons.get(this);
    let x = point.cx, y = point.cy;
    if (this.getRootNode() !== document) return 'stale';
    for (let i = 0; i < depth; i++) {
      const frame = view.frameElement;
      if (!frame || frame.contentWindow !== view || frame.contentDocument !== view.document) return 'stale';
      view = view.parent;
      const parentPoint = framePoint(frame, view, x, y);
      if (!parentPoint) return 'stale';
      [x, y] = parentPoint;
    }
    if (x !== expected[0] || y !== expected[1]) return 'stale';
    if (external ? view === view.top || view.frameElement !== null : view !== view.top) return 'stale';
  } catch {
    return 'stale';
  }
  let clicks = 0, event;
  const observe = e => {
    if (e.button === 0 && e.composedPath()[0] === this) {
      clicks++;
      event = e;
    }
  };
  this.addEventListener('click', observe);
  try {
    HTMLElement.prototype.click.call(this);
    return """ + accepted + r""" ? 'entered' : 'unconfirmed';
  } finally {
    this.removeEventListener('click', observe);
  }
}"""


_CLICK_FN = _click_fn(_SECURE_KEYPAD_JS)
_PICTURE_CLICK_FN = _click_fn(_PICTURE_JS, prevented_ok=True)

_MAX_ORIGIN = 2048


@dataclass(frozen=True)
class _Document:
    frame_id: str
    loader_id: str
    origin: str


@dataclass(frozen=True)
class _Key:
    digit: str
    backend: int
    x: float
    y: float
    local_x: float
    local_y: float


@dataclass(frozen=True)
class _Slot:
    """그림 키 하나의 자리와 동일성. 그림 자체와 키 ID는 담지 않는다(`image`는 그림 지문의 요약)."""

    row: int
    column: int
    backend: int
    x: float
    y: float
    local_x: float
    local_y: float
    image: str
    box: tuple[float, float, float, float]


@dataclass(frozen=True, repr=False)
class _Picture:
    """발급한 그림 숫자판. 키 ID는 카드마다 새로 만든 128비트 난수이고 그림은 버튼 내부만 자른 PNG(base64)다.
    로그·예외에 그림과 키 ID가 섞이지 않게 표시 문자열을 감춘다."""

    slots: tuple[_Slot, ...]
    ids: tuple[str, ...]
    pngs: tuple[str, ...]

    def __repr__(self) -> str:
        return "<picture keypad>"

    def public_keys(self) -> list[dict]:
        """앱에 보여 줄 키 목록 `[{id, row, column, png}]`(줄·칸은 0부터)."""
        return [{"id": key_id, "row": slot.row, "column": slot.column, "png": png}
                for slot, key_id, png in zip(self.slots, self.ids, self.pngs)]


@dataclass(frozen=True)
class Focus:
    """수신 출처와 초점 경로. 연결마다 달라지는 세션·객체 ID나 입력값을 보관하지 않는다."""

    cdp_url: str
    target_id: str
    ws_url: str
    origin: str
    node: int | None = None
    top_origin: str | None = None
    documents: tuple[_Document, ...] = ()
    keys: tuple[_Key, ...] = ()
    picture: _Picture | None = field(default=None, repr=False)


_PICTURE_TOP = re.compile(r"https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*coupang\.com", re.ASCII)


def _picture_origin_allowed(top: str, receiver: str) -> bool:
    """그림 숫자판을 다룰 출처인가. 최상위 문서는 HTTPS 표준 포트의 `coupang.com` 또는 그 하위 도메인,
    수신 문서는 정확히 `https://rocketpay.coupang.com`일 때만 참이다."""
    # 문자열 전체를 엄격한 DNS 이름 형식과 대조한다(사용자 정보·포트·경로·공백·역슬래시·퍼센트 표기·대문자 거절).
    return (type(top) is str and type(receiver) is str and receiver == "https://rocketpay.coupang.com"
            and _PICTURE_TOP.fullmatch(top) is not None)


def _http_origin(value: object) -> str | None:
    """`location.origin`이 http(s) 출처(`scheme://host[:port]`)일 때만 그 값."""
    if not isinstance(value, str) or not value or len(value) > _MAX_ORIGIN or not value.isprintable():
        return None
    try:
        parts = urlsplit(value)
        parts.port
    except ValueError:
        return None
    if (parts.scheme not in ("http", "https") or not parts.hostname or parts.path or parts.query or parts.fragment
            or parts.username or parts.password or f"{parts.scheme}://{parts.netloc}" != value):
        return None
    return value


async def _bound_url(cdp_url: str, frame_id: str) -> str:
    endpoint = _endpoint(cdp_url)
    if not endpoint or not isinstance(frame_id, str) or not frame_id:
        raise _Refused("invalid binding")
    targets = await _get_json(*endpoint, "/json/list")
    if not isinstance(targets, list):
        raise _Refused("invalid targets")
    matches = [t for t in targets if isinstance(t, dict) and t.get("id") == frame_id]
    if len(matches) != 1 or not _http_page(matches[0]):
        raise _Refused("missing or ambiguous page")
    ws_url = matches[0].get("webSocketDebuggerUrl")
    if not _ws_ok(ws_url, *endpoint):
        raise _Refused("invalid debugger")
    return ws_url


async def _bound_tree(conn: _Conn, binding: tuple[str, str]) -> dict:
    # 대상 ID와 프레임 ID가 대응하는 브라우저만 허용한다. 목록과 다른 소켓도 거절한다.
    target = (await conn.call("Target.getTargetInfo")).get("targetInfo", {})
    if target.get("type") != "page" or target.get("targetId") != binding[0] or target.get("subtype"):
        raise _Refused("wrong target")
    tree = (await conn.call("Page.getFrameTree"))["frameTree"]
    frame = tree["frame"]
    if frame.get("parentId") or frame.get("unreachableUrl") or (frame.get("id"), frame.get("loaderId")) != binding:
        raise _Refused("wrong document")
    return tree


async def _document(conn: _Conn, session: str | None, tree: dict) -> tuple[_Document, int]:
    frame = tree["frame"]
    fid, loader = frame.get("id"), frame.get("loaderId")
    if not isinstance(fid, str) or not fid or not isinstance(loader, str) or not loader:
        raise _Refused("invalid frame")
    world = await conn.call("Page.createIsolatedWorld", {"frameId": fid, "worldName": "hejo_secure_input"}, session)
    context = world.get("executionContextId")
    if type(context) is not int or context <= 0:
        raise _Refused("missing context")
    # sandbox로 불투명해진 문서는 location.origin이 URL 출처여도 self.origin이 null이다.
    result = await conn.call("Runtime.evaluate", {"expression": "self.origin", "contextId": context,
                                                 "returnByValue": True, "silent": True}, session)
    origin = _http_origin(result.get("result", {}).get("value"))
    if "exceptionDetails" in result or not origin or origin != frame.get("securityOrigin"):
        raise _Refused("invalid document origin")
    return _Document(fid, loader, origin), context


@dataclass(frozen=True)
class _Element:
    session: str | None
    obj: str

    async def call(self, conn: _Conn, function: str, *args, await_promise: bool = False):
        result = await conn.call("Runtime.callFunctionOn", {
            "objectId": self.obj, "functionDeclaration": function, "returnByValue": True,
            "silent": True, "arguments": [{"value": v} for v in args],
            **({"awaitPromise": True} if await_promise else {}),
        }, self.session)
        if "exceptionDetails" in result:
            raise _Refused("element script")
        return result["result"]["value"]


async def _subtree(conn: _Conn, sessions: _FrameSessions, tree: dict, session: str | None,
                   expected: str) -> tuple[dict, str | None]:
    child = sessions.child(session, expected)
    if child is not None:
        return (await conn.call("Page.getFrameTree", None, child))["frameTree"], child
    matches = [t for t in tree.get("childFrames", []) if t.get("frame", {}).get("id") == expected]
    if len(matches) != 1:
        raise _Refused("ambiguous child frame")
    return matches[0], session


# HEJO가 키 창이면 브라우저의 선택된 탭도 hasFocus()가 거짓이다.
# 격리 세계에서 탭 표시 여부를 보고, 입력 초점은 activeElement 경로로 별도 확인한다.
_VISIBLE_JS = "document.visibilityState === 'visible'"


async def _visible(conn: _Conn, context: int) -> bool:
    result = await conn.call("Runtime.evaluate", {
        "expression": _VISIBLE_JS, "contextId": context, "silent": True, "returnByValue": True,
    })
    visible = result.get("result", {}).get("value")
    if "exceptionDetails" in result or type(visible) is not bool:
        raise _Refused("missing visibility")
    return visible


def _require_https(frame: dict, doc: _Document) -> None:
    url, origin = urlsplit(frame["url"]), urlsplit(doc.origin)
    if ("parentId" in frame or url.scheme != "https" or origin.scheme != "https"
            or url.username is not None or url.password is not None or url.hostname != origin.hostname
            or (url.port if url.port is not None else 443) != (origin.port if origin.port is not None else 443)):
        raise ScreenStale


async def _focus_path(conn: _Conn, sessions: _FrameSessions, binding: tuple[str, str], *, direct: bool = False,
                      require_https: bool = False
                      ) -> tuple[tuple[_Document, ...], int, _Element]:
    """최상위 문서부터 활성 iframe만 따라가며 문서 경로, 입력 노드와 해당 연결의 전송 세션을 구한다."""
    path: list[_Document] = []
    session = expected = None
    tree = await _bound_tree(conn, binding)
    while len(path) < _MAX_FRAMES:
        doc, context = await _document(conn, session, tree)
        if require_https and not path:
            _require_https(tree["frame"], doc)
        if ((expected is not None and doc.frame_id != expected)
                or any(ancestor.frame_id == doc.frame_id for ancestor in path)):
            raise _Refused("unexpected frame")
        path.append(doc)
        expression = _VISIBLE_JS + " && " + _FOCUS_JS if direct else _FOCUS_JS
        result = await conn.call("Runtime.evaluate", {"expression": expression, "contextId": context,
                                                       "returnByValue": False, "silent": True}, session)
        value = result.get("result", {})
        obj = value.get("objectId")
        if "exceptionDetails" in result or value.get("subtype") != "node" or not isinstance(obj, str) or not obj:
            raise _Refused("missing focus")
        node = (await conn.call("DOM.describeNode", {"objectId": obj, "depth": 0}, session)).get("node", {})
        if direct and (conn.cast or conn.sessions):
            # 지속 연결에서 읽은 초점 노드가 브라우저에 쌓이지 않게 한다.
            await conn.call("Runtime.releaseObject", {"objectId": obj}, session)
        backend = node.get("backendNodeId")
        if type(backend) is not int or backend <= 0:
            raise _Refused("missing node")
        if node.get("nodeName") not in ("IFRAME", "FRAME"):
            element = _Element(session, obj)
            if not direct and await element.call(conn, _USABLE_FN) is not True:
                raise _Refused("not focused or editable")
            return tuple(path), backend, element

        expected = node.get("frameId")
        if not isinstance(expected, str) or not expected:
            raise _Refused("missing child frame")
        tree, session = await _subtree(conn, sessions, tree, session, expected)
    raise _Refused("frame depth")


async def _focus_snapshot(cdp_url: str, binding: tuple[str, str], element: bool) -> Focus:
    target_id, _loader = binding
    ws_url = await _bound_url(cdp_url, target_id)
    async with _connect(ws_url, _quiet) as ws:
        conn = _Conn(ws, secure_input=True)
        keys = ()
        picture = None
        if element:
            sessions = _FrameSessions(conn)
            await sessions.attach()
            path, node, _ = await _focus_path(conn, sessions, binding)
        else:
            keypad = _Keypad(conn)
            await keypad.attach()
            try:
                path, keys, _ = await _keypad_snapshot(conn, keypad, binding)
            except _NoKeypad:
                # 글자 숫자판이 확실히 없을 때만 그림 숫자판을 찾는다. 다른 거절(모호·오류)에서는 찾지 않는다.
                path, picture = await _picture_card(conn, keypad, binding)
            node = None
        return Focus(cdp_url, target_id, ws_url, path[-1].origin, node, path[0].origin, path, keys, picture)


async def focus_snapshot(cdp_url: str, *, binding: tuple[str, str], element: bool = True,
                         timeout: float = 4.0) -> Focus | None:
    """확인된 작업 문서의 수신 출처와 초점 요소 또는 숫자판을 기억한다. `element=False`에서 글자 숫자판이 없고 허용된
    출처의 그림 숫자판이 있으면 `Focus.picture`에 그 키 목록을 담는다."""
    return await _guarded(_focus_snapshot(cdp_url, binding, element), timeout, "보안 입력 대상을 읽지 못했습니다", None)


@dataclass
class _Attempt:
    live: Callable[[], bool] | None
    sent: bool = False

    async def deliver(self, conn: _Conn, element: _Element, function: str, *args) -> str:
        if self.live is not None and not self.live():
            return STALE
        # 응답을 잃으면 미입력으로 단정하지 않는다. 쓰기 전 거절 응답만 예외다.
        previous = self.sent
        self.sent = True
        result = await element.call(conn, function, *args)
        if result in (STALE, REJECTED):
            self.sent = previous
            return result
        return ENTERED if result == ENTERED else UNCONFIRMED


async def _check_top(conn: _Conn, top: _Document) -> dict:
    tree = await _bound_tree(conn, (top.frame_id, top.loader_id))
    if tree["frame"].get("securityOrigin") != top.origin:
        raise _Refused("changed origin")
    return tree


async def _check_path(conn: _Conn, sessions: _FrameSessions, path: tuple[_Document, ...]) -> None:
    tree = await _check_top(conn, path[0])
    session = None
    for doc in path[1:]:
        tree, session = await _subtree(conn, sessions, tree, session, doc.frame_id)
        frame = tree["frame"]
        if (frame["id"], frame["loaderId"], frame["securityOrigin"]) != (doc.frame_id, doc.loader_id, doc.origin):
            raise _Refused("changed document")


async def _insert_text(conn: _Conn, focus: Focus, value: str, attempt: _Attempt) -> str:
    sessions = _FrameSessions(conn)
    await sessions.attach()
    top = focus.documents[0]
    binding = (top.frame_id, top.loader_id)
    path, node, element = await _focus_path(conn, sessions, binding)
    if path != focus.documents or node != focus.node:
        return STALE
    # 경로를 읽는 동안 상위 프레임의 초점이 바뀌었는지도 확인한다.
    current, backend, recipient = await _focus_path(conn, sessions, binding)
    if current != path or backend != node or recipient.session != element.session:
        return STALE
    result = await attempt.deliver(conn, recipient, _INSERT_FN, value)
    if result == ENTERED:
        await _check_path(conn, sessions, path)
    return result


async def _scroll(conn: _Conn, session: str | None) -> tuple[float, float]:
    """그 세션 최상위 문서의 스크롤 위치(CSS 픽셀). 별도 프로세스 프레임은 자기 문서의 값을 준다. 모르면 거절한다."""
    metrics = await conn.call("Page.getLayoutMetrics", None, session)
    for key in ("cssLayoutViewport", "layoutViewport"):
        box = metrics.get(key)
        if isinstance(box, dict) and _finite(box.get("pageX")) and _finite(box.get("pageY")):
            return float(box["pageX"]), float(box["pageY"])
    raise _Refused("unknown scroll")


async def _hit_button(conn: _Conn, keypad: _Keypad, button: _Button) -> _Element:
    # 프로세스 경계에서는 상위 세션이 iframe까지만 판별한다. 부모 화면에서 덮인 프레임도 거절한다.
    # `DOM.getNodeForLocation`은 보이는 영역이 아니라 그 세션 문서 기준 좌표를 받으므로 스크롤 위치를 더한다.
    async def hit_in(session):
        base = await keypad._origin(session)
        if base is None:
            raise _Refused("hidden frame")
        scroll = await _scroll(conn, session)
        return await conn.call("DOM.getNodeForLocation", {"x": int(button.x - base[0] + scroll[0]),
                                                          "y": int(button.y - base[1] + scroll[1])}, session)

    session = button.session
    while session is not None:
        parent, frame = keypad._sessions[session]
        owner = await conn.call("DOM.getFrameOwner", {"frameId": frame}, parent)
        if (await hit_in(parent))["backendNodeId"] != owner["backendNodeId"]:
            raise _Refused("covered frame")
        session = parent
    hit = await hit_in(button.session)
    if hit.get("frameId") != button.frame:
        raise _Refused("wrong hit frame")
    resolved = await conn.call("DOM.resolveNode", {"backendNodeId": hit["backendNodeId"],
                                                  "executionContextId": button.context}, button.session)
    result = await conn.call("Runtime.callFunctionOn", {
        "objectId": resolved["object"]["objectId"], "functionDeclaration": _BUTTON_FN,
        "arguments": [{"value": button.marker}], "silent": True,
    }, button.session)
    obj = result["result"]
    if "exceptionDetails" in result or obj.get("subtype") != "node" or not obj.get("objectId"):
        raise _Refused("covered button")
    return _Element(button.session, obj["objectId"])


async def _receiver_path(conn: _Conn, keypad: _Keypad, frame_id: str, binding: tuple[str, str]
                         ) -> tuple[_Document, ...]:
    """일반 미리보기와 달리 최상위 문서부터 한 수신 문서까지의 전체 경로를 고정한다."""
    path: list[_Document] = []
    while frame_id:
        session, frame = keypad.frames[frame_id]
        doc, _ = await _document(conn, session, {"frame": frame})
        if doc in path:
            raise _Refused("cyclic frame path")
        path.append(doc)
        frame_id = frame.get("parentId")
    path.reverse()
    if (path[0].frame_id, path[0].loader_id) != binding:
        raise _Refused("wrong keypad document")
    return tuple(path)


async def _keypad_snapshot(conn: _Conn, keypad: _Keypad, binding: tuple[str, str]
                           ) -> tuple[tuple[_Document, ...], tuple[_Key, ...], dict[str, _Element]]:
    await _bound_tree(conn, binding)
    size = _viewport(await conn.call("Page.getLayoutMetrics"))
    found = await keypad.scan()
    if not size:
        raise _Refused("missing viewport")
    if not found:
        raise _NoKeypad("missing keypad")
    if not keypad.buttons:
        raise _Refused("missing keypad")
    path = await _receiver_path(conn, keypad, next(iter(keypad.buttons.values())).frame, binding)

    keys, elements = [], {}
    for digit, button in sorted(keypad.buttons.items()):
        if _only(found, digit, *size) is None or not _point(button.x, button.y):
            raise _Refused("invisible button")
        element = await _hit_button(conn, keypad, button)
        node = (await conn.call("DOM.describeNode", {"objectId": element.obj, "depth": 0}, element.session))["node"]
        backend = node.get("backendNodeId")
        if type(backend) is not int or backend <= 0 or any(k.backend == backend for k in keys):
            raise _Refused("invalid button")
        x, y, _ = keypad.layout[digit][0]
        keys.append(_Key(digit, backend, button.x, button.y, x, y))
        elements[digit] = element
    await _check_path(conn, keypad, tuple(path))
    return tuple(path), tuple(keys), elements


async def _frame_points(conn: _Conn, keypad: _Keypad, path: tuple[_Document, ...], key: _Key
                        ) -> tuple[int, list[float]]:
    """자식 중심을 부모 문서마다 대조하고 수신 세션에서 동기 검사할 깊이와 예상 중심을 돌려준다."""
    depth = 0
    point = [key.local_x, key.local_y]
    expected = point
    recipient = keypad.frames[path[-1].frame_id][0]
    for child, parent in zip(reversed(path[1:]), reversed(path[:-1])):
        session = keypad.frames[parent.frame_id][0]
        same_session = session == keypad.frames[child.frame_id][0]
        if same_session != (parent.origin == child.origin):
            raise _Refused("unverifiable frame boundary")
        owner = await conn.call("DOM.getFrameOwner", {"frameId": child.frame_id}, session)
        resolved = await conn.call("DOM.resolveNode", {
            "backendNodeId": owner["backendNodeId"],
            "executionContextId": keypad._worlds[session, parent.frame_id],
        }, session)
        frame = _Element(session, resolved["object"]["objectId"])
        point = await frame.call(conn, _FRAME_POINT_FN, *point)
        if not isinstance(point, list) or len(point) != 2 or not _point(*point):
            raise _Refused("unverified frame position")
        if session == recipient:
            depth += 1
            expected = point
    if point != [key.x, key.y]:
        raise _Refused("changed frame position")
    return depth, expected


async def _press_keypad(conn: _Conn, focus: Focus, digits: str, attempt: _Attempt) -> str:
    top = focus.documents[0]
    keypad = _Keypad(conn)
    await keypad.attach()
    for digit in digits:
        path, keys, elements = await _keypad_snapshot(conn, keypad, (top.frame_id, top.loader_id))
        if path != focus.documents or keys != focus.keys:
            return STALE
        if not set(digits) <= elements.keys():
            return SECURE_KEYPAD_NOT_FOUND
        recipient = elements[digit]
        button = keypad.buttons[digit]
        if await recipient.call(conn, _VISIBILITY_FN, await_promise=True) is not True:
            return STALE
        if attempt.live is not None and not attempt.live():
            return STALE
        current, layout, _ = await _keypad_snapshot(conn, keypad, (top.frame_id, top.loader_id))
        if current != path or layout != keys or keypad.buttons[digit] != button:
            return STALE
        key = next(k for k in keys if k.digit == digit)
        depth, expected = await _frame_points(conn, keypad, path, key)
        await _hit_button(conn, keypad, button)
        result = await attempt.deliver(conn, recipient, _CLICK_FN, keypad.layout, button.marker,
                                       depth, button.session is not None, expected)
        if result != ENTERED:
            return result
        await _check_path(conn, keypad, path)
    return ENTERED


# -- 그림 숫자판 ---------------------------------------------------------------------------------------------------
# 그림 키 전부를 한 관찰자로 본다. 모든 키가 두 표본(100ms 이상 간격) 모두에서 가려지지 않고 전부 보여야 참이다.
_VISIBLE_ALL_FN = r"""function (...others) {
  const targets = [this, ...others];
  const delay = 100; // trackVisibility 최소 간격(ms)
  const limit = 1000;
  const deadline = performance.now() + limit;
  return new Promise(resolve => {
    let observer, next, first, closed = false;
    const timeout = setTimeout(() => finish(false), limit);
    function finish(ok) {
      if (closed) return;
      closed = true;
      clearTimeout(timeout);
      clearTimeout(next);
      observer?.disconnect();
      resolve(ok);
    }
    if (new Set(targets).size !== targets.length) return finish(false);
    const sample = () => {
      if (closed || performance.now() >= deadline) return finish(false);
      try {
        const seen = new Map();
        observer = new IntersectionObserver((entries, source) => {
          if (closed || source !== observer) return;
          for (const entry of entries) {
            if (!targets.includes(entry.target) || seen.has(entry.target) || !entry.target.isConnected ||
                entry.isVisible !== true || !entry.isIntersecting || entry.intersectionRatio !== 1 ||
                !Number.isFinite(entry.time)) return finish(false);
            seen.set(entry.target, entry.time);
          }
          if (seen.size < targets.length) return;
          source.disconnect();
          if (performance.now() >= deadline) return finish(false);
          const times = [...seen.values()];
          if (first !== undefined) return finish(Math.min(...times) - first >= delay);
          first = Math.max(...times);
          next = setTimeout(sample, delay);
        }, {trackVisibility: true, threshold: 1, delay});
        if (observer.trackVisibility !== true) return finish(false);
        for (const target of targets) observer.observe(target);
      } catch {
        finish(false);
      }
    };
    sample();
  });
}"""


async def _all_visible(conn: _Conn, elements: list[_Element]) -> bool:
    """같은 수신 문서의 그림 키 전부가 가려지지 않고 보이는가(브라우저 판정)."""
    first = elements[0]
    if any(element.session != first.session for element in elements):
        return False
    result = await conn.call("Runtime.callFunctionOn", {
        "objectId": first.obj, "functionDeclaration": _VISIBLE_ALL_FN, "returnByValue": True, "silent": True,
        "awaitPromise": True, "arguments": [{"objectId": element.obj} for element in elements[1:]],
    }, first.session)
    return "exceptionDetails" not in result and result.get("result", {}).get("value") is True


_PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
_MAX_SHOT_PIXELS = 4096 * 4096        # 숫자판 영역 화면 한 장의 화소 수 상한


def _png_rows(data: object) -> tuple[int, int, int, list[bytes]] | None:
    """base64 PNG(8비트 RGB·RGBA, 비월 없음) → (너비, 높이, 색 형식, 필터를 푼 줄 목록). 그 밖은 None."""
    if not isinstance(data, str):
        return None
    try:
        png = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not png.startswith(_PNG_SIGNATURE):
        return None
    pos, header, idat = len(_PNG_SIGNATURE), None, []
    while pos + 12 <= len(png):
        length, kind = struct.unpack(">I4s", png[pos:pos + 8])
        body = png[pos + 8:pos + 8 + length]
        if len(body) != length:
            return None
        if kind == b"IHDR":
            header = body
        elif kind == b"IDAT":
            idat.append(body)
        elif kind == b"IEND":
            break
        pos += 12 + length
    if header is None or len(header) != 13 or not idat:
        return None
    width, height, depth, color, compression, filtering, interlace = struct.unpack(">IIBBBBB", header)
    if (depth != 8 or color not in (2, 6) or compression or filtering or interlace
            or not 0 < width * height <= _MAX_SHOT_PIXELS):
        return None
    bpp = 3 if color == 2 else 4
    stride = width * bpp
    expected = height * (stride + 1)
    try:
        raw = zlib.decompressobj().decompress(b"".join(idat), expected + 1)
    except zlib.error:
        return None
    if len(raw) != expected:
        return None
    rows: list[bytes] = []
    previous = bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        if kind == 1:
            for x in range(bpp, stride):
                line[x] = (line[x] + line[x - bpp]) & 255
        elif kind == 2:
            for x in range(stride):
                line[x] = (line[x] + previous[x]) & 255
        elif kind == 3:
            for x in range(stride):
                line[x] = (line[x] + ((line[x - bpp] if x >= bpp else 0) + previous[x]) // 2) & 255
        elif kind == 4:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                b, c = previous[x], previous[x - bpp] if x >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        elif kind != 0:
            return None
        rows.append(bytes(line))
        previous = line
    return width, height, color, rows


def _png_encode(width: int, height: int, color: int, rows: list[bytes]) -> bytes:
    """필터 없는 8비트 PNG 한 장."""
    def chunk(kind: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", width, height, 8, color, 0, 0, 0)
    raw = b"".join(b"\x00" + row for row in rows)
    return _PNG_SIGNATURE + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


def _page_offset(metrics: dict) -> tuple[float, float] | None:
    """화면 캡처 잘라내기 좌표를 문서 기준으로 바꿀 스크롤 위치. 확대(핀치)된 화면은 None."""
    visual = metrics.get("cssVisualViewport")
    if isinstance(visual, dict) and (visual.get("zoom", 1) != 1 or visual.get("offsetX", 0) or visual.get("offsetY", 0)):
        return None
    for key in ("cssLayoutViewport", "layoutViewport"):
        box = metrics.get(key)
        if isinstance(box, dict) and _finite(box.get("pageX")) and _finite(box.get("pageY")):
            return float(box["pageX"]), float(box["pageY"])
    return None


async def _key_pngs(conn: _Conn, boxes: list[tuple[float, float, float, float]],
                    offset: tuple[float, float]) -> list[bytes]:
    """최상위 화면에서 숫자판 영역을 한 장 찍고 키마다 내부 상자만 PNG로 자른다(화면 캡처는 한 장에 수백 ms라
    키마다 찍지 않는다). 키 그림 한 변이 상한을 넘으면 한 번 줄여 다시 찍는다."""
    left, top = min(b[0] for b in boxes), min(b[1] for b in boxes)
    right, bottom = max(b[0] + b[2] for b in boxes), max(b[1] + b[3] for b in boxes)
    scale = 1.0
    for _ in range(2):
        clip = {"x": left + offset[0], "y": top + offset[1], "width": right - left, "height": bottom - top,
                "scale": scale}
        result = await conn.call("Page.captureScreenshot", {"format": "png", "clip": clip, "optimizeForSpeed": True,
                                                            "captureBeyondViewport": False, "fromSurface": True})
        shot = _png_rows(result.get("data"))
        if shot is None:
            raise _Refused("picture image")
        width, height, color, rows = shot
        bpp = 3 if color == 2 else 4
        ratio_x, ratio_y = width / (right - left), height / (bottom - top)
        crops = []
        for x, y, w, h in boxes:
            # 테두리 밖 화소가 섞이지 않도록 안쪽으로 반올림한다.
            x0 = max(0, math.ceil((x - left) * ratio_x - 0.01))
            y0 = max(0, math.ceil((y - top) * ratio_y - 0.01))
            x1 = min(width, math.floor((x + w - left) * ratio_x + 0.01))
            y1 = min(height, math.floor((y + h - top) * ratio_y + 0.01))
            if x1 <= x0 or y1 <= y0:
                raise _Refused("picture image")
            crops.append((x0, y0, x1, y1))
        largest = max(max(x1 - x0, y1 - y0) for x0, y0, x1, y1 in crops)
        if largest > _MAX_PICTURE_SIDE:
            scale *= _MAX_PICTURE_SIDE / largest * 0.98
            continue
        pngs = [_png_encode(x1 - x0, y1 - y0, color, [row[x0 * bpp:x1 * bpp] for row in rows[y0:y1]])
                for x0, y0, x1, y1 in crops]
        if any(len(png) > _MAX_PICTURE_BYTES for png in pngs):
            raise _Refused("picture too large")
        return pngs
    raise _Refused("picture too large")


async def _picture_snapshot(conn: _Conn, pad: _PictureKeypad, binding: tuple[str, str]
                            ) -> tuple[tuple[_Document, ...], tuple[_Slot, ...], list[_Element], dict]:
    """그림 키 열 개의 문서 경로·자리·그림 지문·노드를 읽고 각 키 가운데의 최상위 클릭 위치가 그 키인지 확인한다."""
    await _bound_tree(conn, binding)
    metrics = await conn.call("Page.getLayoutMetrics")
    size = _viewport(metrics)
    await pad.scan()
    if not size or len(pad.buttons) != _PICTURE_KEYS:
        raise _Refused("missing picture keypad")
    path = await _receiver_path(conn, pad, pad.buttons[0].frame, binding)
    if _picture_origin_allowed(path[0].origin, path[-1].origin) is not True:
        raise _Refused("picture origin")
    slots: list[_Slot] = []
    elements: list[_Element] = []
    for index in range(_PICTURE_KEYS):
        button = pad.buttons[index]
        row, column, local_x, local_y, image, box = pad.keys[index]
        if not (_point(button.x, button.y) and button.x < size[0] and button.y < size[1] and box[0] >= 0
                and box[1] >= 0 and box[0] + box[2] <= size[0] and box[1] + box[3] <= size[1]):
            raise _Refused("picture key outside")
        element = await _hit_button(conn, pad, button)
        node = (await conn.call("DOM.describeNode", {"objectId": element.obj, "depth": 0}, element.session))["node"]
        backend = node.get("backendNodeId")
        if type(backend) is not int or backend <= 0 or any(slot.backend == backend for slot in slots):
            raise _Refused("invalid picture key")
        slots.append(_Slot(row, column, backend, button.x, button.y, local_x, local_y, image, box))
        elements.append(element)
    await _check_path(conn, pad, path)
    return path, tuple(slots), elements, metrics


async def _picture_card(conn: _Conn, sessions: _FrameSessions, binding: tuple[str, str]
                        ) -> tuple[tuple[_Document, ...], _Picture]:
    """그림 숫자판을 발급한다. 모든 키가 보이고 두 번 읽은 자리·그림이 같을 때만 키 그림과 새 키 ID를 만든다."""
    pad = _PictureKeypad(conn, sessions)
    path, slots, elements, metrics = await _picture_snapshot(conn, pad, binding)
    offset = _page_offset(metrics)
    if offset is None or await _all_visible(conn, elements) is not True:
        raise _Refused("invisible picture keypad")
    boxes = [slot.box for slot in slots]
    first = await _key_pngs(conn, boxes, offset)
    again, current, _, metrics = await _picture_snapshot(conn, pad, binding)
    if again != path or current != slots or _page_offset(metrics) != offset:
        raise _Refused("changed picture keypad")
    second = await _key_pngs(conn, boxes, offset)
    if first != second or len(set(first)) != _PICTURE_KEYS:
        raise _Refused("unstable picture")
    ids = tuple(secrets.token_hex(16) for _ in slots)
    if len(set(ids)) != len(ids):
        raise _Refused("duplicate key id")
    picture = _Picture(slots, ids, tuple(base64.b64encode(png).decode("ascii") for png in first))
    if len(json.dumps({"keys": picture.public_keys()})) > _MAX_PICTURE_JSON:
        raise _Refused("picture keypad too large")
    return path, picture


async def _press_picture(conn: _Conn, focus: Focus, indexes: tuple[int, ...], attempt: _Attempt) -> str:
    top = focus.documents[0]
    binding = (top.frame_id, top.loader_id)
    picture = focus.picture
    pad = _PictureKeypad(conn)
    await pad.attach()
    pixels_checked = False
    for index in indexes:
        # 매 누름 전에 키 전체의 자리·그림·노드와 최상위 클릭 위치를 발급 때와 비교한다.
        path, slots, elements, metrics = await _picture_snapshot(conn, pad, binding)
        if path != focus.documents or slots != picture.slots:
            return STALE
        button = pad.buttons[index]
        if await _all_visible(conn, elements) is not True:
            return STALE
        if not pixels_checked:
            # 같은 주소·노드·양식인 채 화소만 바뀐 그림은 지문으로 알 수 없다. 첫 누름 전에 발급 때와 같은 방법으로
            # 다시 찍어 사용자가 본 그림과 화소까지 같을 때만 누른다.
            offset = _page_offset(metrics)
            if offset is None:
                return STALE
            shots = await _key_pngs(conn, [slot.box for slot in slots], offset)
            if [base64.b64encode(png).decode("ascii") for png in shots] != list(picture.pngs):
                return STALE
            pixels_checked = True
        if attempt.live is not None and not attempt.live():
            return STALE
        current, layout, elements, _ = await _picture_snapshot(conn, pad, binding)
        if current != path or layout != slots or pad.buttons[index] != button:
            return STALE
        depth, expected = await _frame_points(conn, pad, path, slots[index])
        await _hit_button(conn, pad, button)
        result = await attempt.deliver(conn, elements[index], _PICTURE_CLICK_FN, pad.layout, button.marker,
                                       depth, button.session is not None, expected)
        if result != ENTERED:
            return result
        await _check_path(conn, pad, path)
    return ENTERED


async def _submit(focus: Focus, value: str, operation, live: Callable[[], bool] | None, timeout: float) -> str:
    attempt = _Attempt(live)
    try:
        async with asyncio.timeout(timeout):
            if (not focus.documents or focus.target_id != focus.documents[0].frame_id
                    or focus.top_origin != focus.documents[0].origin or focus.origin != focus.documents[-1].origin
                    or await _bound_url(focus.cdp_url, focus.target_id) != focus.ws_url):
                return STALE
            async with _connect(focus.ws_url, _quiet) as ws:
                result = await operation(_Conn(ws, secure_input=True), focus, value, attempt)
    except Exception:  # 전송 여부만 사용한다. 주소·응답·예외 문구는 남기지 않는다.
        return UNCONFIRMED if attempt.sent else STALE
    if attempt.sent and result != ENTERED:
        return UNCONFIRMED
    return result


async def insert_text(focus: Focus, value: str, *, live: Callable[[], bool] | None = None,
                      timeout: float = 4.0) -> str:
    """같은 편집 요소에 한 번만 전송하고 실제 반영을 확인한다."""
    if not isinstance(value, str) or not value:
        return REJECTED
    if focus.node is None:
        return STALE
    return await _submit(focus, value, _insert_text, live, timeout)


async def press_keypad(focus: Focus, digits: str, *, live: Callable[[], bool] | None = None,
                       timeout: float = 8.0) -> str:
    """보안 입력에서는 각 버튼의 동일성과 실제 누름까지 확인한다. 일부만 눌렀다면 결과 불명이다."""
    if not isinstance(digits, str) or not digits or not set(digits) <= _DIGITS:
        return REJECTED
    if focus.node is not None:
        return STALE
    return await _submit(focus, digits, _press_keypad, live, timeout)


async def press_picture(focus: Focus, keys: list[str], *, live: Callable[[], bool] | None = None,
                        timeout: float = 8.0) -> str:
    """발급한 그림 숫자판의 키를 `keys`(이 카드의 키 ID) 순서대로 한 번씩 누른다. 모두 확인하면 `entered`, 아무것도
    누르지 않았으면 `stale`, 일부라도 눌렀을 수 있으면 `unconfirmed`다. 이 카드의 키가 아닌 값이 하나라도 있으면
    아무것도 누르지 않고 `rejected`다. 키 ID·그림·순서는 로그와 결과에 싣지 않는다."""
    picture = focus.picture
    if picture is None or focus.node is not None:
        return STALE
    if (not isinstance(keys, (list, tuple)) or not 0 < len(keys) <= _MAX_PICTURE_PRESSES
            or not all(type(key) is str for key in keys)):
        return REJECTED
    index = {key_id: number for number, key_id in enumerate(picture.ids)}
    if any(key not in index for key in keys):
        return REJECTED
    return await _submit(focus, tuple(index[key] for key in keys), _press_picture, live, timeout)


# -- 현재 작업 탭의 직접 조작 --------------------------------------------------------------------------------------
_KEY_CODES = {"Backspace": 8, "Tab": 9, "Enter": 13, "Escape": 27, "ArrowLeft": 37,
              "ArrowUp": 38, "ArrowRight": 39, "ArrowDown": 40, "Delete": 46}


@dataclass(frozen=True, repr=False)
class _DirectFrame:
    identifier: str
    expires: float
    document: _Document
    state: tuple
    digest: bytes
    streaming: bool


def _input_events(body: dict, view: dict):
    """형식 검증을 마친 조작 하나를 보이는 영역의 CSS 좌표와 CDP 이벤트로 바꾼다."""
    if "text" in body:
        yield "Input.insertText", {"text": body["text"]}
    elif "key" in body:
        key = body["key"]
        params = {"key": key, "code": key, "windowsVirtualKeyCode": _KEY_CODES[key]}
        if key == "Enter":
            yield "Input.dispatchKeyEvent", {**params, "type": "keyDown", "text": "\r"}
        else:
            yield "Input.dispatchKeyEvent", {**params, "type": "rawKeyDown"}
        yield "Input.dispatchKeyEvent", {**params, "type": "keyUp"}
    elif "scroll" in body:
        yield "Input.dispatchMouseEvent", {"type": "mouseWheel", "x": view["clientWidth"] * body.get("x", 0.5),
                                          "y": view["clientHeight"] * body.get("y", 0.5),
                                          "deltaX": 0, "deltaY": body["scroll"]}
    else:
        point = {"x": view["clientWidth"] * body["x"], "y": view["clientHeight"] * body["y"],
                 "button": "left", "clickCount": 1}
        yield "Input.dispatchMouseEvent", {**point, "type": "mousePressed", "buttons": 1}
        yield "Input.dispatchMouseEvent", {**point, "type": "mouseReleased"}


async def _input_view(conn: _Conn) -> dict:
    metrics = await conn.call("Page.getLayoutMetrics")
    view = metrics.get("cssVisualViewport")
    if not _viewport({"cssVisualViewport": view}):
        raise _Refused("missing viewport")
    return view


async def _input_state(conn: _Conn, sessions: _FrameSessions, binding: tuple[str, str], *,
                       require_https: bool = False) -> tuple:
    view = await _input_view(conn)
    path, node, _ = await _focus_path(conn, sessions, binding, direct=True, require_https=require_https)
    return path, node, view


def _wheel_target(state: tuple):
    path, _, view = state
    return path, view["clientWidth"], view["clientHeight"]


def _same_wheel_target(before, after):
    return (before is not None and after is not None and before[1] == after[1]
            and _wheel_target(before) == _wheel_target(after))


async def _wheel_event(conn: _Conn, binding: tuple[str, str], focus: tuple, body: dict, *,
                       require_https=False):
    if set(body) - {"scroll_id", "scroll_seq"} != {"scroll", "x", "y"}:
        raise _Refused("invalid wheel")
    current = await _input_state(conn, await conn.frames(), binding, require_https=require_https)
    if _wheel_target(current) != _wheel_target(focus) or await _top_document(conn) != binding:
        raise _Refused("changed wheel target")
    return next(_input_events(body, current[2]))


async def preview_wheel(cdp_url: str, target_id: str, ws_url: str, loader_id: str, body: dict,
                        *, focus: tuple, stream: PreviewStream | None = None) -> bool:
    """휠 전용 연결에서 전송 직전 대상만 확인한다. 순번·기기 권한은 호출자가 소비한다."""
    async def send():
        if not focus or not loader_id or await _bound_url(cdp_url, target_id) != ws_url:
            return False
        binding = target_id, loader_id
        if stream is None:
            async with _connect(ws_url, _quiet) as ws:
                conn = _Conn(ws, secure_input=True)
                await conn.call(*await _wheel_event(conn, binding, focus, body))
                return True
        async with stream._wheel_lock:
            capture = stream._conn
            if (stream._target != (cdp_url, target_id, ws_url) or not capture
                    or not capture.cast or capture.cast.binding != binding):
                return False
            if not stream._wheel_conn:
                stream._wheel_conn = _Conn(await _connect(ws_url, _quiet), secure_input=True)
            conn = stream._wheel_conn
            event = await _wheel_event(conn, binding, focus, body)
            if stream._conn is not capture:
                return False
            started = time.time()
            await conn.call(*event)
            capture.cast.scrolled(started)
            return True

    return await _guarded(send(), 4.0, "미리보기 휠 입력 중단", False)


async def preview_input(cdp_url: str, target_id: str, ws_url: str, loader_id: str, body: dict,
                        *, focus: tuple | None = None) -> bool:
    """최신 화면의 문서와 초점이 유지된 경우에만 한 번 전송한다."""
    if not focus or not loader_id or set(body) - {"frame_id"} not in (
            {"text"}, {"key"}, {"scroll", "x", "y"}):
        return False

    async def send():
        if await _bound_url(cdp_url, target_id) != ws_url:
            return False
        binding = target_id, loader_id
        async with _connect(ws_url, _quiet) as ws:
            conn = _Conn(ws, secure_input=True)
            sessions = _FrameSessions(conn)
            await sessions.attach()
            for method, params in _input_events(body, focus[2]):
                current = await _input_state(conn, sessions, binding)
                # Tab 자체가 초점을 옮긴다. 뗄 때도 같은 활성 최상위 문서임을 확인한다.
                if params.get("type") == "keyUp" and body.get("key") == "Tab":
                    if current[0][0] != focus[0][0]:
                        return False
                elif current != focus:
                    return False
                if await _top_document(conn) != binding:
                    return False
                await conn.call(method, params)
        return True

    return await _guarded(send(), 4.0, "미리보기 입력 중단", False)


class DirectTab:
    """연속 조회 중에만 확인된 탭의 연결과 마지막 화면을 유지한다."""

    def __init__(self, cdp_url: str, binding: tuple[str, str], live: Callable[[], bool], *,
                 activation: threading.Event | None = None):
        self._cdp_url = cdp_url
        self._target = binding[0]
        self._live = live
        self._serial = threading.Lock()
        self._closing = threading.Lock()
        self.on_closed: Callable[[], None] | None = None
        self._closed = threading.Event()
        self._ws_url = None
        self._last: _DirectFrame | None = None
        self._wheel_frame: _DirectFrame | None = None
        self._wheel_conn = None
        self._wheel_ready = 0.0
        self._pending: tuple[str, _Document] | None = None
        self._runner = None
        self._conn = None
        self._prefix = secrets.token_hex(8)

        async def begin(conn):
            tree = await _bound_tree(conn, binding)
            doc, context = await _document(conn, None, tree)
            _require_https(tree["frame"], doc)
            visible = await _visible(conn, context)
            if activation is None or not activation.is_set():
                if activation is not None:
                    activation.set()
                if not visible:
                    await _bound_tree(conn, binding)
                    self._check()
                    await conn.call("Page.bringToFront")
            if await self._active(conn) != doc:
                raise ScreenStale
            return doc

        self._document = self._run(begin)
        if self._document.loader_id != binding[1]:
            raise ScreenStale

    @property
    def origin(self) -> str:
        return self._document.origin

    def close(self) -> None:
        # 진행 중인 요청도 다음 전송 전에 중지한다. 작업 탭과 다른 연결은 그대로 둔다.
        with self._closing:
            if self._closed.is_set():
                return
            self._closed.set()
            self._last = self._wheel_frame = self._pending = None
            release, self.on_closed = self.on_closed, None
        # 취소가 진행 중인 호출의 권한 검사와 교착되지 않도록 기다리지 않는다.
        if self._runner is not None:
            threading.Thread(target=self.stop_stream, daemon=True).start()
        if release is not None:
            release()

    def stop_stream(self):
        with self._serial:
            self._disconnect()

    def _disconnect(self):
        runner, self._runner = self._runner, None
        conn, self._conn = self._conn, None
        wheel, self._wheel_conn = self._wheel_conn, None
        self._wheel_frame = None
        if runner:
            try:
                for channel in (wheel, conn):
                    if channel:
                        runner.run(channel._ws.close())
            finally:
                runner.close()

    def _check(self):
        if self._closed.is_set() or not self._live():
            raise ScreenStale

    def _run(self, operation, *, streaming=False):
        async def execute():
            async with asyncio.timeout(5):
                self._check()
                url = await _bound_url(self._cdp_url, self._target)
                if self._ws_url is not None and url != self._ws_url:
                    raise ScreenStale
                self._ws_url = url
                if self._runner:
                    if self._conn is None:
                        self._conn = _Conn(await _connect(url, _quiet), secure_input=True)
                    result = await operation(self._conn)
                else:
                    async with _connect(url, _quiet) as ws:
                        result = await operation(_Conn(ws, secure_input=True))
                self._check()
                return result

        with self._serial:
            self._sent = False
            try:
                if streaming and self._runner is None:
                    self._runner = asyncio.Runner(loop_factory=asyncio.new_event_loop)
                if self._runner:
                    result = self._runner.run(execute())
                    # 출처가 바뀐 뒤에는 확인이 끝날 때까지 새 문서의 그림을 받지 않는다.
                    if self._pending:
                        self._disconnect()
                    return result
                return asyncio.run(execute())
            except Exception as exc:
                self._disconnect()
                # 전송을 시작했다면 중간 단절·권한 소실을 미전송으로 보고하지 않는다.
                if not isinstance(exc, ScreenStale) or self._closed.is_set():
                    self._last = self._pending = None
                if self._sent:
                    raise ScreenUnconfirmed from None
                if isinstance(exc, (ConnectionError, TimeoutError)):
                    raise ScreenUnavailable from None
                raise ScreenStale from None

    async def _active(self, conn: _Conn) -> _Document:
        self._check()
        target = (await conn.call("Target.getTargetInfo"))["targetInfo"]
        tree = (await conn.call("Page.getFrameTree"))["frameTree"]
        frame = tree["frame"]
        if (target["type"] != "page" or target["targetId"] != self._target or target.get("subtype")
                or frame["id"] != self._target or "parentId" in frame or frame.get("unreachableUrl")
                or urlsplit(frame["url"]).scheme != "https"):
            raise ScreenStale
        doc, context = await _document(conn, None, tree)
        _require_https(frame, doc)
        if (not await _visible(conn, context)
                or await _top_document(conn) != (doc.frame_id, doc.loader_id)):
            raise ScreenStale
        return doc

    async def _capture_png(self, conn: _Conn, cast: _Cast | None, state, *, fast: bool):
        self._check()
        if cast:
            picture = await cast.take(conn, state)
            if isinstance(picture, str):
                try:
                    return self._decode_png(picture)
                except (ScreenStale, ValueError, struct.error):
                    pass
        png = (await conn.call("Page.captureScreenshot", {
            "format": "png", "captureBeyondViewport": False, "fromSurface": True,
            # Chromium 스크린캐스트와 같은 PNG 압축으로 입력 직전 바이트를 대조한다.
            "optimizeForSpeed": fast,
        }))["data"]
        return self._decode_png(png)

    @staticmethod
    def _decode_png(png):
        raw = base64.b64decode(png, validate=True)
        if raw[:16] != _PNG_SIGNATURE + b"\0\0\0\rIHDR":
            raise ScreenStale
        width, height = struct.unpack_from(">II", raw, 16)
        if not width or not height:
            raise ScreenStale
        return raw, png, width, height

    async def _snapshot(self, conn: _Conn, doc: _Document, expected: _DirectFrame | None = None, *, streaming=False):
        binding = doc.frame_id, doc.loader_id

        async def state():
            self._check()
            try:
                sessions = await conn.frames()
                path, node, view = await _input_state(conn, sessions, binding, require_https=True)
            except _Refused:
                if expected is not None:
                    raise
                return None
            if (path[0] != doc or (expected and (path, node, view) != expected.state)
                    or await _top_document(conn) != binding):
                raise ScreenStale
            return path, node, view

        # 커서 반 주기 안에서만 픽셀 일치를 다시 본다. 입력 이벤트는 이 반복 밖에서 보낸다.
        before = await state()
        cast = await _start_cast(conn, binding, "png") if streaming else None
        initial_focus = before and before[:2]
        settle_until = time.monotonic() + 0.6
        for retry_delay in (0.1, 0.4, None):
            raw, png, width, height = await self._capture_png(
                conn, cast, before, fast=expected.streaming if expected else streaming)
            after = await state() if before else None
            if not after or after[:2] != initial_focus:
                break
            if before == after or streaming and _same_wheel_target(before, after):
                digest = hashlib.sha256(raw).digest()
                if expected is None or digest == expected.digest:
                    if cast:
                        cast.save(after, png)
                    return after, digest, png, width, height
            if streaming or retry_delay is None:
                break
            if expected:
                await asyncio.sleep(retry_delay)
            else:
                # 새 화면을 읽을 때만 스크롤이 멎기를 기다린다. 이동 중에는 PNG를 만들지 않는다.
                view = after[2]
                while time.monotonic() < settle_until:
                    await asyncio.sleep(0.04)
                    self._check()
                    current = await _input_view(conn)
                    if current == view:
                        break
                    view = current
                else:
                    break
            before = await state()
            if not before or before[:2] != initial_focus:
                break
        # 초점 경로의 출처나 화면 위치가 불명확해도 같은 활성 문서의 그림은 표시할 수 있다.
        if expected is not None or await self._active(conn) != doc:
            raise ScreenStale
        return None, None, png, width, height

    def capture(self) -> dict:
        return self._read(streaming=False)

    def stream_capture(self) -> dict:
        return self._read(streaming=True)

    def _read(self, *, streaming: bool) -> dict:
        async def read(conn):
            last, pending = self._last, self._pending
            self._last = self._wheel_frame = self._pending = None
            # 내부 스크롤은 최상위 뷰포트 좌표가 그대로다. 휠 ACK 직후 이전 합성 화면을
            # 발급하지 않도록 다음 조회에서만 두 화면 주기 정도를 확보한다.
            remaining = self._wheel_ready - time.monotonic()
            if remaining > 0:
                await asyncio.sleep(remaining)
            doc = await self._active(conn)
            identifier = self._prefix + secrets.token_hex(16)
            if doc.origin != self.origin:
                if streaming and pending and pending[1] == doc:
                    identifier = pending[0]
                self._pending = identifier, doc
                return {"state": "confirm", "origin": doc.origin, "confirmation_id": identifier}
            if doc != self._document:
                # 앱이 이전 문서에서 쓰던 글을 새 화면에 전송하지 않도록 문서 전환을 한 번 알린다.
                self._document = doc
                self._prefix = secrets.token_hex(8)
                raise ScreenStale
            state, digest, png, width, height = await self._snapshot(conn, doc, streaming=streaming)
            if state is None:
                return {"state": "preview", "origin": doc.origin, "png": png, "width": width, "height": height}
            if (streaming and last and last.document == doc and last.state == state and last.digest == digest
                    and time.monotonic() < last.expires):
                identifier = last.identifier
            self._last = _DirectFrame(identifier, time.monotonic() + IDLE_SECONDS, doc, state, digest, streaming)
            if streaming:
                self._wheel_frame = self._last
            return {"frame_id": identifier, "origin": doc.origin, "png": png, "width": width, "height": height}

        return self._run(read, streaming=True) if streaming else self._run(read)

    @property
    def wheel_target(self):
        frame = self._wheel_frame
        return _wheel_target(frame.state) if frame else None

    def wheel(self, body: dict) -> None:
        async def send(capture):
            frame = self._wheel_frame
            self._last = None
            if not frame or not capture.cast or time.monotonic() >= frame.expires:
                raise ScreenStale
            if self._wheel_conn is None:
                self._wheel_conn = _Conn(await _connect(self._ws_url, _quiet), secure_input=True)
            event = await _wheel_event(self._wheel_conn, capture.cast.binding, frame.state, body, require_https=True)
            self._check()
            if time.monotonic() >= frame.expires:
                raise ScreenStale
            started = time.time()
            self._sent = True
            await self._wheel_conn.call(*event)
            capture.cast.scrolled(started)

        self._run(send)

    def apply(self, body: dict) -> None:
        async def send(conn):
            self._wheel_frame = None
            if "confirmation_id" in body:
                if not self._pending or self._pending[0] != body["confirmation_id"]:
                    raise ScreenStale
                (_, doc), self._pending = self._pending, None
                if await self._active(conn) != doc:
                    raise ScreenStale
                self._check()
                self._document = doc
                self._prefix = secrets.token_hex(8)
                return
            last = self._last
            if not last or body.get("frame_id") != last.identifier:
                raise ScreenStale
            self._last = None
            if time.monotonic() >= last.expires:
                raise ScreenStale
            # 캡처 전후의 초점 경로에서 활성 HTTPS 탭과 문서도 함께 확인한다.
            await self._snapshot(conn, last.document, last)
            if conn.cast:
                conn.cast.invalidate()
            for method, params in _input_events(body, last.state[2]):
                if await self._active(conn) != last.document:
                    raise ScreenStale
                self._check()
                if time.monotonic() >= last.expires:
                    raise ScreenStale
                self._sent = True
                await conn.call(method, params)
                if params.get("type") == "mouseWheel":
                    self._wheel_ready = time.monotonic() + 0.04

        self._run(send)


# -- 프로필 -----------------------------------------------------------------------------------------------------
def cdp_url_for(profile: str) -> str | None:
    """그 프로필의 Hermes 설정 `browser.cdp_url`. 없으면 헤드 프로세스 공통 `BROWSER_CDP_URL`, 그것도 없으면 None."""
    value = None
    try:
        from ..hermes_admin import _in_profile_home

        def work(_home: Path) -> object:
            from hermes_cli.config import load_config  # type: ignore[import-not-found]

            section = load_config().get("browser")
            return section.get("cdp_url") if isinstance(section, dict) else None

        value = _in_profile_home(profile, work)
    except Exception as exc:  # noqa: BLE001 - 설정을 읽지 못하면 화면이 없을 뿐이다
        log.debug("프로필 브라우저 설정을 읽지 못했습니다: %s", type(exc).__name__)
    url = value.strip() if isinstance(value, str) else ""
    if not url:
        url = os.environ.get("BROWSER_CDP_URL", "").strip()
    return url or None


async def _top_document(conn: _Conn) -> tuple[str, str] | None:
    """연결한 페이지의 최상위 문서 `(프레임 id, loaderId)`. 읽지 못하면 None."""
    frame = (await conn.call("Page.getFrameTree")).get("frameTree", {}).get("frame")
    if not isinstance(frame, dict) or frame.get("parentId"):
        return None
    fid, loader = frame.get("id"), frame.get("loaderId")
    if not isinstance(fid, str) or not fid or not isinstance(loader, str) or not loader:
        return None
    return fid, loader


async def _capture_document(cdp_url: str) -> tuple[bytes, tuple[str, str, str]] | None:
    chosen = await _choose(cdp_url)
    if chosen is None or not chosen[1]:
        return None
    target_id, ws_url = chosen[1], chosen[2]
    async with _connect(ws_url) as ws:
        conn = _Conn(ws)
        before = await _top_document(conn)
        if before is None or before[0] != target_id:
            return None
        frame = await _shoot(conn)
        after = await _top_document(conn)
    # 스크린샷 직전과 직후의 문서가 같을 때만 그 문서의 화면으로 본다.
    if frame is None or after != before:
        return None
    return frame, (cdp_url, target_id, before[1])


async def capture_profile_document(profile: str) -> tuple[bytes, tuple[str, str, str]] | None:
    """그 프로필의 CDP 주소에서 화면 한 장과 찍힌 문서 `(cdp_url, target_id, loader_id)`. 주소가 없거나, 스크린샷
    직전·직후의 최상위 문서가 다르거나, 실패·시간 초과면 None."""
    url = await asyncio.to_thread(cdp_url_for, profile)
    if not url:
        return None
    return await _guarded(_capture_document(url), 4.0, "브라우저 화면을 읽지 못했습니다", None)


async def capture_profile(profile: str) -> bytes | None:
    """그 프로필의 CDP 주소에서 화면 한 장(`capture_profile_document`의 그림만). 주소가 없으면 None."""
    captured = await capture_profile_document(profile)
    return captured[0] if captured else None


async def capture_profile_view(profile: str) -> View | None:
    """그 프로필의 CDP 주소에서 화면 한 장과 대상 페이지·보이는 영역(`cdp_url_for` + `capture_view`)."""
    url = await asyncio.to_thread(cdp_url_for, profile)
    return await capture_view(url) if url else None
