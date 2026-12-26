"""인증 대기 감시(`head.auth_watch`) 단위 시험. 가짜 CDP 연결로 갈래마다 판정을 확인한다(브라우저 없음)."""

import asyncio
import base64
import json
import logging
import os
import struct
import zlib
from contextlib import asynccontextmanager

import pytest

from hejo_app.head import auth_watch
from hejo_app.head.auth_watch import _CdpError

_ORIGIN = "https://example.com"
_NODE = 7
_SECRET = "synthetic-qr-sample"
_BLUE, _RED = (0, 0, 255), (255, 0, 0)
# 시험용 Chromium 145의 `DOM.resolveNode`에서 확인한 오류 문구.
NODE_MISSING = "No node with given id found"
NODE_OUTSIDE = "Node with given id does not belong to the document"


def _chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


def _encode_png(width, height, rows, *, color=2, filters=(0,), depth=8, interlace=0, data=None):
    """시험용 PNG. `filters`를 행마다 돌려 쓴다(0 없음, 2 Up, 그 밖은 표시만)."""
    raw, previous = [], bytes(len(rows[0]) if rows else 0)
    for y, row in enumerate(rows):
        kind = filters[y % len(filters)]
        line = bytes((c - p) & 255 for c, p in zip(row, previous)) if kind == 2 else row
        raw.append(bytes([kind]) + line)
        previous = row
    body = zlib.compress(b"".join(raw)) if data is None else data
    header = struct.pack(">IIBBBBB", width, height, depth, color, 0, 0, interlace)
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", header) + _chunk(b"IDAT", body) + _chunk(b"IEND", b"")


def _screen(width, height, rects=(), *, scale=1, **options):
    """파란 바탕에 (left, top, right, bottom, 색) 사각형을 그린 화면(장치 화소 = CSS × scale)."""
    channels = 4 if options.get("color") == 6 else 3
    def px(rgb):
        return bytes(rgb) + (b"\xff" if channels == 4 else b"")
    w, h = width * scale, height * scale
    rows = []
    for y in range(h):
        row = bytearray(px(_BLUE) * w)
        for left, top, right, bottom, rgb in rects:
            if top * scale <= y < bottom * scale:
                row[left * scale * channels:right * scale * channels] = px(rgb) * ((right - left) * scale)
        rows.append(bytes(row))
    return _encode_png(w, h, rows, **options)


def _grid(png):
    """`auth_watch`가 만든 PNG(필터 없음)를 (너비, 높이, 행 목록)으로 푼다."""
    width, height, depth, color = struct.unpack(">IIBB", png[16:26])
    assert depth == 8 and color in (2, 6) and png[12:16] == b"IHDR"
    pos, idat = 8, b""
    while pos < len(png):
        length, kind = struct.unpack(">I4s", png[pos:pos + 8])
        if kind == b"IDAT":
            idat += png[pos + 8:pos + 8 + length]
        pos += 12 + length
    raw, stride = zlib.decompress(idat), width * (3 if color == 2 else 4) + 1
    rows = [raw[y * stride:(y + 1) * stride] for y in range(height)]
    assert all(row[0] == 0 for row in rows)
    return width, height, [row[1:] for row in rows]


def _colors(png):
    width, height, rows = _grid(png)
    channels = len(rows[0]) // width
    return width, height, {tuple(row[x:x + 3]) for row in rows for x in range(0, len(row), channels)}


def _element(name="CANVAS", children=(), **extra):
    node = {"nodeType": 1, "nodeName": name, "backendNodeId": _NODE, "children": list(children)}
    node.update(extra)
    return node


def _text(value):
    return {"nodeType": 3, "nodeName": "#text", "nodeValue": value}


class Fake:
    """한 브라우저 연결을 흉내 낸다. 상태를 바꾸면 다음 호출부터 반영된다."""

    def __init__(self):
        self.pages = [{"targetId": "T", "type": "page"}, {"targetId": "W", "type": "service_worker"}]
        self.frame = {"id": "T", "loaderId": "L", "url": _ORIGIN + "/login", "securityOrigin": _ORIGIN}
        self.history = _ORIGIN + "/login"
        self.self_origin = _ORIGIN
        self.found = _NODE
        self.alive = {_NODE}
        self.attached = True
        self.tree = _element()
        self.box = [10, 20, 120, 120, 0, 0, 800, 600, 1]
        self.hit = lambda x, y: _NODE
        self.hit_frame = None
        self.inside = {_NODE}
        self.shots = []          # 비어 있으면 현재 상자 자리에 빨간 사각형을 그린 화면을 준다
        self.fail: dict[str, BaseException] = {}
        self.refuse: dict[str, str] = {}   # 메서드 → 브라우저가 돌려주는 오류 문구(실제 응답 해석을 거친다)
        self.on: dict[str, object] = {}
        self.slow: set[str] = set()
        self.calls: list[tuple[str, dict]] = []
        self.opened: list[str] = []

    async def call(self, method, params=None, session=None):
        params = params or {}
        self.calls.append((method, params))
        if method in self.slow:
            await asyncio.sleep(5)
        hook = self.on.get(method)
        if hook:
            hook(self)
        if method in self.fail:
            raise self.fail[method]
        if method in self.refuse:
            return await self._refuse(method, params, session, self.refuse[method])
        if method == "Target.getTargets":
            return {"targetInfos": [dict(p) for p in self.pages]}
        if method == "Target.attachToTarget":
            assert params["flatten"] is True
            if not any(p["targetId"] == params["targetId"] for p in self.pages):
                raise _CdpError(method)
            return {"sessionId": "S-" + params["targetId"]}
        assert session, method
        if method == "Page.getFrameTree":
            frame = dict(self.frame)
            if session != "S-T":
                frame.update(id=session[2:], loaderId="L-" + session[2:])
            return {"frameTree": {"frame": frame}}
        if method == "Page.getNavigationHistory":
            return {"currentIndex": 1, "entries": [{"url": "about:blank"}, {"url": self.history}]}
        if method == "Page.createIsolatedWorld":
            assert params["worldName"] == "hejo_auth_watch"
            return {"executionContextId": 5}
        if method == "Runtime.evaluate":
            assert params["expression"] == "self.origin" and params["contextId"] == 5
            return {"result": {"type": "string", "value": self.self_origin}}
        if method == "Runtime.callFunctionOn":
            return self._function(params)
        if method == "DOM.describeNode":
            if "objectId" in params:
                return {"node": {"backendNodeId": self.found, "nodeType": 1}}
            assert params == {"backendNodeId": _NODE, "depth": -1, "pierce": True}
            return {"node": self.tree}
        if method == "DOM.resolveNode":
            assert params["executionContextId"] == 5
            if params["backendNodeId"] not in self.alive:
                return await self._refuse(method, params, session, NODE_MISSING)
            return {"object": {"objectId": f"obj:{params['backendNodeId']}"}}
        if method == "DOM.getNodeForLocation":
            assert params["ignorePointerEventsNone"] is True
            return {"backendNodeId": self.hit(params["x"], params["y"]),
                    "frameId": self.hit_frame or self.frame["id"]}
        if method == "Page.captureScreenshot":
            assert params == {"format": "png", "optimizeForSpeed": True, "captureBeyondViewport": False,
                              "fromSurface": True}
            image = self.shots.pop(0) if self.shots else self.screen()
            return {"data": base64.b64encode(image).decode() if isinstance(image, bytes) else image}
        raise AssertionError(method)

    @staticmethod
    async def _refuse(method, params, session, message):
        reply = {"id": 1, "sessionId": session, "error": {"code": -32000, "message": message}}
        return await auth_watch._Cdp(_Socket([reply])).call(method, params, session)

    def _function(self, params):
        function = params["functionDeclaration"]
        if function == auth_watch._FIND_FN:
            assert params["executionContextId"] == 5 and params["returnByValue"] is False
            if self.found is None:
                return {"result": {"type": "object", "subtype": "null", "value": None}}
            return {"result": {"type": "object", "subtype": "node", "objectId": "found"}}
        if function == auth_watch._MEASURE_FN:
            return {"result": {"value": self.box}}
        if function == auth_watch._ATTACHED_FN:
            return {"result": {"value": self.attached}}
        if function == auth_watch._CONTAINS_FN:
            hit = int(params["arguments"][0]["objectId"].split(":")[1])
            return {"result": {"value": hit in self.inside}}
        raise AssertionError(function)

    def screen(self):
        left, top, width, height, _sx, _sy, vw, vh, _dpr = self.box
        return _screen(vw, vh, [(left, top, left + width, top + height, _RED)])

    def count(self, method):
        return sum(1 for name, _ in self.calls if name == method)

    def params(self, method):
        return [p for name, p in self.calls if name == method]


@pytest.fixture
def fake(monkeypatch):
    browser = Fake()

    @asynccontextmanager
    async def opener(cdp_url):
        browser.opened.append(cdp_url)
        yield browser

    monkeypatch.setattr(auth_watch, "_open", opener)
    return browser


URL = "http://127.0.0.1:9555"
BINDING = ("T", "L")


def run(coro):
    return asyncio.run(coro)


def snap(show=None, binding=BINDING, url=URL, **kwargs):
    return run(auth_watch.snapshot(url, binding=binding, show=show, **kwargs))


# -- snapshot ------------------------------------------------------------------------------------------------------
def test_snapshot_pins_document_and_node(fake):
    watch = snap("#qr")
    assert watch is not None
    assert (watch.cdp_url, watch.target_id, watch.loader_id) == (URL, "T", "L")
    assert (watch.url, watch.frame_url, watch.origin) == (_ORIGIN + "/login", _ORIGIN + "/login", _ORIGIN)
    assert (watch.show, watch.node, watch.popups) == ("#qr", _NODE, frozenset())
    assert auth_watch.origin(watch) == _ORIGIN
    # 선택자는 식이 아니라 인자로만 넘긴다.
    find, = [p for p in fake.params("Runtime.callFunctionOn") if p["functionDeclaration"] == auth_watch._FIND_FN]
    assert find["arguments"] == [{"value": "#qr"}]
    with pytest.raises(AttributeError):
        watch.node = 1


def test_snapshot_without_show_does_not_search(fake):
    watch = snap()
    assert watch is not None and watch.node is None and watch.show is None
    assert fake.count("Runtime.callFunctionOn") == 0


def test_snapshot_records_existing_popups(fake):
    fake.pages.append({"targetId": "P", "type": "page", "openerId": "T"})
    fake.pages.append({"targetId": "Q", "type": "page", "openerId": "other"})
    assert snap().popups == frozenset({"P"})


@pytest.mark.parametrize("change", [
    lambda f: f.frame.update(loaderId="L2"),
    lambda f: f.frame.update(id="X"),
    lambda f: f.frame.update(parentId="P"),
    lambda f: f.pages.clear(),
    lambda f: f.pages.append({"targetId": "T", "type": "page"}),
    lambda f: setattr(f, "self_origin", "null"),
    lambda f: setattr(f, "self_origin", "https://other.example.com"),
    lambda f: f.frame.update(securityOrigin="https://other.example.com"),
])
def test_snapshot_rejects_wrong_tab_proof(fake, change):
    change(fake)
    assert snap() is None


@pytest.mark.parametrize("binding", [("T",), ("T", ""), ("", "L"), ["T", "L"], ("T", 1), None])
def test_snapshot_rejects_bad_binding(fake, binding):
    assert snap(binding=binding) is None
    assert fake.opened == []


@pytest.mark.parametrize("show", ["", "#" + "a" * 200, 7])
def test_snapshot_rejects_bad_selector(fake, show):
    assert snap(show) is None
    assert fake.opened == []


def test_snapshot_accepts_200_char_selector(fake):
    assert snap("#" + "a" * 199) is not None


@pytest.mark.parametrize("url", ["http://example.com:9222", "http://0.0.0.0:9222","ftp://127.0.0.1:1",
                                 "http://user:pw@127.0.0.1:9222", "", None])
def test_snapshot_requires_loopback(fake, url):
    assert snap(url=url) is None
    assert fake.opened == []


@pytest.mark.parametrize("change", [
    lambda f: setattr(f, "found", None),                                  # 없음·여럿·잘못된 선택자
    lambda f: setattr(f, "box", None),                                    # 숨김·떨어짐
    lambda f: setattr(f, "box", [900, 20, 50, 50, 0, 0, 800, 600, 1]),    # 보이는 영역 밖
    lambda f: setattr(f, "box", [-10, 20, 120, 120, 0, 0, 800, 600, 1]),  # 일부만 보임(왼쪽)
    lambda f: setattr(f, "box", [700, 20, 120, 120, 0, 0, 800, 600, 1]),  # 일부만 보임(오른쪽)
    lambda f: setattr(f, "box", [10, -60, 120, 120, 0, 0, 800, 600, 1]),  # 일부만 보임(위)
    lambda f: setattr(f, "box", [10, 500, 120, 120, 0, 0, 800, 600, 1]),  # 일부만 보임(아래)
    lambda f: setattr(f, "box", [10, 20, 31, 120, 0, 0, 800, 600, 1]),    # 32px 미만
    lambda f: setattr(f, "box", [10, 20, 120, 31.5, 0, 0, 800, 600, 1]),
    lambda f: setattr(f, "hit", lambda x, y: 99),                         # 가려짐
    lambda f: setattr(f, "hit", lambda x, y: 99 if x < 30 and y < 40 else _NODE),
    lambda f: setattr(f, "hit_frame", "child"),
    lambda f: setattr(f, "box", [10, 20, 0, 50, 0, 0, 800, 600, 1]),      # 크기 없음
    lambda f: setattr(f, "box", [10, 20, float("nan"), 50, 0, 0, 800, 600, 1]),
    lambda f: setattr(f, "box", [10, 20, 50, 50]),
])
def test_snapshot_requires_one_visible_match(fake, change):
    change(fake)
    assert snap("#qr") is None


@pytest.mark.parametrize("tree", [
    _element("INPUT"),
    _element("IFRAME"),
    _element("DIV", [_element("TEXTAREA")]),
    _element("DIV", [_element("SPAN", [_element("select")])]),
    _element("svg", [_element("foreignObject", [_element("INPUT")])]),
    _element("DIV", [_element("OBJECT")]),
    _element("DIV", shadowRoots=[{"nodeType": 11, "nodeName": "#document-fragment", "children": [_element("INPUT")]}]),
    _element("DIV", [{"nodeType": 1, "nodeName": "X-FRAME", "contentDocument": {}}]),
    _element("DIV", [_text("12345678901234567")]),
    _element("DIV", [_text("123456789"), _element("B", [_text("12345678")])]),
    _element("DIV", [_text("가나다라마바사아자차카타파하가나다")]),
    _element("DIV", [_text("1")], childNodeCount=2),
    _element("DIV", [_text("1")] * 2001),
    _element("DIV", children="oops"),
    {"nodeType": 3, "nodeName": "#text", "nodeValue": "1"},
])
def test_snapshot_rejects_disallowed_elements(fake, tree):
    fake.tree = tree
    assert snap("#qr") is None


@pytest.mark.parametrize("tree", [
    _element("IMG"),
    _element("CANVAS", [_text("fallback text longer than sixteen")]),
    _element("svg", [_element("text", [_text("a long caption inside the svg")])]),
    _element("DIV", [_text("1234567890123456")]),
    _element("DIV", [_text("12 34 56\n78 90 12 34 56")]),                  # 공백은 세지 않는다
    _element("DIV", [_text("123"), _element("SCRIPT", [_text("x" * 50)]), _element("STYLE", [_text("y" * 50)])]),
    _element("DIV", [_text("1234"), _element("SPAN", [_text("5678")])], childNodeCount=2),
])
def test_snapshot_accepts_allowed_elements(fake, tree):
    fake.tree = tree
    assert snap("#qr") is not None


def test_half_visible_element_is_pinned_only_after_scrolling_into_view(fake):
    fake.box = [10, -60, 120, 120, 0, 0, 800, 600, 1]
    assert snap("#qr") is None
    fake.box = [10, 40, 120, 120, 0, 100, 800, 600, 1]                     # 스크롤해 전체가 보임
    watch = snap("#qr")
    assert watch is not None
    assert _colors(capture(watch)) == (120, 120, {_RED})


def test_snapshot_rejects_document_change_while_searching(fake):
    def move(f):
        if f.count("Page.getFrameTree") == 2:
            f.history = _ORIGIN + "/login#next"
    fake.on["Page.getFrameTree"] = move
    assert snap("#qr") is None


@pytest.mark.parametrize("error", [_CdpError("x"), ConnectionError(), OSError(), ValueError()])
def test_snapshot_fails_closed_on_errors(fake, error):
    fake.fail["DOM.describeNode"] = error
    assert snap("#qr") is None


def test_public_calls_time_out(fake):
    watch = snap("#qr")
    fake.slow = {"Page.getFrameTree"}
    assert snap(timeout=0.05) is None
    assert changed(watch, timeout=0.05) is False
    assert capture(watch, timeout=0.05) is None
    assert run(auth_watch.open_documents(URL, timeout=0.05)) is None


# -- changed -------------------------------------------------------------------------------------------------------
def changed(watch, **kwargs):
    return run(auth_watch.changed(watch, **kwargs))


def test_unchanged_page_is_not_a_change(fake):
    watch = snap("#qr")
    assert changed(watch) is False
    # QR 갱신처럼 같은 노드의 상자·그림이 바뀌어도 변화가 아니다.
    fake.box = [10, 20, 130, 130, 0, 0, 800, 600, 1]
    assert changed(watch) is False


@pytest.mark.parametrize("change", [
    lambda f: f.pages.pop(0),                                             # 탭 종료
    lambda f: f.frame.update(loaderId="L2"),                              # 문서 교체
    lambda f: f.frame.update(id="X"),
    lambda f: setattr(f, "history", _ORIGIN + "/done"),                   # 기록 변경(pushState)
    lambda f: f.frame.update(urlFragment="#ok"),                          # 조각 변경
    lambda f: f.frame.update(url=_ORIGIN + "/next"),
    lambda f: f.alive.clear(),                                            # 노드 소멸
    lambda f: setattr(f, "attached", False),                              # 노드 떨어짐·교체
])
def test_changes_end_the_wait(fake, change):
    watch = snap("#qr")
    change(fake)
    assert changed(watch) is True


def test_node_checks_skipped_without_show(fake):
    watch = snap()
    fake.alive.clear()
    fake.attached = False
    assert changed(watch) is False
    assert fake.count("DOM.resolveNode") == 0


def test_popup_opened_after_snapshot_then_closed(fake):
    fake.pages.append({"targetId": "OLD", "type": "page", "openerId": "T"})
    watch = snap()
    fake.pages = [p for p in fake.pages if p["targetId"] != "OLD"]
    assert changed(watch) is False                                        # 발급 전 팝업의 종료는 무관
    fake.pages.append({"targetId": "NEW", "type": "page", "openerId": "T"})
    fake.pages.append({"targetId": "ELSE", "type": "page", "openerId": "other"})
    assert changed(watch) is False
    fake.pages = [p for p in fake.pages if p["targetId"] != "ELSE"]
    assert changed(watch) is False                                        # 다른 탭이 연 팝업은 무관
    fake.pages = [p for p in fake.pages if p["targetId"] != "NEW"]
    assert changed(watch) is True
    assert changed(watch) is True


@pytest.mark.parametrize("method", ["Target.getTargets", "Target.attachToTarget", "Page.getFrameTree",
                                    "Page.getNavigationHistory", "Page.createIsolatedWorld",
                                    "DOM.resolveNode", "Runtime.callFunctionOn"])
@pytest.mark.parametrize("error", [_CdpError("x"), ConnectionError(), asyncio.TimeoutError(), OSError()])
def test_transient_errors_keep_waiting(fake, method, error):
    watch = snap("#qr")
    fake.fail[method] = error
    assert changed(watch) is False


@pytest.mark.parametrize("message", ["Session with given id not found.", "Internal error",
                                     "Cannot find context with specified id", "", None, ["x"]])
def test_failed_node_lookup_is_checked_again(fake, message):
    watch = snap("#qr")
    fake.refuse["DOM.resolveNode"] = message
    assert changed(watch) is False
    fake.refuse.clear()
    assert changed(watch) is False                                        # 회복했고 노드는 그대로다
    fake.alive.clear()
    assert changed(watch) is True                                         # 회복한 뒤 실제 소멸을 확인했다


def test_node_outside_document_counts_only_while_the_context_is_alive(fake):
    """다른 문서로 옮겨진 노드와 사라진 격리 문맥은 같은 오류로 온다. 문맥이 살아 있을 때만 변화다."""
    watch = snap("#qr")
    fake.refuse = {"DOM.resolveNode": NODE_OUTSIDE, "Runtime.evaluate": "Cannot find context with specified id"}
    assert changed(watch) is False
    del fake.refuse["Runtime.evaluate"]
    assert changed(watch) is True


def test_malformed_replies_keep_waiting(fake):
    watch = snap("#qr")
    fake.on["Target.getTargets"] = lambda f: setattr(f, "pages", [{"type": "page"}])
    assert changed(watch) is False


def test_changed_rejects_non_loopback_endpoint():
    watch = auth_watch.Watch("http://example.com:9222", "T", "L", "u", "u", _ORIGIN)
    assert changed(watch) is False


# -- open_documents ------------------------------------------------------------------------------------------------
def test_open_documents_lists_every_page(fake):
    fake.pages.append({"targetId": "B", "type": "page"})
    fake.pages.append({"targetId": "F", "type": "iframe"})
    assert run(auth_watch.open_documents(URL)) == frozenset({("T", "L"), ("B", "L-B")})


@pytest.mark.parametrize("method", ["Target.getTargets", "Target.attachToTarget", "Page.getFrameTree",
                                    "Page.getNavigationHistory"])
def test_open_documents_none_when_any_unreadable(fake, method):
    fake.pages.append({"targetId": "B", "type": "page"})
    fake.fail[method] = _CdpError("x")
    assert run(auth_watch.open_documents(URL)) is None


def test_open_documents_none_on_bad_target_or_endpoint(fake):
    assert run(auth_watch.open_documents("http://example.com:1")) is None
    fake.pages.append({"targetId": "", "type": "page"})
    assert run(auth_watch.open_documents(URL)) is None


# -- capture -------------------------------------------------------------------------------------------------------
def capture(watch, **kwargs):
    return run(auth_watch.capture(watch, **kwargs))


def test_capture_crops_exactly_the_pinned_box(fake):
    watch = snap("#qr")
    fake.box = [10, 20, 120, 100, 5, 300, 800, 600, 1]
    assert _colors(capture(watch)) == (120, 100, {_RED})
    # 영역 자르기(`clip`)를 쓰지 않고 보이는 영역 한 장을 찍는다(Fake가 인자를 확인한다).
    assert fake.count("Page.captureScreenshot") == 1
    # 선택자를 다시 실행하지 않는다.
    finds = [p for p in fake.params("Runtime.callFunctionOn") if p["functionDeclaration"] == auth_watch._FIND_FN]
    assert len(finds) == 1
    # 가림 확인은 문서 좌표(스크롤 포함)로 25곳을 본다(발급 때 한 번, 캡처 전후 두 번).
    probes = fake.params("DOM.getNodeForLocation")
    assert len(probes) == 3 * 25
    probes = probes[25:]
    assert {"x": 75, "y": 370} == {k: probes[0][k] for k in ("x", "y")}
    assert all(15 <= p["x"] < 135 and 320 <= p["y"] < 420 for p in probes)


def test_capture_requires_pinned_node(fake):
    assert capture(snap()) is None
    assert capture("not a watch") is None
    assert fake.count("Page.captureScreenshot") == 0


@pytest.mark.parametrize("change", [
    lambda f: f.frame.update(loaderId="L2"),                              # 다른 문서
    lambda f: setattr(f, "self_origin", "https://other.example.com"),     # 다른 출처
    lambda f: f.frame.update(securityOrigin="https://other.example.com"),
    lambda f: f.alive.clear(),                                            # 노드 소멸
    lambda f: setattr(f, "box", None),                                    # 떨어짐·숨김
    lambda f: setattr(f, "box", [10, 20, 31, 120, 0, 0, 800, 600, 1]),    # 32px 미만
    lambda f: setattr(f, "box", [10, 20, 120, 31.9, 0, 0, 800, 600, 1]),
    lambda f: setattr(f, "box", [-1, 20, 120, 120, 0, 0, 800, 600, 1]),   # 일부가 보이는 영역 밖
    lambda f: setattr(f, "box", [700, 20, 120, 120, 0, 0, 800, 600, 1]),
    lambda f: setattr(f, "box", [10, 500, 120, 120, 0, 0, 800, 600, 1]),
    lambda f: setattr(f, "hit", lambda x, y: 99),                         # 가운데가 가려짐
    lambda f: setattr(f, "hit", lambda x, y: 99 if x < 30 and y < 40 else _NODE),   # 구석이 가려짐
    lambda f: setattr(f, "hit_frame", "child"),                           # 위에 다른 프레임
    lambda f: setattr(f, "tree", _element("DIV", [_element("INPUT")])),   # 허용 조건 깨짐
    lambda f: setattr(f, "tree", _element("DIV", [_text("x" * 17)])),
])
def test_capture_refuses_before_shot(fake, change):
    watch = snap("#qr")
    change(fake)
    assert capture(watch) is None
    assert fake.count("Page.captureScreenshot") == 0


def test_capture_accepts_descendant_hits(fake):
    watch = snap("#qr")
    fake.hit = lambda x, y: 8 if x > 60 else _NODE
    fake.inside = {_NODE, 8}
    fake.alive.add(8)
    assert _colors(capture(watch)) == (120, 120, {_RED})
    # 확인은 서로 다른 맞은 노드마다 한 번만 한다.
    contains = [p for p in fake.params("Runtime.callFunctionOn")
                if p["functionDeclaration"] == auth_watch._CONTAINS_FN]
    assert len(contains) == 1 + 2 * 2


@pytest.mark.parametrize("change", [
    lambda f: f.frame.update(loaderId="L2"),
    lambda f: setattr(f, "box", [11, 20, 120, 120, 0, 0, 800, 600, 1]),   # 움직임
    lambda f: setattr(f, "box", [10, 20, 120, 120, 0, 1, 800, 600, 1]),   # 스크롤
    lambda f: setattr(f, "box", [10, 20, 120, 120, 0, 0, 800, 600, 2]),   # 배율
    lambda f: setattr(f, "hit", lambda x, y: 99),                         # 찍는 동안 덮임
    lambda f: f.alive.clear(),
])
def test_capture_discards_when_changed_during_shot(fake, change):
    watch = snap("#qr")
    fake.on["Page.captureScreenshot"] = change
    assert capture(watch) is None
    assert fake.count("Page.captureScreenshot") == 1


def test_capture_maps_css_box_to_device_pixels(fake):
    watch = snap("#qr")
    fake.box = [10, 20, 120, 100, 0, 0, 400, 300, 2]
    fake.shots = [_screen(400, 300, [(10, 20, 130, 120, _RED)], scale=2)]
    assert _colors(capture(watch)) == (240, 200, {_RED})


def test_capture_decodes_up_filter_and_rgba_exactly(fake):
    watch = snap("#qr")
    fake.box = [30, 20, 40, 35, 0, 0, 100, 80, 1]
    rows = [bytes((x * 7 + y * 13 + c * 50) & 255 for x in range(100) for c in range(4)) for y in range(80)]
    fake.shots = [_encode_png(100, 80, rows, color=6, filters=(2, 0, 2, 2))]
    width, height, got = _grid(capture(watch))
    assert (width, height) == (40, 35)
    assert got == [row[30 * 4:70 * 4] for row in rows[20:55]]


@pytest.mark.parametrize("frame", [(800, 598), (804, 600), (1600, 1300)])
def test_capture_refuses_frame_not_matching_viewport(fake, frame):
    watch = snap("#qr")
    rows = [b"\0" * frame[0] * 3] * frame[1]
    fake.shots = [_encode_png(*frame, rows)]
    assert capture(watch) is None


def test_capture_scales_down_large_boxes(fake):
    watch = snap("#qr")
    fake.box = [0, 0, 400, 300, 0, 0, 800, 600, 3]
    fake.shots = [_screen(800, 600, [(0, 0, 400, 300, _RED)], scale=3)]
    width, height, colors = _colors(capture(watch))
    # 1200×900 화소 → 2배 솎음
    assert (width, height, colors) == (600, 450, {_RED})


def test_capture_shrinks_heavy_images_until_they_fit(fake):
    watch = snap("#qr")
    fake.box = [0, 0, 600, 500, 0, 0, 800, 600, 1]
    rows = [os.urandom(800 * 3) for _ in range(600)]
    fake.shots = [_encode_png(800, 600, rows)]
    image = capture(watch)
    width, height, got = _grid(image)
    assert len(image) <= auth_watch.MAX_IMAGE_BYTES
    # 600×500 잡음(약 900KB)은 2배 솎음(300×250)으로 들어간다. 가장 가까운 화소를 고른다.
    assert (width, height) == (300, 250)
    assert got[1][3:6] == rows[2][6:9] and got[-1][-3:] == rows[498][(598 * 3):(599 * 3)]


def test_crop_gives_up_when_shrinking_makes_a_side_too_small():
    frame = auth_watch._Frame(4000, 40, 3, tuple([0] * 40))
    assert auth_watch._crop(frame, (0, 0, 4000, 40, 0, 0, 4000, 40, 1)) is None
    frame = auth_watch._Frame(1000, 40, 3, tuple([0] * 40))
    assert auth_watch._crop(frame, (0, 0, 1000, 31, 0, 0, 1000, 40, 1)) is None


@pytest.mark.parametrize("shot", [
    b"GIF89a" + b"\0" * 40, "not base64!", 7, None,
    _encode_png(800, 600, [b"\0" * 2400] * 600, filters=(1,)),            # Sub 필터
    _encode_png(800, 600, [b"\0" * 2400] * 600, filters=(0, 4)),          # Paeth 필터
    _encode_png(800, 600, [b"\0" * 2400] * 600, interlace=1),
    _encode_png(800, 600, [b"\0" * 2400] * 600, depth=16),
    _encode_png(800, 600, [b"\0" * 2400] * 600, color=0),
    _encode_png(800, 600, [b"\0" * 2400] * 600, data=b"broken"),
    _encode_png(800, 600, [b"\0" * 2400] * 600, data=zlib.compress(b"\0" * 2401 * 599)),
    _encode_png(800, 600, [b"\0" * 2400] * 600, data=zlib.compress(b"\0" * 2401 * 601)),
    _encode_png(800, 600, [b"\0" * 2400] * 600)[:-40],
    _encode_png(80_000, 60_000, [b"\0"], data=b""),                       # 화소 수 상한 초과
])
def test_capture_rejects_invalid_or_unsupported_images(fake, shot):
    watch = snap("#qr")
    fake.shots = [shot]
    assert capture(watch) is None


@pytest.mark.parametrize("error", [_CdpError("x"), ConnectionError(), asyncio.TimeoutError()])
def test_capture_fails_closed_on_errors(fake, error):
    watch = snap("#qr")
    fake.fail["Page.captureScreenshot"] = error
    assert capture(watch) is None


def test_no_image_or_selector_in_logs(fake, caplog):
    caplog.set_level(logging.DEBUG)
    watch = snap("#" + _SECRET)
    secret = base64.b64encode(fake.screen() + _SECRET.encode()).decode()
    fake.shots = [secret]
    assert capture(watch) is not None
    fake.fail["Page.captureScreenshot"] = ValueError(secret)
    assert capture(watch) is None
    fake.fail["Target.getTargets"] = ValueError(_SECRET)
    assert changed(watch) is False
    assert run(auth_watch.open_documents(URL)) is None
    text = "\n".join(r.getMessage() for r in caplog.records)
    assert _SECRET not in text and secret[:40] not in text


# -- 연결 ----------------------------------------------------------------------------------------------------------
class _Socket:
    def __init__(self, replies):
        self.sent, self.replies = [], [json.dumps(r) for r in replies]

    async def send(self, message):
        self.sent.append(json.loads(message))

    async def recv(self):
        return self.replies.pop(0)


def test_connection_pairs_replies_and_skips_events():
    socket = _Socket([{"method": "Target.attachedToTarget", "params": {}}, [1], {"id": 9, "result": {}},
                      {"id": 1, "result": {"ok": True}, "sessionId": "S"}])
    assert run(auth_watch._Cdp(socket).call("Page.getFrameTree", None, "S")) == {"ok": True}
    assert socket.sent == [{"id": 1, "method": "Page.getFrameTree", "params": {}, "sessionId": "S"}]


@pytest.mark.parametrize("reply", [{"id": 1, "error": {"message": "x"}}, {"id": 1, "result": []},
                                   {"id": 1, "result": {}, "sessionId": "OTHER"}])
def test_connection_raises_cdp_error(reply):
    with pytest.raises(_CdpError):
        run(auth_watch._Cdp(_Socket([reply])).call("Target.getTargets"))
