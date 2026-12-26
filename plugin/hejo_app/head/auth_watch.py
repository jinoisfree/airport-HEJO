"""인증 대기 카드(`wait`)가 지켜보는 탭의 변화 감시와 `show` 요소 그림.

발급 때 확인된 탭 증명 `(frameId, loaderId)`의 최상위 문서 하나만 본다. `show` 선택자는 발급 때 한 번만 실행해 찾은 요소를
노드(`backendNodeId`)로 고정하고 다시 실행하지 않는다. 루프백 CDP 주소만 쓰고(`browser_cdp`의 검사), 그림·주소·선택자는
DB·디스크·로그에 남기지 않는다. 페이지 스크립트가 바꿀 수 없도록 판정 스크립트는 격리 세계에서 돌린다.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import json
import logging
import math
import struct
import zlib
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass, field

from .browser_cdp import _connect, _endpoint, _get_json, _http_origin, _ws_ok

log = logging.getLogger(__name__)

# 그림을 싣는 연결의 로거. websockets는 로거가 DEBUG를 받으면 받은 프레임 앞부분을 기록하므로 늘 꺼 둔다.
_quiet = logging.getLogger(__name__ + ".frames")
_quiet.setLevel(logging.CRITICAL + 1)
_quiet.propagate = False

MAX_SIDE = 1024                       # 그림 한 변 상한(픽셀)
MIN_SIDE = 32                         # 요소 상자·그림 한 변 하한(픽셀)
MAX_IMAGE_BYTES = 512 * 1024          # 그림 PNG 크기 상한
MAX_SHOW = 200                        # `show` 선택자 길이 상한
MAX_TEXT = 16                         # 허용 요소의 글자 수 상한(공백 제외, 코드 포인트)
_MAX_NODES = 2000                     # 허용 조건을 볼 하위 노드 수 상한(넘으면 허용하지 않는다)
_MAX_PIXELS = 16_000_000              # 풀어 볼 화면 한 장의 화소 수 상한
_WORLD = "hejo_auth_watch"
_PNG = b"\x89PNG\r\n\x1a\n"
# 자신이거나 안에 있으면 허용하지 않는 요소(입력칸과 다른 문서를 담는 요소).
_BLOCKED = frozenset({"INPUT", "TEXTAREA", "SELECT", "IFRAME", "FRAME", "OBJECT", "EMBED", "PORTAL", "FENCEDFRAME"})
_MEDIA = frozenset({"IMG", "CANVAS", "SVG"})          # 글자 수를 보지 않는 그림 요소
_SILENT = frozenset({"SCRIPT", "STYLE"})              # 화면에 글자로 보이지 않는 요소
# 표본 지점(상자 너비·높이 비율). 가운데를 포함한 5×5 격자가 모두 그 노드나 자손이어야 가려지지 않은 것으로 본다.
_STEPS = (0.5, 0.1, 0.3, 0.7, 0.9)
_PROBES = tuple((x, y) for x in _STEPS for y in _STEPS)

# 최상위 문서에서만 찾는다. 선택자는 식에 넣지 않고 인자로만 넘긴다. 잘못된 선택자는 찾지 못한 것이다.
_FIND_FN = r"""function (selector) {
  let found;
  try { found = document.querySelectorAll(selector); } catch { return null; }
  return found.length === 1 ? found[0] : null;
}"""
# 고정 노드가 같은 문서에 붙어 있고 보이면 상자(보이는 영역 기준 CSS 픽셀)와 스크롤·보이는 영역·배율. 아니면 null.
# 손가락 확대(시각 영역 배율·이동)가 있으면 화면과 상자 좌표가 어긋나므로 받지 않는다.
_MEASURE_FN = r"""function () {
  if (this.nodeType !== 1 || !this.isConnected || this.ownerDocument !== document || this.getRootNode() !== document ||
      !this.checkVisibility({checkOpacity: true, checkVisibilityCSS: true})) return null;
  const v = visualViewport;
  if (v && (v.scale !== 1 || v.offsetLeft !== 0 || v.offsetTop !== 0)) return null;
  const r = this.getBoundingClientRect();
  return [r.left, r.top, r.width, r.height, scrollX, scrollY, innerWidth, innerHeight, devicePixelRatio];
}"""
_ATTACHED_FN = "function () { return this.isConnected && this.ownerDocument === document; }"
# 닫힌 그림자 트리 안의 노드도 그 트리의 주인을 따라 올라간다.
_CONTAINS_FN = r"""function (hit) {
  for (let n = hit, i = 0; n && i < 4096; i++) {
    if (n === this) return true;
    n = n.parentNode ?? (n instanceof ShadowRoot ? n.host : null);
  }
  return false;
}"""


class _Refused(Exception):
    """조건이 맞지 않아 읽지 않는다(원인 문구는 로그에 쓰지 않는다)."""


class _CdpError(Exception):
    """CDP가 오류로 답했다. 연결 끊김·시간 초과와 구별한다."""


class _NodeMissing(_CdpError):
    """브라우저가 그 노드가 없다고 답했다."""


class _NodeOutside(_CdpError):
    """노드가 그 문맥의 문서에 속하지 않는다고 답했다. 격리 문맥이 사라졌을 때도 같은 답이 온다."""


# Chromium은 노드 없음과 다른 실패에 같은 코드(-32000)를 주므로 고정된 문구로만 가린다. 모르는 문구는 조회 실패다.
_NODE_ERRORS = (("No node with given id found", _NodeMissing),
                ("Node with given id does not belong to the document", _NodeOutside))


@dataclass(frozen=True)
class Watch:
    """대기 카드가 지켜보는 탭. 공개 값은 불변이며 연결마다 달라지는 세션·객체 ID는 담지 않는다.

    `url`은 탐색 기록의 현재 주소, `frame_url`은 최상위 프레임 주소(조각 포함)다. `node`는 `show`로 고정한 요소의
    `backendNodeId`이고, `popups`는 발급 때 이미 열려 있던 이 탭의 팝업이다. `_opened`는 감시 중 본 발급 뒤 팝업 id만
    모으는 내부 기록이다(값·그림은 담지 않는다)."""

    cdp_url: str
    target_id: str
    loader_id: str
    url: str
    frame_url: str
    origin: str
    show: str | None = None
    node: int | None = None
    popups: frozenset[str] = frozenset()
    _opened: set[str] = field(default_factory=set, compare=False, repr=False)


@dataclass(frozen=True)
class _State:
    frame_id: str
    loader_id: str
    url: str
    frame_url: str
    origin: str


class _Cdp:
    """브라우저 연결 하나에서 요청·응답을 짝짓는다(평탄화한 탭 세션 포함). 알림은 내용 기록 없이 버린다."""

    def __init__(self, ws):
        self._ws = ws
        self._next = 0

    async def call(self, method: str, params: dict | None = None, session: str | None = None) -> dict:
        self._next += 1
        call_id = self._next
        message: dict = {"id": call_id, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._ws.send(json.dumps(message))
        while True:
            reply = json.loads(await self._ws.recv())
            if not isinstance(reply, dict) or reply.get("id") != call_id:
                continue
            result = reply.get("result")
            if reply.get("sessionId") != session or "error" in reply or not isinstance(result, dict):
                error = reply.get("error")
                message = error.get("message") if isinstance(error, dict) else None
                raise next((kind for text, kind in _NODE_ERRORS if message == text), _CdpError)(method)
            return result


@asynccontextmanager
async def _open(cdp_url: str) -> AsyncIterator[_Cdp]:
    """루프백 CDP의 브라우저 연결. 루프백이 아니거나 디버거 주소가 다른 호스트·포트면 거절한다."""
    endpoint = _endpoint(cdp_url)
    if endpoint is None:
        raise _Refused("endpoint")
    version = await _get_json(*endpoint, "/json/version")
    ws_url = version.get("webSocketDebuggerUrl") if isinstance(version, dict) else None
    if not _ws_ok(ws_url, *endpoint):
        raise _Refused("debugger")
    async with _connect(ws_url, _quiet) as ws:
        yield _Cdp(ws)


async def _guard(work, timeout: float, default):
    try:
        async with asyncio.timeout(timeout):
            return await work
    except asyncio.CancelledError:
        raise
    except Exception as exc:  # noqa: BLE001 - 원인 문구(주소·페이지 값이 섞일 수 있음)는 남기지 않는다
        log.debug("인증 대기 탭을 읽지 못했습니다: %s", type(exc).__name__)
        return default


def _finite(value: object) -> bool:
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


async def _pages(conn: _Cdp) -> list[dict]:
    """브라우저의 페이지 탭 정보 목록. 형식이 어긋나면 읽지 못한 것으로 본다."""
    infos = (await conn.call("Target.getTargets")).get("targetInfos")
    if not isinstance(infos, list):
        raise _CdpError("targets")
    pages = []
    for info in infos:
        if not isinstance(info, dict) or info.get("type") != "page":
            continue
        if not isinstance(info.get("targetId"), str) or not info["targetId"]:
            raise _CdpError("target id")
        pages.append(info)
    return pages


async def _attach(conn: _Cdp, target_id: str) -> str:
    session = (await conn.call("Target.attachToTarget", {"targetId": target_id, "flatten": True})).get("sessionId")
    if not isinstance(session, str) or not session:
        raise _CdpError("session")
    return session


async def _state(conn: _Cdp, session: str) -> _State:
    """최상위 프레임·문서와 현재 주소. 주소는 탐색 기록과 프레임 둘 다 본다(조각·`pushState` 포함)."""
    tree = (await conn.call("Page.getFrameTree", None, session)).get("frameTree")
    frame = tree.get("frame") if isinstance(tree, dict) else None
    if not isinstance(frame, dict) or frame.get("parentId"):
        raise _CdpError("frame")
    values = frame.get("id"), frame.get("loaderId"), frame.get("url"), frame.get("securityOrigin")
    fragment = frame.get("urlFragment", "")
    if not all(isinstance(v, str) and v for v in values[:3]) or not isinstance(values[3], str) \
            or not isinstance(fragment, str):
        raise _CdpError("frame")
    history = await conn.call("Page.getNavigationHistory", None, session)
    entries, index = history.get("entries"), history.get("currentIndex")
    if not isinstance(entries, list) or type(index) is not int or not 0 <= index < len(entries) \
            or not isinstance(entries[index], dict) or not isinstance(entries[index].get("url"), str):
        raise _CdpError("history")
    return _State(values[0], values[1], entries[index]["url"], values[2] + fragment, values[3])


async def _world(conn: _Cdp, session: str, frame_id: str) -> int:
    world = await conn.call("Page.createIsolatedWorld", {"frameId": frame_id, "worldName": _WORLD}, session)
    context = world.get("executionContextId")
    if type(context) is not int or context <= 0:
        raise _CdpError("world")
    return context


async def _self_origin(conn: _Cdp, session: str, context: int) -> str | None:
    # sandbox로 불투명해진 문서는 location.origin이 URL 출처여도 self.origin이 null이다.
    result = await conn.call("Runtime.evaluate", {"expression": "self.origin", "contextId": context,
                                                 "returnByValue": True, "silent": True}, session)
    if "exceptionDetails" in result:
        return None
    return _http_origin((result.get("result") or {}).get("value"))


async def _call(conn: _Cdp, session: str, obj: str, function: str, *args: dict) -> object:
    result = await conn.call("Runtime.callFunctionOn", {
        "objectId": obj, "functionDeclaration": function, "arguments": list(args),
        "returnByValue": True, "silent": True}, session)
    if "exceptionDetails" in result:
        raise _CdpError("script")
    return (result.get("result") or {}).get("value")


async def _resolve(conn: _Cdp, session: str, context: int, backend: int) -> str:
    """노드를 격리 세계의 객체로 얻는다. 노드가 없어졌으면 `_NodeMissing`, 문서 밖이면 `_NodeOutside`, 그 밖의 조회
    실패는 `_CdpError`."""
    resolved = await conn.call("DOM.resolveNode", {"backendNodeId": backend, "executionContextId": context}, session)
    obj = (resolved.get("object") or {}).get("objectId")
    if not isinstance(obj, str) or not obj:
        raise _CdpError("node")
    return obj


async def _measure(conn: _Cdp, session: str, obj: str) -> tuple[float, ...] | None:
    box = await _call(conn, session, obj, _MEASURE_FN)
    if not isinstance(box, list) or len(box) != 9 or not all(_finite(v) for v in box):
        return None
    if not (box[2] > 0 and box[3] > 0 and box[6] > 0 and box[7] > 0 and box[8] > 0):
        return None
    return tuple(box)


def _inside(box: tuple[float, ...]) -> bool:
    """상자 전체가 보이는 영역 안에 있고 각 변이 하한 이상인가."""
    left, top, width, height, _sx, _sy, vw, vh, _dpr = box
    return width >= MIN_SIDE and height >= MIN_SIDE and left >= 0 and top >= 0 and left + width <= vw \
        and top + height <= vh


async def _allowed(conn: _Cdp, session: str, backend: int) -> bool:
    """허용 요소인가: `img`·`canvas`·`svg`, 또는 공백을 뺀 글자가 `MAX_TEXT`자 이하인 요소. 어느 쪽이든 자신과 하위
    (닫힌 그림자 트리 포함)에 입력칸·프레임이 없어야 한다. 하위 트리를 다 받지 못하면 허용하지 않는다."""
    node = (await conn.call("DOM.describeNode", {"backendNodeId": backend, "depth": -1, "pierce": True},
                            session)).get("node")
    if not isinstance(node, dict) or node.get("nodeType") != 1:
        return False
    media = str(node.get("nodeName", "")).upper() in _MEDIA
    text = count = 0
    stack: list[tuple[object, bool]] = [(node, False)]
    while stack:
        item, silent = stack.pop()
        count += 1
        if count > _MAX_NODES or not isinstance(item, dict):
            return False
        name = str(item.get("nodeName", "")).upper()
        if name in _BLOCKED or "contentDocument" in item:
            return False
        if item.get("nodeType") in (3, 4) and not silent:
            value = item.get("nodeValue")
            text += len("".join(value.split())) if isinstance(value, str) else 0
        children = item.get("children", [])
        roots = item.get("shadowRoots", [])
        if not isinstance(children, list) or not isinstance(roots, list):
            return False
        expected = item.get("childNodeCount")
        if type(expected) is int and expected > len(children):
            return False
        stack.extend((child, silent or name in _SILENT) for child in [*children, *roots])
    return media or text <= MAX_TEXT


async def _uncovered(conn: _Cdp, session: str, frame_id: str, context: int, obj: str,
                     box: tuple[float, ...]) -> bool:
    """표본 지점마다 맨 위 노드가 고정 노드나 그 자손인가(`pointer-events:none`인 덮개도 덮개로 본다).
    `DOM.getNodeForLocation`은 문서 좌표를 받으므로 스크롤 위치를 더한다."""
    left, top, width, height, sx, sy = box[:6]
    hits = set()
    for fx, fy in _PROBES:
        hit = await conn.call("DOM.getNodeForLocation", {
            "x": math.floor(sx + left + width * fx), "y": math.floor(sy + top + height * fy),
            "includeUserAgentShadowDOM": False, "ignorePointerEventsNone": True}, session)
        backend = hit.get("backendNodeId")
        if hit.get("frameId") != frame_id or type(backend) is not int or backend <= 0:
            return False
        hits.add(backend)
    for backend in hits:
        other = await _resolve(conn, session, context, backend)
        if await _call(conn, session, obj, _CONTAINS_FN, {"objectId": other}) is not True:
            return False
    return True


# -- 발급 ------------------------------------------------------------------------------------------------------
async def _find(conn: _Cdp, session: str, frame_id: str, context: int, show: str) -> int | None:
    """발급 때도 `capture`와 같은 조건(상자 전체가 보이는 영역 안, 각 변 `MIN_SIDE` 이상, 가려지지 않음, 허용 요소)을
    요구한다. 그림을 줄 수 없는 카드를 만들지 않는다."""
    result = await conn.call("Runtime.callFunctionOn", {
        "functionDeclaration": _FIND_FN, "executionContextId": context, "arguments": [{"value": show}],
        "returnByValue": False, "silent": True}, session)
    value = result.get("result") or {}
    obj = value.get("objectId")
    if "exceptionDetails" in result or value.get("subtype") != "node" or not isinstance(obj, str) or not obj:
        return None
    node = (await conn.call("DOM.describeNode", {"objectId": obj, "depth": 0}, session)).get("node") or {}
    backend = node.get("backendNodeId")
    if type(backend) is not int or backend <= 0:
        return None
    box = await _measure(conn, session, obj)
    if box is None or not _inside(box) or not await _allowed(conn, session, backend):
        return None
    if not await _uncovered(conn, session, frame_id, context, obj, box):
        return None
    return backend


async def _snapshot(cdp_url: str, binding: tuple[str, str], show: str | None) -> Watch | None:
    target_id, loader_id = binding
    async with _open(cdp_url) as conn:
        pages = await _pages(conn)
        if [p["targetId"] for p in pages].count(target_id) != 1:
            return None
        popups = frozenset(p["targetId"] for p in pages if p.get("openerId") == target_id)
        session = await _attach(conn, target_id)
        state = await _state(conn, session)
        if (state.frame_id, state.loader_id) != (target_id, loader_id):
            return None
        context = await _world(conn, session, state.frame_id)
        origin = await _self_origin(conn, session, context)
        if origin is None or origin != state.origin:
            return None
        node = None
        if show is not None:
            node = await _find(conn, session, state.frame_id, context, show)
            if node is None:
                return None
        # 찾는 사이에 문서·주소가 바뀌었다면 고정하지 않는다.
        if await _state(conn, session) != state:
            return None
        return Watch(cdp_url, target_id, loader_id, state.url, state.frame_url, origin, show, node, popups)


async def snapshot(cdp_url: str, *, binding: tuple[str, str], show: str | None = None,
                   timeout: float = 10.0) -> Watch | None:
    """탭 증명 `(frameId, loaderId)`가 현재 탭 하나의 최상위 프레임·문서와 같을 때만 감시를 시작한다.

    `show`(1~200자 CSS 선택자)는 최상위 문서에서만 한 번 실행한다. 일치가 정확히 하나이고, 그 요소가 허용 요소이며
    `capture`가 요구하는 조건(상자 전체가 보이는 영역 안, 각 변 `MIN_SIDE` 이상, 가려지지 않음)을 지금 만족할 때만 그
    노드를 고정한다. 그 밖·실패·시간 초과는 None(헤드가 스크롤한 뒤 다시 요청한다)."""
    if (not isinstance(binding, tuple) or len(binding) != 2
            or not all(isinstance(v, str) and v for v in binding)):
        return None
    if show is not None and (not isinstance(show, str) or not 1 <= len(show) <= MAX_SHOW):
        return None
    if _endpoint(cdp_url) is None:
        return None
    return await _guard(_snapshot(cdp_url, binding, show), timeout, None)


def origin(watch: Watch) -> str:
    """카드에 보일 최상위 출처."""
    return watch.origin


# -- 감시 ------------------------------------------------------------------------------------------------------
async def _changed(watch: Watch) -> bool:
    async with _open(watch.cdp_url) as conn:
        pages = await _pages(conn)
        ids = {p["targetId"] for p in pages}
        if watch.target_id not in ids:
            return True                                   # 탭이 닫혔다
        watch._opened.update(p["targetId"] for p in pages
                             if p.get("openerId") == watch.target_id and p["targetId"] not in watch.popups)
        if watch._opened - ids:
            return True                                   # 발급 뒤 이 탭이 연 팝업이 닫혔다
        session = await _attach(conn, watch.target_id)
        state = await _state(conn, session)
        if (state.frame_id, state.loader_id, state.url, state.frame_url) != (
                watch.target_id, watch.loader_id, watch.url, watch.frame_url):
            return True                                   # 문서 교체 또는 주소 변경
        if watch.node is None:
            return False
        context = await _world(conn, session, state.frame_id)
        try:
            obj = await _resolve(conn, session, context, watch.node)
        except _NodeMissing:
            return True                                   # 같은 문서에서 노드를 찾을 수 없다(소멸)
        except _NodeOutside:
            await _self_origin(conn, session, context)    # 문맥이 사라진 것이면 여기서 `_CdpError`(다시 확인)
            return True                                   # 문맥이 살아 있으므로 노드가 다른 문서로 옮겨졌다
        return await _call(conn, session, obj, _ATTACHED_FN) is False   # 떨어져 나갔거나 다른 노드로 교체됐다


async def changed(watch: Watch, *, timeout: float = 4.0) -> bool:
    """최상위 문서 교체, 주소 변경(조각·기록 변경 포함), 탭 종료, 발급 뒤 이 탭이 연 팝업의 종료, 고정 노드의 소멸·교체면
    True. 연결 실패·CDP 일시 오류·시간 초과는 False(계속 대기). 같은 노드의 그림만 바뀐 것은 변화가 아니다."""
    return await _guard(_changed(watch), timeout, False)


async def _open_documents(cdp_url: str) -> frozenset[tuple[str, str]]:
    async with _open(cdp_url) as conn:
        documents = set()
        for page in await _pages(conn):
            state = await _state(conn, await _attach(conn, page["targetId"]))
            documents.add((page["targetId"], state.loader_id))
        return frozenset(documents)


async def open_documents(cdp_url: str, *, timeout: float = 4.0) -> frozenset[tuple[str, str]] | None:
    """그 브라우저에 열려 있는 모든 페이지 탭의 `(target_id, 최상위 문서 loaderId)`. 하나라도 읽지 못하면 None."""
    if _endpoint(cdp_url) is None:
        return None
    return await _guard(_open_documents(cdp_url), timeout, None)


# -- 그림 ------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class _Frame:
    """푼 화면 한 장. `rows`는 행마다 필터를 푼 화소 값(큰 정수)이다."""

    width: int
    height: int
    channels: int
    rows: tuple[int, ...]


def _decode(data: object) -> _Frame | None:
    """빠른 인코딩(`optimizeForSpeed`)으로 찍은 화면 PNG를 푼다. 8비트 RGB·RGBA, 비월행, 행 필터 None·Up만 받는다.
    그 밖의 형식은 풀지 않는다(그림 없음)."""
    if not isinstance(data, str):
        return None
    try:
        image = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not image.startswith(_PNG):
        return None
    pos, header, idat = len(_PNG), None, []
    while pos + 12 <= len(image):
        length, kind = struct.unpack(">I4s", image[pos:pos + 8])
        end = pos + 12 + length
        if end > len(image):
            return None
        body = image[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            header = body
        elif kind == b"IDAT":
            idat.append(body)
        elif kind == b"IEND":
            break
        pos = end
    if header is None or len(header) != 13:
        return None
    width, height, depth, color, _compression, _filter, interlace = struct.unpack(">IIBBBBB", header)
    channels = {2: 3, 6: 4}.get(color)
    if depth != 8 or channels is None or interlace or not 0 < width * height <= _MAX_PIXELS:
        return None
    stride = width * channels
    expected = (stride + 1) * height
    inflater = zlib.decompressobj()
    try:
        raw = inflater.decompress(b"".join(idat), expected)
    except zlib.error:
        return None
    if len(raw) != expected or inflater.unconsumed_tail:
        return None
    # Up 필터는 바이트마다 윗줄 값을 256으로 나눈 나머지로 더한다. 큰 정수 한 번에 자리올림 없이 더한다.
    low = int.from_bytes(b"\x7f" * stride, "big")
    high = int.from_bytes(b"\x80" * stride, "big")
    rows, previous = [], 0
    for y in range(height):
        start = y * (stride + 1)
        line = int.from_bytes(raw[start + 1:start + 1 + stride], "big")
        if raw[start] == 2:
            line = ((line & low) + (previous & low)) ^ ((line ^ previous) & high)
        elif raw[start] != 0:
            return None
        rows.append(line)
        previous = line
    return _Frame(width, height, channels, tuple(rows))


def _encode(width: int, height: int, channels: int, rows: list[bytes]) -> bytes:
    def chunk(kind: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", width, height, 8, 2 if channels == 3 else 6, 0, 0, 0)
    data = zlib.compress(b"".join(b"\0" + row for row in rows), 9)
    return _PNG + chunk(b"IHDR", header) + chunk(b"IDAT", data) + chunk(b"IEND", b"")


def _crop(frame: _Frame, box: tuple[float, ...]) -> bytes | None:
    """화면에서 상자만 잘라 PNG로 만든다. 한 변이 `MAX_SIDE`를 넘거나 PNG가 `MAX_IMAGE_BYTES`를 넘으면 정수 배로 솎아
    줄인다(가장 가까운 화소). 줄인 뒤 한 변이 `MIN_SIDE` 미만이면 None."""
    left, top, width, height, _sx, _sy, vw, vh, _dpr = box
    fx, fy = frame.width / vw, frame.height / vh
    # 화면 크기가 보이는 영역과 같은 비율이어야 CSS 상자를 화소로 옮길 수 있다.
    if abs(fx - fy) * max(vw, vh) > 1:
        return None
    x0, x1 = max(0, round(left * fx)), min(frame.width, round((left + width) * fx))
    y0, y1 = max(0, round(top * fy)), min(frame.height, round((top + height) * fy))
    cw, chh, c = x1 - x0, y1 - y0, frame.channels
    stride = frame.width * c
    if cw < MIN_SIDE or chh < MIN_SIDE:
        return None
    lines = [frame.rows[y].to_bytes(stride, "big")[x0 * c:x1 * c] for y in range(y0, y1)]
    step = max(1, math.ceil(max(cw, chh) / MAX_SIDE))
    while True:
        ow, oh = math.ceil(cw / step), math.ceil(chh / step)
        if min(ow, oh) < MIN_SIDE:
            return None
        picked = []
        for line in lines[::step]:
            if step > 1:
                out = bytearray(ow * c)
                for channel in range(c):
                    out[channel::c] = line[channel::step * c]
                line = bytes(out)
            picked.append(line)
        image = _encode(ow, oh, c, picked)
        if len(image) <= MAX_IMAGE_BYTES:
            return image
        step += 1


async def _inspect(conn: _Cdp, session: str, context: int, watch: Watch) -> tuple[float, ...] | None:
    """캡처 전후 확인: 같은 문서·출처, 노드 연결·가시성, 상자 전체가 보이는 영역 안, 가려지지 않음, 허용 조건."""
    state = await _state(conn, session)
    if (state.frame_id, state.loader_id, state.origin) != (watch.target_id, watch.loader_id, watch.origin):
        return None
    if await _self_origin(conn, session, context) != watch.origin:
        return None
    obj = await _resolve(conn, session, context, watch.node)
    box = await _measure(conn, session, obj)
    if box is None or not _inside(box):
        return None
    if not await _allowed(conn, session, watch.node):
        return None
    if not await _uncovered(conn, session, state.frame_id, context, obj, box):
        return None
    return box


async def _shoot(conn: _Cdp, session: str) -> _Frame | None:
    """보이는 영역 전체를 한 장 찍는다. 영역 자르기(`clip`)는 쓰지 않는다: Chromium은 자를 때 장치 흉내를 바꿔 다른 연결의
    배율 흉내를 풀고, 스크롤된 페이지에서 엉뚱한 영역을 찍는 일이 시험에서 확인됐다. 자르기는 `_crop`이 메모리에서 한다."""
    result = await conn.call("Page.captureScreenshot", {
        "format": "png", "optimizeForSpeed": True, "captureBeyondViewport": False, "fromSurface": True}, session)
    # 풀기·자르기는 큰 화면에서 시간이 걸리므로 이벤트 루프 밖에서 한다.
    return await asyncio.to_thread(_decode, result.get("data"))


async def _capture(watch: Watch) -> bytes | None:
    if watch.node is None:
        return None
    async with _open(watch.cdp_url) as conn:
        session = await _attach(conn, watch.target_id)
        context = await _world(conn, session, watch.target_id)
        before = await _inspect(conn, session, context, watch)
        if before is None:
            return None
        frame = await _shoot(conn, session)
        if frame is None:
            return None
        # 찍는 동안 문서가 바뀌었거나 노드가 움직였거나 가려졌다면 그림을 버린다.
        if await _inspect(conn, session, context, watch) != before:
            return None
    return await asyncio.to_thread(_crop, frame, before)


async def capture(watch: Watch, *, timeout: float = 4.0) -> bytes | None:
    """고정한 노드의 상자만 담은 PNG(각 변 `MAX_SIDE` 이하, `MAX_IMAGE_BYTES` 이하). 선택자를 다시 실행하지 않는다.

    캡처 직전과 직후에 같은 문서·출처, 노드 연결·가시성·가려지지 않음·허용 조건을 확인한다. 상자 한 변이 `MIN_SIDE`
    미만이거나 상자가 보이는 영역을 벗어났거나 확인이 어긋나면 None. 그림은 메모리로만 돌려준다."""
    if not isinstance(watch, Watch):
        return None
    return await _guard(_capture(watch), timeout, None)
