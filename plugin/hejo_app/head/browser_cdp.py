"""프로필의 Hermes 브라우저 설정(`browser.cdp_url`)이 가리키는 CDP 주소에서 현재 페이지 화면만 메모리로 읽고, 미리보기에서 사용자가 누른 자리를 그 페이지에 누른다.

특정 브라우저 제품에 묶이지 않는다(CDP를 여는 브라우저면 된다). 루프백 주소만 쓰고, 화면·좌표·숫자는 DB·디스크·로그에 남기지 않는다.
대상 페이지는 다른 클라이언트(AI 브라우저 도구)가 붙어 조작 중인 http(s) 페이지를 먼저 고르고, 없으면 `/json/list`의 첫 http(s) 페이지다.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import json
import logging
import math
import os
import ssl
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit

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
_DIGITS = frozenset("0123456789")


class _Refused(Exception):
    """조건이 맞지 않아 화면을 읽지·누르지 않는다(원인 문구는 로그에 쓰지 않는다)."""


@dataclass(frozen=True)
class View:
    """화면 한 장과 그 화면을 찍은 CDP 대상 페이지. `width`·`height`는 보이는 영역(CSS 픽셀)."""

    jpeg: bytes
    cdp_url: str
    target_id: str
    ws_url: str
    width: int
    height: int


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
                   ping_interval=None, close_timeout=1, logger=logger or log)


# 보안 입력 값을 싣는 연결의 로거. websockets는 로거가 DEBUG를 받으면 보낸 프레임 앞부분을 기록하므로, 이 로거는 늘 꺼 둔다.
_quiet = logging.getLogger(__name__ + ".secure")
_quiet.setLevel(logging.CRITICAL + 1)
_quiet.propagate = False


class _Conn:
    """요청·응답을 짝짓고, 호출자가 지정한 중단 알림은 내용 기록 없이 거절한다."""

    def __init__(self, ws, *, refuse_events: frozenset[str] = frozenset()):
        self._ws = ws
        self._refuse_events = refuse_events
        self._next = 0
        self.attached: list[dict] = []

    async def call(self, method: str, params: dict | None = None, session: str | None = None) -> dict:
        self._next += 1
        call_id = self._next
        message: dict = {"id": call_id, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._ws.send(json.dumps(message))
        while True:
            reply = json.loads(await self._ws.recv())
            if not isinstance(reply, dict):
                continue
            if reply.get("id") == call_id:
                result = reply.get("result")
                if "error" in reply or not isinstance(result, dict):
                    raise _Refused("cdp error")
                return result
            if self._refuse_events and reply.get("method") in self._refuse_events:
                raise _Refused("cdp event")
            if reply.get("method") == "Target.attachedToTarget" and len(self.attached) < _MAX_EVENTS:
                self.attached.append(reply)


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
        conn = _Conn(ws)
        size = _viewport(await conn.call("Page.getLayoutMetrics"))
        if size is None:
            return None
        frame = await _shoot(conn)
    if frame is None:
        return None
    return View(frame, cdp_url, target_id, ws_url, size[0], size[1])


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


async def _click(cdp_url: str, target_id: str, ws_url: str, x: float, y: float) -> bool:
    if not await _same_target(cdp_url, target_id, ws_url):
        return False
    async with _connect(ws_url) as ws:
        await _press(_Conn(ws), x, y)
    return True


def _finite(value: object) -> bool:
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


def _point(x: object, y: object) -> bool:
    return all(_finite(v) and v >= 0 for v in (x, y))


async def click(cdp_url: str, target_id: str, ws_url: str, x: float, y: float, *, timeout: float = 4.0) -> bool:
    """대상 페이지가 남아 있으면 CSS 픽셀 `(x, y)`에 왼쪽 단추 누름·뗌 한 번. 대상 없음·실패·시간 초과는 False."""
    if not _point(x, y):
        return False
    return await _guarded(_click(cdp_url, target_id, ws_url, x, y), timeout, "브라우저를 누르지 못했습니다", False)


# 숫자 키패드 찾기. 숫자 값은 식에 넣지 않고, 프레임마다 숫자별 가운데 좌표 표만 받아 서버가 고른다.
_KEYPAD_JS = r"""(() => {
  const vw = window.innerWidth, vh = window.innerHeight;
  const pressable = (el, style) => {
    const tag = el.tagName;
    if (tag === 'BUTTON' || tag === 'A') return true;
    if (tag === 'INPUT') { const t = (el.getAttribute('type') || '').toLowerCase(); return t === 'button' || t === 'submit'; }
    if ((el.getAttribute('role') || '').toLowerCase() === 'button' || el.hasAttribute('onclick')) return true;
    return style.cursor === 'pointer';
  };
  const label = (el) => el.tagName === 'INPUT' ? (el.value || '') : (el.innerText || '');
  const roots = [document], found = [], hits = new Set();
  for (let i = 0; i < roots.length && i < 256; i++) {
    for (const el of roots[i].querySelectorAll('*')) {
      if (el.shadowRoot) roots.push(el.shadowRoot);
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
  const out = {};
  for (const [el, text, cx, cy] of found) {
    let up = el.parentElement, inner = false;
    while (up) { if (hits.has(up)) { inner = true; break; } up = up.parentElement; }
    if (!inner) (out[text] = out[text] || []).push([cx, cy]);
  }
  return out;
})()"""


def _frame_ids(tree: object) -> list[str]:
    ids: list[str] = []
    stack = [tree]
    while stack and len(ids) < _MAX_FRAMES:
        node = stack.pop()
        if not isinstance(node, dict):
            continue
        frame = node.get("frame")
        if isinstance(frame, dict) and isinstance(frame.get("id"), str):
            ids.append(frame["id"])
        children = node.get("childFrames")
        if isinstance(children, list):
            stack.extend(reversed(children))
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
                    continue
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


class _Keypad(_FrameSessions):
    """대상 페이지(교차 출처 하위 프레임 포함)의 숫자 버튼 좌표를 찾는다."""

    def __init__(self, conn: _Conn):
        super().__init__(conn)
        self._worlds: dict[tuple[str | None, str], int] = {}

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
        result = await self._conn.call("Runtime.evaluate", {"expression": _KEYPAD_JS, "contextId": self._worlds[key],
                                                            "returnByValue": True, "silent": True}, session)
        value = result.get("result")
        if "exceptionDetails" in result or not isinstance(value, dict) or not isinstance(value.get("value"), dict):
            raise _Refused("keypad script")
        return value["value"]

    async def scan(self) -> dict[str, list[tuple[float, float]]]:
        """숫자 → 최상위 보이는 영역 기준 가운데 좌표 목록."""
        found: dict[str, list[tuple[float, float]]] = {}
        oopif_frames = {root for _parent, root in self._sessions.values()}
        frames = 0
        for session in [None, *self._sessions]:
            base = await self._origin(session)
            if base is None:
                continue
            tree = (await self._conn.call("Page.getFrameTree", None, session)).get("frameTree")
            ids = _frame_ids(tree)
            for index, frame_id in enumerate(ids):
                if index and frame_id in oopif_frames:
                    continue  # 다른 프로세스 프레임은 자기 세션에서 읽는다(두 번 세지 않는다)
                frames += 1
                if frames > _MAX_FRAMES:
                    raise _Refused("too many frames")
                offset = (0.0, 0.0) if index == 0 else await _owner_origin(self._conn, session, frame_id)
                if offset is None:
                    continue
                left, top = base[0] + offset[0], base[1] + offset[1]
                for digit, points in (await self._scan_frame(session, frame_id)).items():
                    if digit not in _DIGITS or not isinstance(points, list):
                        raise _Refused("keypad shape")
                    for point in points:
                        if not isinstance(point, list) or len(point) != 2 or not _point(*point):
                            raise _Refused("keypad shape")
                        found.setdefault(digit, []).append((left + point[0], top + point[1]))
        return found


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


# -- 보안 입력(75차) ---------------------------------------------------------------------------------------------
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
_USABLE_FN = "function () {" + _ACTIVE_JS + r"""
  if (!this.isConnected || this.ownerDocument !== document || active() !== this) return false;
  if (this.tagName === 'INPUT' || this.tagName === 'TEXTAREA') {
    const types = ['text', 'tel', 'number', 'email', 'password', 'search', 'url'];
    return !this.matches(':disabled') && !this.readOnly && (this.tagName === 'TEXTAREA' || types.includes(this.type));
  }
  return this.isContentEditable === true;
}"""

_ORIGIN_JS = "location.origin"
_MAX_ORIGIN = 2048


@dataclass(frozen=True)
class _Document:
    frame_id: str
    loader_id: str
    origin: str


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


async def _page_origin(conn: _Conn) -> str | None:
    result = await conn.call("Runtime.evaluate", {"expression": _ORIGIN_JS, "returnByValue": True, "silent": True})
    value = result.get("result")
    if "exceptionDetails" in result or not isinstance(value, dict):
        return None
    return _http_origin(value.get("value"))


async def _focus_path(conn: _Conn, sessions: _FrameSessions) -> tuple[tuple[_Document, ...], int, str | None]:
    """최상위 문서부터 활성 iframe만 따라가며 문서 경로, 입력 노드와 해당 연결의 전송 세션을 구한다."""
    path: list[_Document] = []
    session = expected = None
    tree = (await conn.call("Page.getFrameTree")).get("frameTree")
    while len(path) < _MAX_FRAMES:
        frame = tree.get("frame") if isinstance(tree, dict) else None
        if not isinstance(frame, dict):
            raise _Refused("missing frame")
        fid, loader = frame.get("id"), frame.get("loaderId")
        if (not isinstance(fid, str) or not fid or not isinstance(loader, str) or not loader
                or (expected is not None and fid != expected) or any(doc.frame_id == fid for doc in path)):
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
        path.append(_Document(fid, loader, origin))
        result = await conn.call("Runtime.evaluate", {"expression": _FOCUS_JS, "contextId": context,
                                                       "returnByValue": False, "silent": True}, session)
        value = result.get("result", {})
        obj = value.get("objectId")
        if "exceptionDetails" in result or value.get("subtype") != "node" or not isinstance(obj, str) or not obj:
            raise _Refused("missing focus")
        node = (await conn.call("DOM.describeNode", {"objectId": obj, "depth": 0}, session)).get("node", {})
        backend = node.get("backendNodeId")
        if type(backend) is not int or backend <= 0:
            raise _Refused("missing node")
        if node.get("nodeName") not in ("IFRAME", "FRAME"):
            check = await conn.call("Runtime.callFunctionOn", {"objectId": obj, "functionDeclaration": _USABLE_FN,
                                                                "returnByValue": True, "silent": True}, session)
            if "exceptionDetails" in check or check.get("result", {}).get("value") is not True:
                raise _Refused("not focused or editable")
            return tuple(path), backend, session

        expected = node.get("frameId")
        if not isinstance(expected, str) or not expected:
            raise _Refused("missing child frame")
        child = sessions.child(session, expected)
        if child is not None:
            session = child
            tree = (await conn.call("Page.getFrameTree", None, session)).get("frameTree")
        else:
            matches = [t for t in tree.get("childFrames", []) if t.get("frame", {}).get("id") == expected]
            if len(matches) != 1:
                raise _Refused("ambiguous child frame")
            tree = matches[0]
    raise _Refused("frame depth")


async def _focus_snapshot(cdp_url: str, element: bool) -> Focus | None:
    chosen = await _choose(cdp_url)
    if chosen is None or not chosen[1]:
        return None
    target_id, ws_url = chosen[1], chosen[2]
    async with _connect(ws_url, _quiet) as ws:
        conn = _Conn(ws)
        if not element:
            origin = await _page_origin(conn)
            return Focus(cdp_url, target_id, ws_url, origin, top_origin=origin) if origin else None
        sessions = _FrameSessions(conn)
        await sessions.attach()
        path, node, _ = await _focus_path(conn, sessions)
        return Focus(cdp_url, target_id, ws_url, path[-1].origin, node, path[0].origin, path)


async def focus_snapshot(cdp_url: str, *, element: bool = True, timeout: float = 4.0) -> Focus | None:
    """선택한 탭의 초점 글자 입력 요소와 수신 출처를 기억한다. 숫자판은 최상위 출처만 확인한다."""
    return await _guarded(_focus_snapshot(cdp_url, element), timeout, "보안 입력 대상을 읽지 못했습니다", None)


async def _insert_text(focus: Focus, value: str) -> bool:
    if (not focus.documents or focus.node is None or focus.top_origin != focus.documents[0].origin
            or focus.origin != focus.documents[-1].origin
            or not await _same_target(focus.cdp_url, focus.target_id, focus.ws_url)):
        return False
    async with _connect(focus.ws_url, _quiet) as ws:
        conn = _Conn(ws)
        sessions = _FrameSessions(conn)
        await sessions.attach()
        before = await _focus_path(conn, sessions)
        path, node, session = before
        if path != focus.documents or node != focus.node:
            return False
        await conn.call("DOM.focus", {"backendNodeId": node}, session)
        if await _focus_path(conn, sessions) != before:
            return False
        await conn.call("Input.insertText", {"text": value}, session)
    return True


async def insert_text(focus: Focus, value: str, *, timeout: float = 4.0) -> bool:
    """재초점 전후 문서·출처·초점 요소가 일치할 때만 해당 세션으로 한 번 전송한다.
    응답 유실도 False이므로 미입력으로 단정하거나 다시 보내지 않는다.
    값은 로그·예외 문구에 싣지 않고, 값을 보내는 연결은 프레임 기록을 남기지 않는다."""
    if not isinstance(value, str) or not value:
        return False
    return await _guarded(_insert_text(focus, value), timeout, "보안 입력을 넣지 못했습니다", False)


async def _press_keypad(focus: Focus, digits: str) -> int | None:
    if not await _same_target(focus.cdp_url, focus.target_id, focus.ws_url):
        return None
    async with _connect(focus.ws_url) as ws:
        conn = _Conn(ws)
        if await _page_origin(conn) != focus.origin:
            return None
        size = _viewport(await conn.call("Page.getLayoutMetrics"))
    if size is None:
        return None
    return await _press_digits(focus.cdp_url, focus.target_id, focus.ws_url, digits, size[0], size[1])


async def press_keypad(focus: Focus, digits: str, *, timeout: float = 8.0) -> int | None:
    """같은 대상·같은 출처일 때만 숫자 키패드 입력(`press_digits`와 같은 방식)으로 누른다. 누른 수, 숫자 버튼을 찾지 못하면
    아무것도 누르지 않고 `KEYPAD_NOT_FOUND`(0), 대상·출처가 바뀌었거나 실패하면 None."""
    if not isinstance(digits, str) or not digits or not set(digits) <= _DIGITS:
        return None
    return await _guarded(_press_keypad(focus, digits), timeout, "보안 입력 숫자 버튼을 누르지 못했습니다", None)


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


async def capture_profile(profile: str) -> bytes | None:
    """그 프로필의 CDP 주소에서 화면 한 장(`cdp_url_for` + `capture`). 주소가 없으면 None."""
    url = await asyncio.to_thread(cdp_url_for, profile)
    return await capture(url) if url else None


async def capture_profile_view(profile: str) -> View | None:
    """그 프로필의 CDP 주소에서 화면 한 장과 대상 페이지·보이는 영역(`cdp_url_for` + `capture_view`)."""
    url = await asyncio.to_thread(cdp_url_for, profile)
    return await capture_view(url) if url else None
