"""83차 T83B. 그림 숫자판·분리 입력칸·입력 뒤 가림을 공개 동작만으로 격리 Chromium에서 시험한다.

구현을 쓰지 않은 쪽에서 잘못된 누름·잘못된 입력·노출을 찾는다. 누름과 입력 횟수는 모두 페이지 안의 수신기가 센다.
HEJO_TEST_BROWSER가 없으면 브라우저 시험은 건너뛴다(건너뜀은 통과가 아니다). 임시 프로필·임의 포트만 쓴다.
"""

import asyncio
import html
import json
import logging
import secrets
import threading
import traceback
from contextlib import asynccontextmanager, contextmanager
from dataclasses import replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlencode, urlsplit

import pytest
from websockets.asyncio.client import connect

from hejo_app.head import browser_cdp
from test_secure_input_browser import _EXCLUDED_PORTS, _browser, _executable

ENTERED, STALE, REJECTED, UNCONFIRMED = (browser_cdp.ENTERED, browser_cdp.STALE, browser_cdp.REJECTED,
                                         browser_cdp.UNCONFIRMED)
_RECEIVER = "https://rocketpay.coupang.com"
# 시험 쪽 CDP 연결은 평가 결과(입력값 포함)를 기록하지 않도록 로거를 끈다. 구현 쪽 기록만 검사한다.
_MUTE = logging.getLogger("t83b.test_connection")
_MUTE.setLevel(logging.CRITICAL + 1)
_MUTE.propagate = False
# 그림 키는 0~8이 세 줄 세 칸, 9가 마지막 줄 가운데다.
_DIGIT_AT = {(i // 3, i % 3): str(i) for i in range(9)} | {(3, 1): "9"}

# 페이지 쪽 수신기. 창 단계(capture)에서 먼저 세므로 요소의 처리기가 전파를 막아도 빠지지 않는다.
_COUNT_JS = r"""
window.log = []; window.downs = 0;
addEventListener('click', e => {
  const key = e.target.closest && e.target.closest('[data-d]');
  log.push(key ? key.dataset.d : (e.target.id || e.target.tagName));
}, true);
addEventListener('pointerdown', () => downs++, true);
addEventListener('mousedown', () => downs++, true);
"""
_PAGE_JS = r"""
window.paint = (key, label) => {
  const c = document.createElement('canvas');
  c.width = 72; c.height = 48;
  const ctx = c.getContext('2d');
  ctx.font = '28px sans-serif';
  ctx.fillText(label, 26, 34);
  key.style.backgroundImage = 'url(' + c.toDataURL() + ')';
};
window.buildPad = parent => {
  const pad = document.createElement('div');
  pad.className = 'pad';
  pad.style.cssText = 'display:grid;grid-template-columns:repeat(3,72px);width:216px;flex:none';
  for (let i = 0; i < 10; i++) {
    const key = document.createElement('a');
    key.className = 'pad-key';
    key.dataset.d = String(i);
    key.style.cssText = 'display:block;width:72px;height:48px;cursor:pointer';
    if (i === 9) key.style.gridColumn = '2';
    paint(key, String(i));
    pad.append(key);
  }
  parent.append(pad);
  return pad;
};
window.digitButtons = parent => {
  const box = document.createElement('div');
  for (let i = 0; i < 10; i++) {
    const b = document.createElement('button');
    b.textContent = String(i);
    box.append(b);
  }
  parent.append(box);
  return box;
};
window.key = d => [...document.querySelectorAll('a.pad-key')].find(k => k.dataset.d === String(d));
window.settle = () => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(
  () => setTimeout(() => done(true), 60))));
window.overlay = (el, transparent) => {
  const r = el.getBoundingClientRect();
  const o = document.createElement('div');
  o.id = 'overlay';
  o.style.cssText = 'position:fixed;z-index:99;pointer-events:auto;left:' + r.left + 'px;top:' + r.top +
    'px;width:' + r.width + 'px;height:' + r.height + 'px;background:' + (transparent ? 'transparent' : '#fff');
  document.body.append(o);
  return true;
};
window.boxes = (markup, advance) => {
  room.innerHTML = markup;
  window.typed = 0;
  const all = [...room.querySelectorAll('input')];
  for (const b of all) b.addEventListener('input', () => {
    typed++;
    if (advance) { const i = all.indexOf(b); if (i + 1 < all.length) all[i + 1].focus(); }
  });
  all[0].focus();
  return document.activeElement === all[0];
};
window.values = () => [...room.querySelectorAll('input')].map(b => b.value);
"""


class _Site(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        parts = urlsplit(self.path)
        query = {name: values[0] for name, values in parse_qs(parts.query).items()}
        before, after = int(query.get("before", 0)), int(query.get("after", 0))
        room = '<div id="room" style="display:flex;gap:8px;align-items:flex-start"></div>'
        if parts.path == "/top":
            source = html.escape(query["frame"], quote=True)
            height = int(query.get("height", 300))
            body = (f'<div style="height:{before}px"></div><iframe id="f" src="{source}" '
                    f'style="display:block;width:480px;height:{height}px;border:0"></iframe>{room}'
                    f'<div style="height:{after}px"></div>')
        elif parts.path == "/frame":
            body = f'<div style="height:{before}px"></div>{room}<div style="height:{after}px"></div>'
        else:
            self.send_error(404)
            return
        page = (f'<!doctype html><html><body style="margin:0">{body}'
                f'<script>{_COUNT_JS}{_PAGE_JS}</script></body></html>').encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)


@contextmanager
def _serve():
    while True:
        server = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
        if server.server_port not in _EXCLUDED_PORTS:
            break
        server.server_close()
    with server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            worker.join()


class _Cdp:
    """시험 쪽 CDP 연결. 구현의 비공개 연결 도우미를 쓰지 않는다. 알림은 버린다."""

    def __init__(self, ws):
        self._ws = ws
        self._next = 0

    async def call(self, method, params=None, session=None):
        self._next += 1
        message = {"id": self._next, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._ws.send(json.dumps(message))
        while True:
            reply = json.loads(await self._ws.recv())
            if reply.get("id") == self._next:
                if "error" in reply:
                    raise RuntimeError(reply["error"].get("message", "cdp error"))
                return reply["result"]


class _Lab:
    def __init__(self, cdp, endpoint, port, other):
        self.cdp, self.endpoint, self.port, self.other = cdp, endpoint, port, other

    async def eval(self, session, expression, wait=False):
        reply = await self.cdp.call("Runtime.evaluate", {"expression": expression, "returnByValue": True,
                                                         "awaitPromise": wait}, session)
        assert "exceptionDetails" not in reply, reply["exceptionDetails"].get("text")
        return reply["result"].get("value")

    async def poll(self, session, expression):
        async with asyncio.timeout(10):
            while True:
                try:
                    if await self.eval(session, expression):
                        return
                except (RuntimeError, AssertionError):
                    pass
                await asyncio.sleep(0.05)

    async def iframes(self):
        infos = (await self.cdp.call("Target.getTargets"))["targetInfos"]
        return [info for info in infos if info["type"] == "iframe"]

    async def iframe_target(self, url, exclude):
        # 별도 iframe 타깃은 프로세스 밖 프레임에만 생긴다. 같은 프로세스 프레임으로 대체하지 않는다.
        async with asyncio.timeout(10):
            while True:
                found = [i["targetId"] for i in await self.iframes() if i["url"] == url and i["targetId"] not in exclude]
                if len(found) == 1:
                    return found[0]
                await asyncio.sleep(0.05)

    async def open(self, top_host, frame_host, *, frame_port=None, top_before=0, top_after=0, height=300,
                   frame_before=0, frame_after=0):
        frame_url = f"http://{frame_host}:{frame_port or self.port}/frame?before={frame_before}&after={frame_after}"
        query = urlencode({"frame": frame_url, "before": top_before, "after": top_after, "height": height})
        exclude = {i["targetId"] for i in await self.iframes()}
        target = (await self.cdp.call("Target.createTarget", {"url": f"http://{top_host}:{self.port}/top?{query}"}))
        target = target["targetId"]
        await self.cdp.call("Target.activateTarget", {"targetId": target})
        main = (await self.cdp.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
        tab = _Tab(self, target, main, frame_url)
        await tab.settle_top()
        await tab.attach_frame(exclude)
        return tab


class _Tab:
    def __init__(self, lab, target, main, frame_url):
        self.lab, self.target, self.main, self.frame_url = lab, target, main, frame_url
        self.initial_frame_url = frame_url  # 상위 문서를 다시 읽으면 iframe은 처음 주소로 돌아간다
        self.frame = self.frame_target = self.binding = self.top = self.origin = None

    async def top_js(self, expression, wait=False):
        return await self.lab.eval(self.main, expression, wait)

    async def js(self, expression, wait=False):
        return await self.lab.eval(self.frame, expression, wait)

    async def settle_top(self):
        await self.lab.poll(self.main, "document.readyState === 'complete' && !!window.overlay")
        frame = (await self.lab.cdp.call("Page.getFrameTree", {}, self.main))["frameTree"]["frame"]
        self.binding = (self.target, frame["loaderId"])
        self.top = await self.top_js("location.origin")

    async def attach_frame(self, exclude):
        self.frame_target = await self.lab.iframe_target(self.frame_url, exclude)
        reply = await self.lab.cdp.call("Target.attachToTarget", {"targetId": self.frame_target, "flatten": True})
        self.frame = reply["sessionId"]
        # 이전 문서에 남긴 표지가 없어야 새 문서다(같은 프레임 타깃이 다시 쓰일 수 있다).
        await self.lab.poll(self.frame, "document.readyState === 'complete' && !!window.buildPad && !window.oldDoc"
                            " && location.href === " + json.dumps(self.frame_url))
        self.origin = await self.js("location.origin")
        # 실제로 다른 출처다. 상위 문서는 하위 문서에 동기 접근할 수 없다.
        assert self.origin != self.top and self.binding[0] != self.frame_target
        assert await self.top_js("(() => { try { return frames[0].document === undefined } "
                                 "catch (e) { return e.name === 'SecurityError' } })()")

    async def navigate_frame(self, path):
        base = self.frame_url.split("/frame", 1)[0]
        await self.js(f"window.oldDoc = true; setTimeout(() => location.replace({json.dumps(path)}), 0); true")
        self.frame_url = base + path
        await self.attach_frame(set())

    async def reload(self):
        old_loader = self.binding[1]
        await self.js("window.oldDoc = true")
        await self.top_js("setTimeout(() => location.reload(), 0), true")
        async with asyncio.timeout(10):
            while True:
                try:
                    tree = (await self.lab.cdp.call("Page.getFrameTree", {}, self.main))["frameTree"]["frame"]
                    if tree["loaderId"] != old_loader:
                        break
                except RuntimeError:
                    pass
                await asyncio.sleep(0.05)
        await self.settle_top()
        self.frame_url = self.initial_frame_url
        await self.attach_frame(set())

    async def close(self):
        await self.lab.cdp.call("Target.closeTarget", {"targetId": self.target})

    async def pad(self):
        await self.js("log.length = 0; downs = 0; room.innerHTML = ''; window.pad = buildPad(room); settle()", True)
        await self.top_js("log.length = 0; downs = 0; true")

    async def reset(self):
        await self.js("log.length = 0; downs = 0; true")
        await self.top_js("log.length = 0; downs = 0; true")

    async def clicks(self):
        return await self.js("log.slice()")

    async def top_clicks(self):
        return await self.top_js("log.slice()")

    async def card(self):
        return await browser_cdp.focus_snapshot(self.lab.endpoint, binding=self.binding, element=False, timeout=10)

    async def text_focus(self):
        assert await self.top_js("document.activeElement === document.getElementById('f')")
        focus = await browser_cdp.focus_snapshot(self.lab.endpoint, binding=self.binding, timeout=10)
        assert focus is not None and focus.origin == self.origin and focus.top_origin == self.top
        return focus


@asynccontextmanager
async def _lab(executable):
    # Chromium의 임시 Unix 소켓 경로 길이 제한을 넘지 않도록 짧은 전용 경로를 쓴다.
    with TemporaryDirectory(dir="/tmp") as directory, _serve() as port, _serve() as other:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            active = profile / "DevToolsActivePort"
            async with asyncio.timeout(20):
                while not (active.exists() and len(lines := active.read_text().splitlines()) == 2):
                    assert proc.poll() is None, "새 브라우저 프로세스가 종료됨"
                    await asyncio.sleep(0.05)
            debug_port, path = lines
            assert int(debug_port) not in _EXCLUDED_PORTS and path.startswith("/devtools/browser/")
            address = f"127.0.0.1:{int(debug_port)}"
            async with connect(f"ws://{address}{path}", proxy=None, close_timeout=1, max_size=None,
                               logger=_MUTE) as ws:
                yield _Lab(_Cdp(ws), f"http://{address}", port, other)


def _run(body, timeout=120):
    executable = _executable()

    async def main():
        async with _lab(executable) as lab:
            await body(lab)

    asyncio.run(asyncio.wait_for(main(), timeout))


def _ids(card):
    assert card is not None and card.picture is not None, "그림 숫자판 카드가 발급되지 않음"
    keys = card.picture.public_keys()
    assert sorted((k["row"], k["column"]) for k in keys) == sorted(_DIGIT_AT)
    ids = {_DIGIT_AT[k["row"], k["column"]]: k["id"] for k in keys}
    assert len(set(ids.values())) == 10
    return ids


async def _press(card, ids, digits, **options):
    return await browser_cdp.press_picture(card, [ids[d] for d in digits], **options)


def _no_picture(card):
    return card is None or card.picture is None


@pytest.fixture
def allow(monkeypatch):
    """운영 출처 제한만 합성 출처 쌍으로 교체한다. 쌍에 없는 출처는 계속 거절한다."""
    pairs = set()
    monkeypatch.setattr(browser_cdp, "_picture_origin_allowed", lambda top, receiver: (top, receiver) in pairs)
    return pairs


# -- 1. 외부 프레임 정상 입력 --------------------------------------------------------------------------------------
@pytest.mark.parametrize("top_host, frame_host", [("127.0.0.1", "localhost"), ("localhost", "127.0.0.1")])
def test_picture_keypad_in_cross_origin_frame(allow, top_host, frame_host):
    async def body(lab):
        tab = await lab.open(top_host, frame_host)
        assert (tab.top, tab.origin) == (f"http://{top_host}:{lab.port}", f"http://{frame_host}:{lab.port}")
        allow.add((tab.top, tab.origin))
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        assert (card.target_id, card.top_origin, card.origin) == (tab.target, tab.top, tab.origin)
        assert all(k["png"].startswith("iVBOR") for k in card.picture.public_keys())
        order = "900753"
        assert await _press(card, ids, order) == ENTERED
        assert await tab.clicks() == list(order)
        assert await tab.top_clicks() == [] and await tab.top_js("downs") == 0

        # 처리기가 기본 동작을 막아도 그 요소에 도달한 누름은 전달된 것이다.
        await tab.reset()
        assert await tab.js("for (const k of pad.children) k.addEventListener('click', e => e.preventDefault()); true")
        assert await _press(card, ids, "12") == ENTERED
        assert await tab.clicks() == ["1", "2"]

        # 요소까지 가지 못한 누름은 결과 불명이고 다음 키는 누르지 않는다.
        await tab.reset()
        assert await tab.js("addEventListener('click', e => e.stopImmediatePropagation(), {capture: true, once: true});"
                            " true")
        assert await _press(card, ids, "34") == UNCONFIRMED
        await asyncio.sleep(0.3)
        assert await tab.clicks() == ["3"]
        assert await tab.top_clicks() == []

    _run(body)


# -- 2. 출처 규칙 -------------------------------------------------------------------------------------------------
def test_real_origin_rule_rejects_lookalikes():
    real = browser_cdp._picture_origin_allowed
    at = chr(64)
    assert real("https://coupang.com", _RECEIVER) is True
    assert real("https://www.coupang.com", _RECEIVER) is True
    tops = [
        "http://www.coupang.com", "https://www.coupang.com:8443", "https://www.coupang.com:443",
        "https://coupang.com.example.com", "https://www.coupang.com.example.com", "https://xcoupang.com",
        "https://wwwcoupang.com", "https://coupang.co", "https://example.com", "https://www.coupang.com.",
        "https://WWW.COUPANG.COM", "https://www.coupang.com/", "https://www.coupang.com/path",
        "https://www.coupang.com?x=1", "https://www.coupang.com#x", "https://a..coupang.com",
        "https://www.coupang.com" + at + "example.com", "https://example.com" + at + "www.coupang.com",
        "https://user" + at + "www.coupang.com", "https://user:pw" + at + "www.coupang.com",
        "", "null", "https://", None, 0,
    ]
    for top in tops:
        assert real(top, _RECEIVER) is False, repr(top)
    receivers = [
        "http://rocketpay.coupang.com", "https://rocketpay.coupang.com:8443", "https://rocketpay.coupang.com:443",
        "https://rocketpay.coupang.com.example.com", "https://xrocketpay.coupang.com",
        "https://evil.rocketpay.coupang.com", "https://rocketpay.coupang.com/", "https://ROCKETPAY.coupang.com",
        "https://www.coupang.com", "https://coupang.com", "https://example.com" + at + "rocketpay.coupang.com",
        "https://rocketpay.coupang.com" + at + "example.com", "", "null", None,
    ]
    for receiver in receivers:
        assert real("https://www.coupang.com", receiver) is False, repr(receiver)
    assert real(_RECEIVER.replace("https", "http"), "https://www.coupang.com") is False
    # 루프백 시험 출처는 운영 규칙에서 언제나 거절이다.
    assert real("http://127.0.0.1:8000", "http://localhost:8000") is False


def test_real_origin_rule_rejects_non_hostname_lookalikes():
    # 호스트 이름이 될 수 없는 문자열. 브라우저는 역슬래시를 경로 구분자로 읽으므로 첫 값의 실제 호스트는
    # coupang.com이 아니다. 빈 이름표(".coupang.com")도 올바른 호스트가 아니다.
    real = browser_cdp._picture_origin_allowed
    for top in ("https://evil.example.com\\.coupang.com", "https://evil.example.com .coupang.com",
                "https://evil.example.com%2f.coupang.com", "https://evil.example.com|.coupang.com",
                "https://.coupang.com"):
        assert real(top, _RECEIVER) is False, repr(top)


def test_picture_origin_rules_in_browser(monkeypatch):
    async def body(lab):
        # 실제 규칙에서는 루프백 문서에 카드를 발급하지 않는다.
        tab = await lab.open("127.0.0.1", "localhost")
        await tab.pad()
        assert _no_picture(await tab.card())
        assert await tab.clicks() == []

        allowed = (tab.top, tab.origin)
        monkeypatch.setattr(browser_cdp, "_picture_origin_allowed", lambda top, receiver: (top, receiver) == allowed)
        # 허용 쌍과 포트만 다른 수신 출처
        other = await lab.open("127.0.0.1", "localhost", frame_port=lab.other)
        assert other.origin == f"http://localhost:{lab.other}" and other.origin != tab.origin
        await other.pad()
        assert _no_picture(await other.card())
        # 상위·수신 출처가 뒤바뀐 문서
        swapped = await lab.open("localhost", "127.0.0.1")
        await swapped.pad()
        assert _no_picture(await swapped.card())
        # 허용된 상위 문서 자신에 있는 숫자판(수신 출처가 상위 출처)
        assert await other.top_js("room.innerHTML = ''; buildPad(room); settle()", True)
        await other.js("room.innerHTML = ''; true")
        assert _no_picture(await other.card())
        for each in (other, swapped):
            assert await each.clicks() == [] and await each.top_clicks() == []
        # 대조군: 허용 쌍 그대로의 문서는 발급된다.
        _ids(await tab.card())

    _run(body)


# -- 3. 탭·문서·노드 교체 -------------------------------------------------------------------------------------------
def test_picture_replaced_tab_document_or_node(allow):
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))

        # 하위 문서 이동 뒤 같은 숫자판을 다시 그려도 누르지 않는다.
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        await tab.navigate_frame("/frame?before=0&after=0&v=2")
        await tab.pad()
        assert await _press(card, ids, "123") == STALE
        assert await tab.clicks() == [] and await tab.top_clicks() == []

        # 최상위 문서를 다시 읽은 뒤
        card = await tab.card()
        ids = _ids(card)
        await tab.reload()
        await tab.pad()
        assert await _press(card, ids, "123") == STALE
        assert await tab.clicks() == [] and await tab.top_clicks() == []

        # 대조군: 새 문서에서 새로 발급한 카드는 누른다.
        card = await tab.card()
        ids = _ids(card)
        assert await _press(card, ids, "4") == ENTERED
        assert await tab.clicks() == ["4"]

        # 키 노드 하나를 같은 모양의 복제본으로 교체
        await tab.reset()
        assert await tab.js("key(4).replaceWith(key(4).cloneNode(true)), settle()", True)
        assert await _press(card, ids, "123") == STALE
        assert await tab.clicks() == []

        # 첫 누름 뒤 다음 키 노드 교체: 이미 하나를 눌렀으므로 결과 불명, 정확히 한 번
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        assert await tab.js("key(1).addEventListener('click', () => key(2).replaceWith(key(2).cloneNode(true)),"
                            " {once: true}), true")
        assert await _press(card, ids, "12") == UNCONFIRMED
        await asyncio.sleep(0.3)
        assert await tab.clicks() == ["1"]

        # 탭을 닫고 같은 주소의 새 탭
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        await tab.close()
        again = await lab.open("127.0.0.1", "localhost")
        await again.pad()
        assert await _press(card, ids, "123") == STALE
        assert await again.clicks() == [] and await again.top_clicks() == []

    _run(body)


# -- 4. 가림 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("where, transparent, covered", [
    ("top", False, "document.getElementById('f')"),
    ("top", True, "document.getElementById('f')"),
    ("frame", False, "pad"),
    ("frame", True, "pad"),
    ("frame", False, "key(5)"),
    ("frame", True, "key(5)"),
])
def test_picture_occluded(allow, where, transparent, covered):
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        js = tab.top_js if where == "top" else tab.js
        assert await js(f"overlay({covered}, {str(transparent).lower()}), settle()", True)
        result = await _press(card, ids, "15")
        await asyncio.sleep(0.3)
        clicks, top = await tab.clicks(), await tab.top_clicks()
        assert result != ENTERED, (result, clicks)
        # 가림막이나 다른 키는 한 번도 눌리지 않는다. 가리지 않은 첫 키만 눌렸을 수 있다.
        assert top == [] and await tab.top_js("downs") == 0
        assert clicks in ([], ["1"]), clicks
        assert result == (STALE if clicks == [] else UNCONFIRMED), (result, clicks)

    _run(body)


# -- 5. 혼합판과 중복판 -----------------------------------------------------------------------------------------------
def test_mixed_or_duplicate_pads_have_no_picture_card(allow):
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))
        for label, in_frame, in_top in [
            ("digits-beside", "digitButtons(room)", None),
            ("text-in-key", "key(5).textContent = '5'", None),
            ("two-pads", "buildPad(room)", None),
            ("digits-in-top", None, "digitButtons(room)"),
            ("pad-in-top", None, "buildPad(room)"),
        ]:
            await tab.pad()
            assert await tab.top_js("room.innerHTML = ''; true")
            if in_frame:
                assert await tab.js(f"{in_frame}; settle()", True)
            if in_top:
                assert await tab.top_js(f"{in_top}; settle()", True)
            card = await tab.card()
            assert _no_picture(card), label
            assert await tab.clicks() == [] and await tab.top_clicks() == [], label
        # 대조군: 추가 요소를 지우면 발급된다.
        await tab.pad()
        assert await tab.top_js("room.innerHTML = ''; settle()", True)
        _ids(await tab.card())

    _run(body)


# -- 6. 배치·그림 변경 ----------------------------------------------------------------------------------------------
_CHANGES = [
    ("reorder", "pad.insertBefore(key(5), key(2))"),
    ("move", "key(4).style.transform = 'translateX(3px)'"),
    ("swap", "paint(key(2), '4'), paint(key(4), '2')"),
    ("image", "paint(key(8), 'X')"),
    ("unrelated-image", "paint(key(0), 'Y')"),
    ("hide", "key(7).style.visibility = 'hidden'"),
    ("remove", "key(0).remove()"),
]


def test_picture_layout_or_image_change(allow):
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))
        for label, change in _CHANGES:
            # 발급 뒤 누르기 전 변경: 아무것도 누르지 않는다.
            await tab.pad()
            card = await tab.card()
            ids = _ids(card)
            assert await tab.js(f"{change}; settle()", True)
            assert await _press(card, ids, "13") == STALE, label
            assert await tab.clicks() == [], label
        for label, change in _CHANGES:
            # 첫 누름 직후 변경: 정확히 한 번 누르고 결과 불명
            await tab.pad()
            card = await tab.card()
            ids = _ids(card)
            assert await tab.js(f"key(1).addEventListener('click', () => {{ {change}; }}, {{once: true}}), true")
            result = await _press(card, ids, "13")
            await asyncio.sleep(0.3)
            assert (result, await tab.clicks()) == (UNCONFIRMED, ["1"]), label
        assert await tab.top_clicks() == []

    _run(body)


# -- 7. 시간 초과 --------------------------------------------------------------------------------------------------
_BUSY = "const t = performance.now(); while (performance.now() - t < 2500);"


def test_picture_timeout_never_clicks_later(allow):
    async def body(lab):
        loop = asyncio.get_running_loop()
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))

        # 첫 키의 처리기가 멈춘다. 그 한 번 뒤로는 시간이 지나도 더 누르지 않는다.
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        assert await tab.js("key(1).addEventListener('click', () => { " + _BUSY + " }, {once: true}), true")
        started = loop.time()
        result = await _press(card, ids, "123", timeout=1.0)
        elapsed = loop.time() - started
        assert result == UNCONFIRMED
        assert elapsed < 2.5, elapsed
        await asyncio.sleep(2.5)
        assert await tab.clicks() == ["1"]
        await asyncio.sleep(1.0)
        assert await tab.clicks() == ["1"]

        # 누르기 전부터 수신 문서 또는 상위 문서가 멈춘다. 멈춤이 풀린 뒤에도 누르지 않는다.
        for runner in (tab.js, tab.top_js):
            await tab.pad()
            card = await tab.card()
            ids = _ids(card)
            assert await runner("setTimeout(() => { " + _BUSY + " }, 0), true")
            assert await _press(card, ids, "12", timeout=1.0) == STALE
            await asyncio.sleep(2.5)
            assert await tab.clicks() == [] and await tab.top_clicks() == []
            await asyncio.sleep(1.0)
            assert await tab.clicks() == []

        # 대조군: 멈춤이 끝난 뒤 같은 카드는 정상으로 누른다.
        assert await _press(card, ids, "12") == ENTERED
        assert await tab.clicks() == ["1", "2"]

    _run(body)


# -- 8. 남의 키·잘못된 형식 ---------------------------------------------------------------------------------------
class _LooksLikeKey(str):
    def __eq__(self, other):
        return True

    __hash__ = str.__hash__


def test_picture_foreign_or_malformed_keys(allow):
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))
        await tab.pad()
        first = await tab.card()
        foreign = _ids(first)
        card = await tab.card()
        ids = _ids(card)
        assert not set(foreign.values()) & set(ids.values()), "카드마다 키 ID가 새로 만들어져야 한다"
        good = [ids[d] for d in "123456"]
        bad = [
            [foreign[d] for d in "123456"],
            good[:5] + [foreign["6"]],
            "123456", list("123456"), [1, 2, 3, 4, 5, 6], [True],
            [{"row": 0, "column": 0}], [[0, 0]], [(10.0, 20.0)], [{"x": 36, "y": 24}],
            [good[0].upper()], [good[0] + " "], [" " + good[0]], [good[0][:-1]], [good[0] + "0"],
            [good[0] + "\n"], ["\u0000"], [good[0].encode()], [_LooksLikeKey("0" * 32)],
            good[0], {good[0]: 1}, set(good), [], None, [None], good * 11,
        ]
        for keys in bad:
            assert await browser_cdp.press_picture(card, keys) == REJECTED, type(keys)
        # 다른 입력 함수로 그림 카드를 누르지 않는다.
        assert await browser_cdp.press_keypad(card, "123456") != ENTERED
        assert await browser_cdp.insert_text(card, "123456") != ENTERED
        await asyncio.sleep(0.3)
        assert await tab.clicks() == [] and await tab.top_clicks() == []
        # 글자 입력 대상에는 그림 키를 누르지 않는다.
        assert await tab.js("room.insertAdjacentHTML('beforeend', '<input id=plain>'), plain.focus(), true")
        text = await tab.text_focus()
        assert await browser_cdp.press_picture(text, good) != ENTERED
        assert await tab.clicks() == []
        # 대조군: 같은 카드의 올바른 키는 누른다.
        assert await browser_cdp.press_picture(card, good) == ENTERED
        assert await tab.clicks() == list("123456")

    _run(body)


# -- 9. 스크롤 ---------------------------------------------------------------------------------------------------
def test_picture_scrolled_page_and_frame(allow):
    async def body(lab):
        cases = [
            ("top", dict(top_before=900, top_after=900), 850, 0, "2580"),
            ("frame", dict(frame_before=600, frame_after=600), 0, 560, "147"),
            ("both", dict(top_before=900, top_after=900, frame_before=600, frame_after=600), 850, 560, "369"),
        ]
        for label, layout, top_scroll, frame_scroll, digits in cases:
            tab = await lab.open("127.0.0.1", "localhost", **layout)
            allow.add((tab.top, tab.origin))
            # 화면 밖 외부 프레임은 그리기가 멈추므로 상위 문서를 먼저 스크롤한다.
            assert await tab.top_js(f"scrollTo(0, {top_scroll}), settle()", True)
            await tab.pad()
            assert await tab.js(f"scrollTo(0, {frame_scroll}), settle()", True)
            assert await tab.top_js("scrollY") == top_scroll and await tab.js("scrollY") == frame_scroll
            card = await tab.card()
            ids = _ids(card)
            assert await _press(card, ids, digits) == ENTERED, label
            assert await tab.clicks() == list(digits), label
            assert await tab.top_clicks() == [] and await tab.top_js("downs") == 0, label
            # 발급 뒤 스크롤로 키 위치가 바뀌면 누르지 않는다.
            await tab.reset()
            scroller = tab.top_js if top_scroll else tab.js
            assert await scroller("scrollBy(0, 7), settle()", True)
            assert await _press(card, ids, digits) == STALE, label
            assert await tab.clicks() == [], label
            await tab.close()

    _run(body)


# -- 10. 분리 입력칸 ---------------------------------------------------------------------------------------------
_BOX = "<input maxlength=1 class=box>"
_SIX = "<form>" + _BOX * 6 + "</form>"


def _code(length):
    return "".join(secrets.choice("0123456789") for _ in range(length))


def test_segmented_boxes_in_cross_origin_frame():
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")

        async def fresh(markup, advance=False):
            assert await tab.js(f"boxes({json.dumps(markup)}, {str(advance).lower()})")
            return await tab.text_focus()

        # 정상: 칸마다 한 글자
        code = _code(6)
        focus = await fresh(_SIX)
        assert await browser_cdp.insert_text(focus, code) == ENTERED
        assert await tab.js("values()") == list(code) and await tab.js("typed") == 6
        assert await tab.js("[...room.querySelectorAll('input')].every(b => "
                            "getComputedStyle(b).webkitTextSecurity === 'disc')")

        # 길이가 칸 수와 다르면 아무것도 넣지 않는다.
        for value in (code[:5], code + "1", code[:1]):
            focus = await fresh(_SIX)
            assert await browser_cdp.insert_text(focus, value) == REJECTED, len(value)
            assert await tab.js("values()") == [""] * 6 and await tab.js("typed") == 0

        # 미리 채워진 칸이 있으면 덮어쓰지 않는다.
        for filled in (0, 2):
            markup = "<form>" + "".join("<input maxlength=1 class=box value=9>" if i == filled else _BOX
                                        for i in range(6)) + "</form>"
            expected = ["9" if i == filled else "" for i in range(6)]
            focus = await fresh(markup)
            assert await browser_cdp.insert_text(focus, code) != ENTERED, filled
            assert await tab.js("values()") == expected and await tab.js("typed") == 0, filled

        # 서로 다른 폼은 한 묶음이 아니다.
        two = "<form>" + _BOX * 3 + "</form><form>" + _BOX * 3 + "</form>"
        focus = await fresh(two)
        assert await browser_cdp.insert_text(focus, code) == REJECTED
        assert await tab.js("values()") == [""] * 6 and await tab.js("typed") == 0
        short = _code(3)
        focus = await fresh(two)
        assert await browser_cdp.insert_text(focus, short) == ENTERED
        assert await tab.js("values()") == list(short) + [""] * 3 and await tab.js("typed") == 3

        # 한 글자 칸이 아닌 칸이 끼면 그 뒤는 이어진 묶음이 아니다.
        split = "<form>" + _BOX * 3 + "<input maxlength=2>" + _BOX * 3 + "</form>"
        focus = await fresh(split)
        assert await browser_cdp.insert_text(focus, code) != ENTERED
        assert await tab.js("values()") == [""] * 7 and await tab.js("typed") == 0

        # 입력마다 다음 칸으로 초점을 옮기는 페이지도 한 칸에 한 글자, 중복 없음
        focus = await fresh(_SIX, advance=True)
        assert await browser_cdp.insert_text(focus, code) == ENTERED
        assert await tab.js("values()") == list(code) and await tab.js("typed") == 6
        assert await tab.top_js("log.length === 0 && !document.querySelector('input')")

    _run(body)


# -- 11. 입력 뒤 가림 ---------------------------------------------------------------------------------------------
def test_text_entry_is_masked_and_password_untouched():
    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")

        async def shot():
            frame = await tab.top_js("(() => { const r = document.getElementById('f').getBoundingClientRect();"
                                     " return [r.x, r.y]; })()")
            box = await tab.js("(() => { const r = plain.getBoundingClientRect(); "
                               "return [r.x, r.y, r.width, r.height]; })()")
            clip = dict(x=frame[0] + box[0], y=frame[1] + box[1], width=box[2], height=box[3], scale=1)
            return (await lab.cdp.call("Page.captureScreenshot", {"format": "png", "clip": clip}, tab.main))["data"]

        assert await tab.js("room.innerHTML = '<input id=plain style=\"font-size:24px;width:220px\">"
                            "<input id=secret type=password>'; plain.focus(); document.activeElement === plain")
        focus = await tab.text_focus()
        assert await browser_cdp.insert_text(focus, "W8W8W8") == ENTERED
        assert await tab.js("plain.value") == "W8W8W8"
        assert await tab.js("getComputedStyle(plain).webkitTextSecurity") == "disc"
        assert await tab.js("plain.blur(), settle()", True)
        masked = await shot()
        assert await tab.js("window.kept = plain.style.webkitTextSecurity; "
                            "plain.style.webkitTextSecurity = 'none'; settle()", True)
        revealed = await shot()
        assert await tab.js("plain.style.webkitTextSecurity = kept; settle()", True)
        assert await shot() == masked, "같은 가림 상태는 같은 화면이어야 한다"
        assert masked != revealed, "가림이 화면에 반영돼야 한다"

        assert await tab.js("secret.focus(), document.activeElement === secret")
        focus = await tab.text_focus()
        assert await browser_cdp.insert_text(focus, "p4ssw0rd") == ENTERED
        assert await tab.js("secret.value === 'p4ssw0rd' && secret.getAttribute('style') === null")

    _run(body)


# -- 12. 비노출 --------------------------------------------------------------------------------------------------
def test_marker_and_key_ids_never_exposed(allow, caplog, capfd):
    caplog.set_level(logging.DEBUG)
    for name in ("hejo_app", "websockets", "websockets.client"):
        caplog.set_level(logging.DEBUG, logger=name)
    marker = "mk" + secrets.token_hex(12)
    secrets_seen = [marker]
    errors = []

    async def attempt(work):
        try:
            return await work
        except Exception as exc:  # 예외 자체는 허용하되 내용에 비밀이 섞이면 안 된다.
            errors.append(exc)
            return None

    def boom():
        raise ZeroDivisionError("live check")

    async def body(lab):
        tab = await lab.open("127.0.0.1", "localhost")
        allow.add((tab.top, tab.origin))
        await tab.pad()
        card = await tab.card()
        ids = _ids(card)
        pngs = [k["png"] for k in card.picture.public_keys()]
        secrets_seen.extend(ids.values())
        secrets_seen.extend(png[64:112] for png in pngs)
        for shown in (repr(card), str(card), repr(card.picture), str(card.picture), f"{card!r}"):
            assert not any(s in shown for s in secrets_seen[1:]), "Focus·그림 표시 문자열에 키 ID나 그림이 있음"

        assert await attempt(_press(card, ids, "135")) == ENTERED
        assert await attempt(_press(card, ids, "2", live=boom)) != ENTERED
        assert await tab.js("paint(key(8), 'X'), settle()", True)
        assert await attempt(_press(card, ids, "2")) == STALE
        assert await attempt(browser_cdp.press_picture(card, [ids["1"][::-1]])) == REJECTED
        dead = replace(card, ws_url="ws://127.0.0.1:9/devtools/page/x", cdp_url="http://127.0.0.1:9")
        assert await attempt(_press(dead, ids, "1")) != ENTERED
        assert await tab.clicks() == list("135")
        # 페이지 어디에도 키 ID가 남지 않는다.
        for page in (tab.js, tab.top_js):
            dom = await page("document.documentElement.outerHTML + JSON.stringify(Object.getOwnPropertyNames(window))"
                             " + JSON.stringify(localStorage) + JSON.stringify(sessionStorage) + document.cookie")
            assert not any(key in dom for key in ids.values())

        # 글자 입력: 정상, 이벤트 처리기 오류, 만료된 대상, 끊긴 주소, 권한 확인 오류
        assert await tab.js("room.innerHTML = '<input id=plain>'; plain.focus(); true")
        focus = await tab.text_focus()
        assert await attempt(browser_cdp.insert_text(focus, marker)) == ENTERED
        assert await tab.js("plain.value = ''; plain.onbeforeinput = () => { throw new Error('page') }; true")
        await attempt(browser_cdp.insert_text(focus, marker))
        await attempt(browser_cdp.insert_text(focus, marker, live=boom))
        await attempt(browser_cdp.insert_text(replace(focus, ws_url="ws://127.0.0.1:9/devtools/page/x"), marker))
        assert await tab.js("room.innerHTML = '<input id=plain>'; plain.focus(); true")
        await attempt(browser_cdp.insert_text(focus, marker))
        assert await tab.top_js("!document.documentElement.outerHTML.includes(" + json.dumps(marker) + ")")

    _run(body)
    texts = ["".join(traceback.format_exception(exc)) + repr(exc) for exc in errors]
    for record in caplog.records:
        texts.append(record.getMessage())
        texts.append(repr(record.args))
        texts.append(record.exc_text or "")
        if record.exc_info:
            texts.append("".join(traceback.format_exception(*record.exc_info)))
    captured = capfd.readouterr()
    texts.extend((captured.out, captured.err))
    leaked = [n for n, s in enumerate(secrets_seen) if any(s in text for text in texts)]
    assert leaked == [], f"표식·키 ID·그림이 예외·로그·출력에 노출됨(항목 번호 {leaked})"
