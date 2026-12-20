"""83차 그림 숫자판(T83A), 분리 입력칸과 입력 뒤 가림, 찍힌 문서와 함께 읽는 화면.

순수 함수와 입력 검사는 브라우저 없이, 나머지는 HEJO_TEST_BROWSER로 지정한 시험 전용 Chromium(임시 프로필, 임의 포트)에서
시험한다. 운영 브라우저·포트·실제 `~/.hermes`는 쓰지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import json
import re
import struct
import threading
import zlib
from contextlib import asynccontextmanager, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest

import test_secure_input_browser as live
from harness import async_test
from hejo_app.head import browser_cdp


# -- 출처 -----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("top, receiver, allowed", [
    ("https://coupang.com", "https://rocketpay.coupang.com", True),
    ("https://www.coupang.com", "https://rocketpay.coupang.com", True),
    ("https://checkout.pay.coupang.com", "https://rocketpay.coupang.com", True),
    ("https://rocketpay.coupang.com", "https://rocketpay.coupang.com", True),
    ("http://www.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com:8443", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com:443", "https://rocketpay.coupang.com", False),
    ("https://evilcoupang.com", "https://rocketpay.coupang.com", False),
    ("https://coupang.com.example.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com/", "https://rocketpay.coupang.com", False),
    ("https://user" + chr(64) + "www.coupang.com", "https://rocketpay.coupang.com", False),  # 사용자 정보가 붙은 출처
    ("https://www.coupang.com", "https://rocketpay.coupang.com:443", False),
    ("https://www.coupang.com", "https://pay.coupang.com", False),
    ("https://www.coupang.com", "http://rocketpay.coupang.com", False),
    ("https://www.coupang.com", "https://rocketpay.coupang.com.example.com", False),
    ("https://example.com", "https://rocketpay.coupang.com", False),
    (None, "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com", None, False),
    # 올바른 호스트 이름이 아닌 닮은꼴은 모두 거절한다.
    ("https://evil.example.com\\.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://evil.example.com .coupang.com", "https://rocketpay.coupang.com", False),
    ("https://evil.example.com%2f.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://evil.example.com|.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://a..coupang.com", "https://rocketpay.coupang.com", False),
    ("https://-a.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://a-.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://" + "a" * 64 + ".coupang.com", "https://rocketpay.coupang.com", False),
    ("https://" + "a" * 63 + ".coupang.com", "https://rocketpay.coupang.com", True),
    ("https://a-b.c1.coupang.com", "https://rocketpay.coupang.com", True),
    ("https://WWW.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.Coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com.", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com?x", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com#x", "https://rocketpay.coupang.com", False),
    (" https://www.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com\n", "https://rocketpay.coupang.com", False),
    ("https://xn--o39a.coupang.com", "https://rocketpay.coupang.com", True),
    ("https://ö.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com", "https://rocketpay.coupang.com/", False),
    ("https://www.coupang.com", "https://ROCKETPAY.coupang.com", False),
    ("https://www.coupang.com", " https://rocketpay.coupang.com", False),
    (b"https://www.coupang.com", "https://rocketpay.coupang.com", False),
    ("https://www.coupang.com", b"https://rocketpay.coupang.com", False),
])
def test_picture_origin_allowed(top, receiver, allowed):
    assert browser_cdp._picture_origin_allowed(top, receiver) is allowed


# -- 배치 -----------------------------------------------------------------------------------------------------------
def _boxes(cells, step=(76, 52), size=(72, 48)):
    return [(c * step[0] + size[0] / 2, r * step[1] + size[1] / 2, *size) for r, c in cells]


STANDARD = [(r, c) for r in range(3) for c in range(3)] + [(3, 1)]


def test_grid_accepts_only_three_full_rows_and_centre_of_last():
    assert browser_cdp._grid(_boxes(STANDARD)) == STANDARD
    shuffled = STANDARD[3:] + STANDARD[:3]
    assert browser_cdp._grid(_boxes(shuffled)) == shuffled
    # 반 화소 어긋남은 같은 줄·칸으로 본다.
    jitter = [(x + (i % 2) * 0.5, y - (i % 3) * 0.5, w, h) for i, (x, y, w, h) in enumerate(_boxes(STANDARD))]
    assert browser_cdp._grid(jitter) == STANDARD


@pytest.mark.parametrize("cells", [
    STANDARD[:9] + [(3, 0)],                      # 마지막 줄 왼쪽
    STANDARD[:9] + [(3, 2)],                      # 마지막 줄 오른쪽
    STANDARD[:8] + [(3, 0), (3, 1)],              # 첫 세 줄이 가득하지 않다
    STANDARD[:9] + [(2, 2)],                      # 같은 자리 두 개
    [(r, c) for r in range(2) for c in range(5)],  # 5열
    [(0, c) for c in range(10)],                  # 한 줄
])
def test_grid_refuses_other_layouts(cells):
    assert browser_cdp._grid(_boxes(cells)) is None


def test_grid_refuses_ambiguous_spacing_and_wrong_count():
    boxes = _boxes(STANDARD)
    # 열 사이가 키 크기의 반보다 가까우면 같은 열인지 다른 열인지 모호하다.
    assert browser_cdp._grid(_boxes(STANDARD, step=(20, 52))) is None
    assert browser_cdp._grid(boxes[:9]) is None
    assert browser_cdp._grid(boxes + boxes[:1]) is None
    assert browser_cdp._grid([(float("nan"), *box[1:]) for box in boxes]) is None
    assert browser_cdp._grid([(*box[:2], 0, 0) for box in boxes]) is None


# -- PNG -----------------------------------------------------------------------------------------------------------
def _png_with_filters(width, height, rows, filters, color=6):
    bpp = 4 if color == 6 else 3
    raw = b""
    previous = bytes(width * bpp)
    for row, kind in zip(rows, filters):
        out = bytearray()
        for x, value in enumerate(row):
            a = row[x - bpp] if x >= bpp else 0
            b = previous[x]
            c = previous[x - bpp] if x >= bpp else 0
            if kind == 0:
                predictor = 0
            elif kind == 1:
                predictor = a
            elif kind == 2:
                predictor = b
            elif kind == 3:
                predictor = (a + b) // 2
            else:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                predictor = a if pa <= pb and pa <= pc else b if pb <= pc else c
            out.append((value - predictor) & 255)
        raw += bytes([kind]) + bytes(out)
        previous = row

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", width, height, 8, color, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw))
            + chunk(b"IEND", b""))


@pytest.mark.parametrize("color", [6, 2])
def test_png_rows_undo_every_filter_and_encode_round_trips(color):
    bpp = 4 if color == 6 else 3
    width, height = 5, 5
    rows = [bytes((x * 37 + y * 91 + k * 13) & 255 for x in range(width) for k in range(bpp)) for y in range(height)]
    png = _png_with_filters(width, height, rows, [0, 1, 2, 3, 4], color)
    decoded = browser_cdp._png_rows(base64.b64encode(png).decode())
    assert decoded == (width, height, color, rows)
    again = browser_cdp._png_encode(width, height, color, rows)
    assert browser_cdp._png_rows(base64.b64encode(again).decode()) == (width, height, color, rows)


def test_png_rows_refuses_other_images():
    rows = [bytes(8)] * 2
    good = _png_with_filters(2, 2, rows, [0, 0])
    assert browser_cdp._png_rows(base64.b64encode(good).decode()) is not None
    for data in (None, "not base64!", base64.b64encode(b"GIF89a").decode(),
                 base64.b64encode(good[:-20]).decode(),                      # 잘린 파일
                 base64.b64encode(good.replace(b"\x08\x06", b"\x10\x06", 1)).decode()):  # 16비트
        assert browser_cdp._png_rows(data) is None
    huge = bytearray(good)
    huge[16:24] = struct.pack(">II", 100_000, 100_000)
    assert browser_cdp._png_rows(base64.b64encode(bytes(huge)).decode()) is None


# -- 카드 자료와 입력 검사 --------------------------------------------------------------------------------------------
def _picture(count=10):
    slots = tuple(browser_cdp._Slot(r, c, 100 + i, 1.0, 2.0, 1.0, 2.0, "digest", (0.0, 0.0, 1.0, 1.0))
                  for i, (r, c) in enumerate(STANDARD[:count]))
    ids = tuple("abcdef0123"[i] * 32 for i in range(count))
    return browser_cdp._Picture(slots, ids, tuple("iVBORpng" + str(i) for i in range(count)))


def _focus(picture=None, node=None):
    doc = browser_cdp._Document("T", "L", "https://www.coupang.com")
    return browser_cdp.Focus("http://127.0.0.1:1", "T", "ws://127.0.0.1:1/devtools/page/T", doc.origin, node,
                             doc.origin, (doc,), (), picture)


def test_public_keys_and_hidden_representation():
    picture = _picture()
    keys = picture.public_keys()
    assert [set(k) for k in keys] == [{"id", "row", "column", "png"}] * 10
    assert [(k["row"], k["column"]) for k in keys] == STANDARD
    focus = _focus(picture)
    for text in (repr(focus), str(focus), repr(picture)):
        assert not any(key_id in text for key_id in picture.ids) and "iVBOR" not in text
    assert browser_cdp.Focus("u", "t", "w", "o").picture is None


@async_test
async def test_press_picture_rejects_foreign_or_malformed_keys_without_connecting(monkeypatch):
    async def never(*args, **kwargs):
        raise AssertionError("검사 전에 브라우저에 연결했다")

    monkeypatch.setattr(browser_cdp, "_submit", never)
    picture = _picture()
    focus = _focus(picture)
    other = "9" * 32
    for keys in ([], [other], [picture.ids[0], other], "".join(picture.ids[:6]), [1, 2], None,
                 [picture.ids[0].upper()], [picture.ids[0]] * 65, {picture.ids[0]: 1}):
        assert await browser_cdp.press_picture(focus, keys) == browser_cdp.REJECTED, keys
    assert await browser_cdp.press_picture(_focus(None), [picture.ids[0]]) == browser_cdp.STALE
    assert await browser_cdp.press_picture(_focus(picture, node=5), [picture.ids[0]]) == browser_cdp.STALE


@async_test
async def test_press_picture_passes_card_positions_in_order(monkeypatch):
    seen = []

    async def submit(focus, indexes, operation, live, timeout):
        seen.append((indexes, operation, timeout))
        return "entered"

    monkeypatch.setattr(browser_cdp, "_submit", submit)
    picture = _picture()
    ids = picture.ids
    assert await browser_cdp.press_picture(_focus(picture), [ids[9], ids[0], ids[0], ids[7]], timeout=3) == "entered"
    assert seen == [((9, 0, 0, 7), browser_cdp._press_picture, 3)]


@pytest.mark.parametrize("changed", [False, True])
@async_test
async def test_first_press_requires_same_pixels_as_issued(monkeypatch, changed):
    """지문이 같아도 다시 찍은 화소가 발급 때와 다르면 아무것도 누르지 않는다. 화소 확인은 첫 누름 전에 한 번이다."""
    base = _picture()
    picture = browser_cdp._Picture(base.slots, base.ids,
                                   tuple(base64.b64encode(f"png{i}".encode()).decode() for i in range(10)))
    focus = _focus(picture)
    shots, delivered = [], []

    async def attach(self):
        return None

    async def snapshot(conn, pad, binding):
        pad.buttons = {i: browser_cdp._Button("F", None, 1, "m", 1.0, 2.0) for i in range(10)}
        return focus.documents, picture.slots, [browser_cdp._Element(None, "o")] * 10, \
            {"cssLayoutViewport": {"pageX": 0, "pageY": 0}}

    async def visible(conn, elements):
        return True

    async def key_pngs(conn, boxes, offset):
        shots.append(len(boxes))
        pngs = [base64.b64decode(png) for png in picture.pngs]
        return [b"other"] + pngs[1:] if changed else pngs

    async def frame_points(conn, pad, path, key):
        return 0, [1.0, 2.0]

    async def hit(conn, pad, button):
        return browser_cdp._Element(None, "o")

    async def deliver(self, conn, element, function, *args):
        assert function == browser_cdp._PICTURE_CLICK_FN
        self.sent = True
        delivered.append(args[1])
        return "entered"

    monkeypatch.setattr(browser_cdp._PictureKeypad, "attach", attach)
    monkeypatch.setattr(browser_cdp, "_picture_snapshot", snapshot)
    monkeypatch.setattr(browser_cdp, "_all_visible", visible)
    monkeypatch.setattr(browser_cdp, "_key_pngs", key_pngs)
    monkeypatch.setattr(browser_cdp, "_frame_points", frame_points)
    monkeypatch.setattr(browser_cdp, "_hit_button", hit)
    monkeypatch.setattr(browser_cdp, "_check_path", lambda *a: asyncio.sleep(0))
    monkeypatch.setattr(browser_cdp._Attempt, "deliver", deliver)
    attempt = browser_cdp._Attempt(None)
    conn = type("Conn", (), {"secure_input": True})()
    result = await browser_cdp._press_picture(conn, focus, (3, 3, 0), attempt)
    assert result == ("stale" if changed else "entered")
    assert delivered == ([] if changed else ["m"] * 3) and attempt.sent is not changed
    assert shots == [10]


def test_only_picture_click_ignores_prevented_default():
    # 글자 숫자판의 누름 함수는 그대로 기본 동작이 막히면 결과 불명이다.
    assert "clicks === 1 && !event.defaultPrevented ? 'entered'" in browser_cdp._CLICK_FN
    assert browser_cdp._CLICK_FN == browser_cdp._click_fn(browser_cdp._SECURE_KEYPAD_JS)
    # 그림 키는 그 요소에서 클릭이 정확히 한 번 관측됐는지만 본다(관측은 같은 동기 호출, 같은 노드).
    assert "defaultPrevented" not in browser_cdp._PICTURE_CLICK_FN
    assert "clicks === 1 ? 'entered' : 'unconfirmed'" in browser_cdp._PICTURE_CLICK_FN
    assert "e.composedPath()[0] === this" in browser_cdp._PICTURE_CLICK_FN
    assert browser_cdp._PICTURE_JS in browser_cdp._PICTURE_CLICK_FN


def test_keypad_with_picture_or_text_focus_is_stale_for_other_kind():
    picture_focus = _focus(_picture())
    assert asyncio.run(browser_cdp.insert_text(picture_focus, "1")) == browser_cdp.STALE


class _NoSocket:
    def __init__(self, *args, **kwargs):
        pass

    async def __aenter__(self):
        return object()

    async def __aexit__(self, *exc):
        return False


@pytest.mark.parametrize("refusal, picture_path", [("none", True), ("ambiguous", False), ("viewport", False)])
@async_test
async def test_picture_path_only_when_no_text_keypad(monkeypatch, refusal, picture_path):
    calls = []

    async def bound_url(cdp_url, target_id):
        return "ws://127.0.0.1:1/devtools/page/T"

    async def attach(self):
        return None

    async def keypad_snapshot(conn, keypad, binding):
        raise (browser_cdp._NoKeypad if refusal == "none" else browser_cdp._Refused)(refusal)

    async def picture_card(conn, sessions, binding):
        calls.append(binding)
        doc = browser_cdp._Document("T", "L", "https://www.coupang.com")
        return (doc,), _picture()

    monkeypatch.setattr(browser_cdp, "_bound_url", bound_url)
    monkeypatch.setattr(browser_cdp, "_connect", _NoSocket)
    monkeypatch.setattr(browser_cdp._Keypad, "attach", attach)
    monkeypatch.setattr(browser_cdp, "_keypad_snapshot", keypad_snapshot)
    monkeypatch.setattr(browser_cdp, "_picture_card", picture_card)
    focus = await browser_cdp.focus_snapshot("http://127.0.0.1:1", binding=("T", "L"), element=False)
    assert calls == ([("T", "L")] if picture_path else [])
    assert (focus is not None and focus.picture is not None and focus.keys == ()) is picture_path
    if not picture_path:
        assert focus is None


# -- 시험용 Chromium ------------------------------------------------------------------------------------------------
_SETUP = r"""
window.build = (cells, gap = 4) => {
  document.body.innerHTML = '';
  document.body.style.margin = '8px';
  const pad = document.createElement('div');
  pad.id = 'pad';
  pad.style.cssText = `display:grid;grid-template-columns:repeat(3,72px);grid-auto-rows:48px;gap:${gap}px`;
  document.body.append(pad);
  window.hits = [];
  window.paint = (key, label) => {
    const c = document.createElement('canvas');
    c.width = 72; c.height = 48;
    const ctx = c.getContext('2d');
    ctx.font = '24px sans-serif';
    ctx.fillText(label, 27, 32);
    key.style.backgroundImage = 'url(' + c.toDataURL() + ')';
  };
  cells.forEach((cell, index) => {
    if (!cell) return;
    const key = document.createElement('a');
    key.className = 'pad-key';
    key.style.gridRow = String(Math.floor(index / 3) + 1);
    key.style.gridColumn = String(index % 3 + 1);
    key.style.cursor = 'pointer';
    if (cell.href) key.href = cell.href;
    if (cell.text) key.textContent = cell.text;
    if (cell.d !== undefined) paint(key, cell.label ?? String(cell.d));
    key.id = 'k' + (cell.d ?? cell.text ?? 'blank' + index);
    key.onclick = e => { hits.push(cell.d ?? cell.text ?? 'blank'); if (cell.href) e.preventDefault(); };
    pad.append(key);
  });
  return true;
};
true
"""
NORMAL = [{"d": d} for d in (1, 2, 3, 4, 5, 6, 7, 8, 9)] + [None, {"d": 0}, None]
SHUFFLED = [{"d": d} for d in (5, 3, 8, 0, 1, 9, 2, 7, 4)] + [None, {"d": 6}, None]


def _cells(**changes):
    cells = [dict(c) if c else None for c in SHUFFLED]
    for index, value in changes.items():
        cells[int(index[1:])] = value
    return cells


def _run_live(monkeypatch, scenario, timeout=120):
    executable = live._executable()

    async def exercise(conn, endpoint, port):
        await scenario(conn, endpoint, port)

    monkeypatch.setattr(live, "_exercise", exercise)
    with TemporaryDirectory(dir="/tmp") as directory, live._pages() as port:
        profile = Path(directory).resolve() / "profile"
        with live._browser(executable, profile) as proc:
            asyncio.run(asyncio.wait_for(live._run(proc, profile, port), timeout=timeout))


async def _open_cross_site(conn, port):
    """최상위 127.0.0.1 문서 안에 별도 프로세스의 localhost 프레임을 연다(실제 분리 확인)."""
    top = f"http://127.0.0.1:{port}"
    child = f"http://localhost:{port}"
    page_id = (await conn.call("Target.createTarget", {"url": top + "/top"}))["targetId"]
    await conn.call("Target.activateTarget", {"targetId": page_id})
    async with asyncio.timeout(10):
        while True:
            targets = (await conn.call("Target.getTargets"))["targetInfos"]
            frames = [t for t in targets if t["type"] == "iframe" and t["url"] == child + "/child"]
            if frames:
                break
            await asyncio.sleep(0.05)
    main = (await conn.call("Target.attachToTarget", {"targetId": page_id, "flatten": True}))["sessionId"]
    nested = (await conn.call("Target.attachToTarget", {"targetId": frames[0]["targetId"], "flatten": True}))["sessionId"]
    async with asyncio.timeout(5):
        while not await live._evaluate(conn, main, "document.readyState === 'complete'"):
            await asyncio.sleep(0.05)
        while not await live._evaluate(conn, nested, "document.readyState === 'complete' && !!window.counts"):
            await asyncio.sleep(0.05)
    assert await live._evaluate(conn, nested, "location.origin") == child
    assert await live._evaluate(conn, main, """
        document.querySelector('iframe').style.cssText = 'width:320px;height:300px;border:3px solid;margin:10px';
        true
    """)
    frame = (await conn.call("Page.getFrameTree", {}, main))["frameTree"]["frame"]
    return (page_id, frame["loaderId"]), main, nested, top, child


async def _settle(conn, session):
    """다시 그린 숫자판이 상위 화면에 합성될 때까지 기다린다."""
    assert await live._evaluate(conn, session, """
        new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))
    """, awaitPromise=True)


def _ids(card, cells):
    """숫자 → 카드 키 ID(배치에서 숫자 자리를 찾아 줄·칸으로 대응시킨다)."""
    grid = {(k["row"], k["column"]): k["id"] for k in card.picture.public_keys()}
    return {cell["d"]: grid[divmod(index, 3)] for index, cell in enumerate(cells) if cell and "d" in cell}


@asynccontextmanager
async def _allowed(top, receiver):
    original = browser_cdp._picture_origin_allowed
    browser_cdp._picture_origin_allowed = lambda t, r: (t, r) == (top, receiver)
    try:
        yield
    finally:
        browser_cdp._picture_origin_allowed = original


async def _picture_scenario(conn, endpoint, port):
    binding, main, nested, top, child = await _open_cross_site(conn, port)

    async def js(code, session=nested):
        return await live._evaluate(conn, session, code)

    assert await js(_SETUP)
    assert await js(f"build({json.dumps(SHUFFLED)})")
    await _settle(conn, nested)
    # 실제 허용 함수는 시험 출처(http)를 받지 않는다.
    assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None

    async with _allowed(top, child):
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None and card.picture is not None and card.keys == ()
        assert (card.top_origin, card.origin) == (top, child) and len(card.documents) == 2
        keys = card.picture.public_keys()
        assert sorted((k["row"], k["column"]) for k in keys) == STANDARD
        assert all(re.fullmatch(r"[0-9a-f]{32}", k["id"]) for k in keys) and len({k["id"] for k in keys}) == 10
        assert len(json.dumps({"keys": keys})) <= 1024 * 1024
        shots = []
        for key in keys:
            png = base64.b64decode(key["png"], validate=True)
            width, height = struct.unpack(">II", png[16:24])
            assert png.startswith(b"\x89PNG") and 0 < width <= 256 and 0 < height <= 256 and len(png) <= 64 * 1024
            shots.append(png)
        assert len(set(shots)) == 10
        # 잘라 낸 그림은 그 키 내부를 직접 찍은 화면과 같은 화소다.
        rect = await js("(() => { const r = k5.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()")
        frame_box = await js("""(() => { const f = document.querySelector('iframe'), r = f.getBoundingClientRect(),
            s = getComputedStyle(f); return [r.x + parseFloat(s.borderLeftWidth), r.y + parseFloat(s.borderTopWidth)]; })()""",
                             main)
        clip = dict(x=frame_box[0] + rect[0], y=frame_box[1] + rect[1], width=rect[2], height=rect[3], scale=1)
        direct = (await conn.call("Page.captureScreenshot", {"format": "png", "clip": clip}, main))["data"]
        five = _ids(card, SHUFFLED)[5]
        mine = next(k["png"] for k in keys if k["id"] == five)
        assert browser_cdp._png_rows(mine)[3] == browser_cdp._png_rows(direct)[3]

        # 다른 카드는 같은 배치여도 키 ID가 새로 만들어진다.
        other = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert other is not None and not set(other.picture.ids) & set(card.picture.ids)

        ids = _ids(card, SHUFFLED)
        order = [6, 0, 0, 7, 5, 3]
        assert await browser_cdp.press_picture(card, [ids[d] for d in order]) == "entered"
        assert await js("hits") == order
        assert await js("document.activeElement === document.body || document.activeElement === null")

        # 다른 카드의 키·문자열 값은 아무것도 누르지 않는다.
        assert await js("hits = []; true")
        assert await browser_cdp.press_picture(card, [ids[1], other.picture.ids[0]]) == "rejected"
        assert await browser_cdp.press_picture(card, "123456") == "rejected"
        assert await js("hits") == []

        # 발급 뒤 변경은 누르기 전 0회, 첫 누름 뒤 변경은 1회 뒤 중지.
        for change, during, expected in [
            ("paint(k8, 'X')", False, ("stale", [])),
            ("k8.replaceWith(k8.cloneNode(true))", False, ("stale", [])),
            ("pad.style.marginLeft = '3px'", False, ("stale", [])),
            ("pad.append(Object.assign(document.createElement('a'), {className: 'pad-key'}))", False,
             ("entered", [1, 2])),
            ("paint(k8, 'X')", True, ("unconfirmed", [1])),
            ("k9.style.gridColumn = '3'; k9.style.gridRow = '4'", True, ("unconfirmed", [1])),
        ]:
            assert await js(f"build({json.dumps(SHUFFLED)})")
            await _settle(conn, nested)
            card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
            assert card is not None and card.picture is not None, change
            ids = _ids(card, SHUFFLED)
            if during:
                assert await js(f"k1.addEventListener('click', () => {{ {change} }}, {{once: true}}); true")
            else:
                assert await js(f"{change}; true")
                await _settle(conn, nested)
            result = await browser_cdp.press_picture(card, [ids[1], ids[2]])
            assert (result, await js("hits")) == expected, change

        # 상위 문서에서 프레임을 덮으면(보이지만 포인터 통과) 누르지 않는다.
        assert await js(f"build({json.dumps(SHUFFLED)})")
        await _settle(conn, nested)
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        ids = _ids(card, SHUFFLED)
        assert await js("""
            window.cover = document.createElement('div');
            cover.style.cssText = 'position:fixed;inset:0;z-index:10;background:rgba(0,0,0,.4);pointer-events:none';
            document.body.append(cover);
            true
        """, main)
        assert await browser_cdp.press_picture(card, [ids[1]]) == "stale"
        assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None
        assert await js("cover.remove(), true", main)
        await _settle(conn, main)
        # 시간 초과와 취소는 누르지 않는다.
        assert await browser_cdp.press_picture(card, [ids[1]], timeout=0.05) == "stale"
        assert await browser_cdp.press_picture(card, [ids[1]], live=lambda: False) == "stale"
        await asyncio.sleep(1.1)
        assert await js("hits") == []
        # 문서를 다시 읽으면 같은 배치라도 발급한 문서가 아니다.
        old = (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"]
        assert await js("location.reload(), true")
        async with asyncio.timeout(5):
            while (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"] == old:
                await asyncio.sleep(0.01)
            while not await js("document.readyState === 'complete' && !!window.counts"):
                await asyncio.sleep(0.01)
        assert await js(_SETUP) and await js(f"build({json.dumps(SHUFFLED)})")
        await _settle(conn, nested)
        assert await browser_cdp.press_picture(card, [ids[1]]) == "stale"
        assert await js("hits") == []

        # 발급하지 않는 판: 모호·혼합·중복·가림·이동 링크.
        refused = {
            "nine": _cells(c10=None),
            "eleven": _cells(c9={"d": 10, "label": "*"}),
            "twelve": _cells(c9={"d": 10, "label": "*"}, c11={"d": 11, "label": "#"}),
            "last_left": _cells(c10=None, c9={"d": 6}),
            "mixed_text": _cells(c4={"text": "1"}),
            "duplicate_picture": _cells(c4={"d": 1, "label": "5"}),
            "blank_in_grid": _cells(c4={}),
            "link": _cells(c4={"d": 1, "href": "https://example.com/next"}),
        }
        for name, cells in refused.items():
            assert await js(f"build({json.dumps(cells)})")
            await _settle(conn, nested)
            assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None, name
        for name, code in {
            "same_cell": "k1.style.gridRow = '1'; k1.style.gridColumn = '1'",
            "occluded": "const c = document.createElement('div'); c.style.cssText = "
                        "'position:absolute;left:0;top:0;width:60px;height:40px;z-index:5;background:white';"
                        "document.body.append(c)",
            "outside": "pad.style.marginTop = '230px'",
            "text_keypad": "document.body.append(Object.assign(document.createElement('button'), {textContent: '7'}))",
        }.items():
            assert await js(f"build({json.dumps(SHUFFLED)}); {code}; true")
            await _settle(conn, nested)
            card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
            if name == "text_keypad":
                assert card is not None and card.picture is None and [k.digit for k in card.keys] == ["7"]
            else:
                assert card is None, name
        assert await js("hits") == []

        # 기능 키·빈 칸·이동 링크가 있어도 그림 키 열 개와 배치가 유일하면 발급한다.
        cells = _cells(c9={}, c11={"text": "삭제"}) + [{"href": "https://example.com/help", "d": 12, "label": "?"}]
        assert await js(f"build({json.dumps(cells)})")
        await _settle(conn, nested)
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None and card.picture is not None
        ids = _ids(card, cells[:12])
        assert await browser_cdp.press_picture(card, [ids[6], ids[5]]) == "entered"
        assert await js("hits") == [6, 5]

        # 그림 키 링크(href="#")의 처리기가 기본 동작을 막아도 그 키에서 클릭이 관측됐으면 전달이다.
        linked = [dict(cell, href="#") if cell else None for cell in SHUFFLED]
        assert await js(f"build({json.dumps(linked)})")
        assert await js("""
            window.dispatched = 0;
            document.addEventListener('click', () => dispatched++, {capture: true});
            window.before = [location.href, history.length];
            true
        """)
        await _settle(conn, nested)
        loader = (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"]
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None and card.picture is not None
        ids = _ids(card, linked)
        order = [4, 0, 0, 9, 2, 7]
        assert await browser_cdp.press_picture(card, [ids[d] for d in order]) == "entered"
        assert await js("hits") == order and await js("dispatched") == 6
        assert await js("location.href === before[0] && history.length === before[1] && location.hash === ''")
        assert (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"] == loader

        # 요소에 닿기 전에 클릭을 삼키면 관측이 없으므로 결과 불명이고 다시 누르지 않는다.
        assert await js("""
            hits = []; dispatched = 0;
            document.addEventListener('click', e => e.stopImmediatePropagation(), {capture: true, once: true});
            true
        """)
        assert await browser_cdp.press_picture(card, [ids[4], ids[0]]) == "unconfirmed"
        await asyncio.sleep(0.3)
        assert await js("hits") == [] and await js("dispatched") == 1
        # 첫 키는 전달되고 둘째 키에서 삼키면 한 번 누른 뒤 결과 불명이다.
        assert await js("""
            hits = []; dispatched = 0;
            k4.addEventListener('click', () => document.addEventListener('click',
                e => e.stopImmediatePropagation(), {capture: true, once: true}), {once: true});
            true
        """)
        assert await browser_cdp.press_picture(card, [ids[4], ids[0], ids[9]]) == "unconfirmed"
        await asyncio.sleep(0.3)
        assert (await js("hits"), await js("dispatched")) == ([4], 2)

    # 같은 문서(최상위)에 있는 숫자판도 같은 규칙이다. 스크롤된 화면에서도 그림을 맞게 자른다.
    assert await js(_SETUP, main)
    assert await js(f"build({json.dumps(NORMAL)}); document.body.style.height = '3000px';"
                    "pad.style.marginTop = '600px'; scrollTo(0, 500); scrollY === 500", main)
    await _settle(conn, main)
    async with _allowed(top, top):
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None and len(card.documents) == 1
        rect = await js("(() => { const r = k0.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()", main)
        clip = dict(x=rect[0], y=rect[1] + 500, width=rect[2], height=rect[3], scale=1)
        direct = (await conn.call("Page.captureScreenshot", {"format": "png", "clip": clip}, main))["data"]
        zero = _ids(card, NORMAL)[0]
        assert browser_cdp._png_rows(next(k["png"] for k in card.picture.public_keys() if k["id"] == zero))[3] \
            == browser_cdp._png_rows(direct)[3]
        ids = _ids(card, NORMAL)
        assert await browser_cdp.press_picture(card, [ids[d] for d in (0, 1, 2, 3, 4, 9)]) == "entered"
        assert await js("hits", main) == [0, 1, 2, 3, 4, 9]
        # 스크롤된 화면에서도 가림은 실제 화면 위치에서 판정한다.
        assert await js("""
            const r = k1.getBoundingClientRect(), c = document.createElement('div');
            c.style.cssText = `position:fixed;left:${r.x}px;top:${r.y}px;width:${r.width}px;height:${r.height}px;` +
                              'z-index:9;opacity:0';
            c.onclick = () => hits.push('cover');
            document.body.append(c);
            true
        """, main)
        await _settle(conn, main)
        assert await browser_cdp.press_picture(card, [ids[1]]) == "stale"
        assert await js("hits", main) == [0, 1, 2, 3, 4, 9]


def test_picture_keypad_in_isolated_browser(monkeypatch):
    _run_live(monkeypatch, _picture_scenario)


# -- 주소가 같은 채 화소만 바뀐 그림 ----------------------------------------------------------------------------------------
class _Pixels:
    """`/pad.png?d=숫자`에 숫자마다 다른 단색 PNG를 준다. `generation`이 바뀌면 같은 주소에 다른 화소를 준다."""

    def __init__(self):
        self.generation = 0
        self.requests = 0

    def png(self, digit):
        shade = (digit * 23 + self.generation * 101) % 256
        rows = [bytes((shade, 255 - shade, (shade * 7) % 256, 255)) * 72] * 48
        return browser_cdp._png_encode(72, 48, 6, rows)

    @contextmanager
    def serving(self):
        pixels = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                match = re.fullmatch(r"/pad\.png\?d=([0-9])", self.path)
                if not match:
                    self.send_error(404)
                    return
                pixels.requests += 1
                body = pixels.png(int(match.group(1)))
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        while True:
            server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            if server.server_port not in live._EXCLUDED_PORTS:
                break
            server.server_close()
        with server:
            worker = threading.Thread(target=server.serve_forever)
            worker.start()
            try:
                yield f"http://127.0.0.1:{server.server_port}"
            finally:
                server.shutdown()
                worker.join()


async def _same_url_scenario(conn, endpoint, port, pixels, images):
    origin = f"http://127.0.0.1:{port}"
    page_id = (await conn.call("Target.createTarget", {"url": origin + "/child"}))["targetId"]
    session = (await conn.call("Target.attachToTarget", {"targetId": page_id, "flatten": True}))["sessionId"]
    async with asyncio.timeout(5):
        while not await live._evaluate(conn, session, "document.readyState === 'complete' && !!window.counts"):
            await asyncio.sleep(0.05)
    binding = page_id, (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]["loaderId"]

    async def js(code, **options):
        return await live._evaluate(conn, session, code, **options)

    loaded = """new Promise(r => {
        const wait = () => [...document.images].every(i => i.complete && i.naturalWidth)
            ? requestAnimationFrame(() => requestAnimationFrame(() => r(true))) : setTimeout(wait, 10);
        wait();
    })"""
    build = f"""(cells => {{
        document.body.innerHTML = '<div id="pad" style="display:grid;grid-template-columns:repeat(3,72px);' +
                                  'grid-auto-rows:48px;gap:4px"></div>';
        window.hits = [];
        cells.forEach((cell, index) => {{
            if (!cell) return;
            const key = document.createElement('a');
            key.className = 'pad-key';
            key.style.gridRow = String(Math.floor(index / 3) + 1);
            key.style.gridColumn = String(index % 3 + 1);
            key.id = 'k' + cell.d;
            key.innerHTML = '<img src="{images}/pad.png?d=' + cell.d + '" width="72" height="48" style="display:block">';
            key.onclick = () => hits.push(cell.d);
            pad.append(key);
        }});
        return true;
    }})"""

    async with _allowed(origin, origin):
        assert await js(f"{build}({json.dumps(SHUFFLED)})")
        assert await js(loaded, awaitPromise=True)
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None and card.picture is not None
        ids = _ids(card, SHUFFLED)
        started = asyncio.get_running_loop().time()
        assert await browser_cdp.press_picture(card, [ids[d] for d in (1, 2, 3, 4, 5, 6)]) == "entered"
        elapsed = asyncio.get_running_loop().time() - started
        assert await js("hits") == [1, 2, 3, 4, 5, 6]
        print(f"six picture presses: {elapsed:.2f}s")
        assert elapsed < 5.0  # 기본 제한 8초보다 충분히 짧다

        # 발급 뒤 키 노드·주소·양식은 그대로 두고 같은 주소의 화소만 바꾼다(그림 요소를 같은 주소로 다시 불러온다).
        assert await js(f"{build}({json.dumps(SHUFFLED)})")
        assert await js(loaded, awaitPromise=True)
        card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None
        ids = _ids(card, SHUFFLED)
        before = await js("[...document.querySelectorAll('a.pad-key')].map(k => k.outerHTML).join()")
        requests = pixels.requests
        pixels.generation = 1
        assert await js("""
            window.keys = [...document.querySelectorAll('a.pad-key')];
            for (const key of keys) key.replaceChildren(key.firstChild.cloneNode());
            true
        """)
        assert await js(loaded, awaitPromise=True)
        assert pixels.requests == requests + 10, "같은 주소의 그림을 다시 받아야 한다"
        assert await js("[...document.querySelectorAll('a.pad-key')].map(k => k.outerHTML).join()") == before
        assert await js("keys.every(k => document.getElementById(k.id) === k)")
        assert await browser_cdp.press_picture(card, [ids[d] for d in (1, 2, 3, 4, 5, 6)]) == "stale"
        assert await js("hits") == []


def test_same_url_pixel_change_is_stale_in_isolated_browser(monkeypatch):
    pixels = _Pixels()
    with pixels.serving() as images:
        _run_live(monkeypatch, lambda conn, endpoint, port: _same_url_scenario(conn, endpoint, port, pixels, images))


# -- 스크롤된 화면의 글자 숫자판 -------------------------------------------------------------------------------------------
async def _scrolled_keypad_scenario(conn, endpoint, port):
    """`DOM.getNodeForLocation`은 문서 기준 좌표를 받는다. 최상위와 별도 프로세스 프레임이 각각 스크롤돼 있어도
    실제 버튼만 누르고, 실제 화면 위치를 덮으면 누르지 않는다."""
    binding, main, nested, top, child = await _open_cross_site(conn, port)
    assert await live._evaluate(conn, main, """
        document.body.style.height = '3000px';
        document.querySelector('iframe').style.marginTop = '700px';
        scrollTo(0, 600);
        scrollY === 600
    """)
    assert await live._evaluate(conn, nested, """
        document.body.innerHTML = '<div style="height:400px"></div><button id=key>7</button>' +
                                  '<div style="height:2000px"></div>';
        window.clicks = 0;
        key.onclick = () => clicks++;
        scrollTo(0, 380);
        scrollY === 380
    """)
    await _settle(conn, nested)
    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None and keypad.origin == child
    assert await browser_cdp.press_keypad(keypad, "77") == "entered"
    assert await live._evaluate(conn, nested, "clicks") == 2
    # 프레임 안에서 실제 화면 위치를 투명한 요소로 덮는다.
    assert await live._evaluate(conn, nested, """
        const r = key.getBoundingClientRect();
        window.cover = document.createElement('div');
        cover.style.cssText = `position:fixed;left:${r.x}px;top:${r.y}px;width:${r.width}px;height:${r.height}px;` +
                              'opacity:0;z-index:5';
        window.covered = 0;
        cover.onclick = () => covered++;
        document.body.append(cover);
        true
    """)
    await _settle(conn, nested)
    assert await browser_cdp.press_keypad(keypad, "7") == "stale"
    assert await live._evaluate(conn, nested, "cover.remove(), true")
    # 최상위 문서에서 프레임 위를 덮어도 누르지 않는다.
    assert await live._evaluate(conn, main, """
        window.cover = document.createElement('div');
        cover.style.cssText = 'position:fixed;inset:0;z-index:5;opacity:0';
        window.covered = 0;
        cover.onclick = () => covered++;
        document.body.append(cover);
        true
    """)
    await _settle(conn, main)
    assert await browser_cdp.press_keypad(keypad, "7") == "stale"
    assert await live._evaluate(conn, nested, "clicks + covered") == 2
    assert await live._evaluate(conn, main, "covered") == 0
    assert await live._evaluate(conn, main, "cover.remove(), true")
    await _settle(conn, main)
    assert await browser_cdp.press_keypad(keypad, "7") == "entered"
    assert await live._evaluate(conn, nested, "clicks") == 3

    # 같은 문서(최상위)에서 스크롤된 숫자판.
    assert await live._evaluate(conn, main, """
        document.body.innerHTML = '<div style="height:900px"></div><button id=one>1</button><button id=two>2</button>' +
                                  '<div style="height:2000px"></div>';
        window.sequence = '';
        document.onclick = e => { sequence += e.target.textContent };
        scrollTo(0, 850);
        scrollY === 850
    """)
    await _settle(conn, main)
    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None and keypad.origin == top
    assert await browser_cdp.press_keypad(keypad, "121") == "entered"
    assert await live._evaluate(conn, main, "sequence") == "121"


def test_keypad_on_scrolled_pages_in_isolated_browser(monkeypatch):
    _run_live(monkeypatch, _scrolled_keypad_scenario)


# -- 분리 입력칸과 가림 -------------------------------------------------------------------------------------------------
_BOXES = r"""
(count => {
  document.body.innerHTML = '<form id="code"></form><input id="plain"><input id="secret" type="password">';
  window.typed = 0;
  for (let i = 0; i < count; i++) {
    const box = document.createElement('input');
    box.maxLength = 1; box.className = 'box';
    box.addEventListener('input', () => typed++);
    code.append(box);
  }
  code.firstChild.focus();
  return document.activeElement === code.firstChild;
})
"""
_VALUES = "[...document.querySelectorAll('.box')].map(b => b.value).join('|')"
_MASKED = "[...document.querySelectorAll('.box')].map(b => getComputedStyle(b).webkitTextSecurity)"


async def _boxes_scenario(conn, endpoint, port):
    binding, main, nested, top, child = await _open_cross_site(conn, port)

    async def js(code):
        return await live._evaluate(conn, nested, code)

    async def card():
        assert await live._evaluate(conn, main, "document.activeElement.tagName") == "IFRAME"
        focus = await browser_cdp.focus_snapshot(endpoint, binding=binding)
        assert focus is not None
        return focus

    # 길이가 칸 수와 다르면 아무 칸에도 쓰지 않는다.
    for value in ("12345", "1234567", "12345😀"):
        assert await js(f"{_BOXES}(6)")
        assert await browser_cdp.insert_text(await card(), value) == "rejected"
        assert await js(_VALUES) == "|||||" and await js("typed") == 0
        assert await js(_MASKED) == ["none"] * 6

    assert await js(f"{_BOXES}(6)")
    assert await browser_cdp.insert_text(await card(), "908172") == "entered"
    assert await js(_VALUES) == "9|0|8|1|7|2" and await js("typed") == 6
    assert await js(_MASKED) == ["disc"] * 6
    assert await js("!plain.value && !secret.value")

    # 사이트가 입력마다 다음 칸으로 초점을 옮겨도 그대로 들어간다.
    assert await js(f"""{_BOXES}(4) && (() => {{
        const boxes = [...document.querySelectorAll('.box')];
        boxes.forEach((b, i) => b.addEventListener('input', () => boxes[i + 1]?.focus()));
        return true;
    }})()""")
    assert await browser_cdp.insert_text(await card(), "4321") == "entered"
    assert await js(_VALUES) == "4|3|2|1"

    # 이미 값이 있는 칸이 있으면 덮어쓰지 않는다.
    assert await js(f"{_BOXES}(4) && (document.querySelectorAll('.box')[2].value = '5', true)")
    assert await browser_cdp.insert_text(await card(), "1111") == "rejected"
    assert await js(_VALUES) == "||5|" and await js("typed") == 0

    # 가운데 칸에 초점이 있어도 같은 묶음 전체에 넣는다.
    assert await js(f"{_BOXES}(3) && (document.querySelectorAll('.box')[1].focus(), true)")
    assert await browser_cdp.insert_text(await card(), "abc") == "entered"
    assert await js(_VALUES) == "a|b|c"

    # 묶음 중간에 다른 칸이 끼면 이어진 칸만 묶는다. 다른 폼의 칸은 묶지 않는다.
    assert await js(f"""{_BOXES}(4) && (() => {{
        const boxes = document.querySelectorAll('.box');
        boxes[2].before(Object.assign(document.createElement('input'), {{id: 'gap'}}));
        const other = document.body.appendChild(document.createElement('form'));
        other.append(Object.assign(document.createElement('input'), {{maxLength: 1, className: 'outside'}}));
        boxes[0].focus();
        return true;
    }})()""")
    assert await browser_cdp.insert_text(await card(), "123") == "rejected"
    assert await browser_cdp.insert_text(await card(), "12") == "entered"
    assert await js(_VALUES) == "1|2||" and await js("!gap.value && !document.querySelector('.outside').value")

    # 칸마다 같은 검사를 한다. 두 번째 칸이 입력을 막으면 결과 불명이고 그 뒤 칸에는 쓰지 않는다.
    assert await js(f"""{_BOXES}(3) && (document.querySelectorAll('.box')[1]
        .addEventListener('beforeinput', e => e.preventDefault()), true)""")
    assert await browser_cdp.insert_text(await card(), "789") == "unconfirmed"
    assert await js(_VALUES) == "7||"
    # 첫 칸에서 초점이 옮겨지면 아무것도 쓰지 않는다.
    assert await js(f"""{_BOXES}(3) && (document.querySelectorAll('.box')[0]
        .addEventListener('beforeinput', () => plain.focus()), true)""")
    assert await browser_cdp.insert_text(await card(), "789") == "stale"
    assert await js(_VALUES) == "||"

    # maxlength=1 칸 하나는 기존과 같다(한 글자만, 넘치면 거절).
    assert await js("document.body.innerHTML = '<input id=one maxlength=1><input id=two>'; one.focus(), true")
    focus = await card()
    assert await browser_cdp.insert_text(focus, "12") == "rejected"
    assert await browser_cdp.insert_text(focus, "1") == "entered"
    assert await js("one.value === '1' && getComputedStyle(one).webkitTextSecurity === 'disc'")

    # 일반 칸·여러 줄·편집 가능 요소는 가리고, 비밀번호 칸은 그대로 둔다. 가림은 화면에 반영된다.
    for markup, masked in (("<input id=box style='font-size:24px'>", True), ("<textarea id=box></textarea>", True),
                           ("<div id=box contenteditable style='font-size:24px'></div>", True),
                           ("<input id=box type=password>", False)):
        assert await js(f"document.body.innerHTML = \"{markup}\"; box.focus(); document.activeElement === box")
        assert await browser_cdp.insert_text(await card(), "W8W8W8") == "entered"
        assert await js("box.style.webkitTextSecurity") == ("disc" if masked else "")
        # 비밀번호 칸은 브라우저 기본 양식으로 이미 가려져 있고 HEJO는 인라인 양식을 건드리지 않는다.
        assert await js("getComputedStyle(box).webkitTextSecurity") == "disc"

    async def shot():
        box = await js("(() => { const r = box.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()")
        frame = await live._evaluate(conn, main, """(() => { const f = document.querySelector('iframe'),
            r = f.getBoundingClientRect(), s = getComputedStyle(f);
            return [r.x + parseFloat(s.borderLeftWidth), r.y + parseFloat(s.borderTopWidth)]; })()""")
        clip = dict(x=frame[0] + box[0], y=frame[1] + box[1], width=box[2], height=box[3], scale=1)
        return (await conn.call("Page.captureScreenshot", {"format": "png", "clip": clip}, main))["data"]

    assert await js("document.body.innerHTML = \"<input id=box style='font-size:24px'>\"; box.focus(), true")
    assert await browser_cdp.insert_text(await card(), "W8W8W8") == "entered"
    assert await js("box.blur(), true")
    masked = await shot()
    assert await js("box.style.webkitTextSecurity = 'none', true")
    assert await shot() != masked


def test_segmented_boxes_and_masking_in_isolated_browser(monkeypatch):
    _run_live(monkeypatch, _boxes_scenario)


# -- 찍힌 문서와 함께 읽는 화면 ------------------------------------------------------------------------------------------
async def _capture_scenario(conn, endpoint, port):
    from unittest.mock import patch

    page_id = (await conn.call("Target.createTarget", {"url": f"http://127.0.0.1:{port}/child"}))["targetId"]
    session = (await conn.call("Target.attachToTarget", {"targetId": page_id, "flatten": True}))["sessionId"]
    async with asyncio.timeout(5):
        while not await live._evaluate(conn, session, "document.readyState === 'complete' && !!window.counts"):
            await asyncio.sleep(0.05)
    loader = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]["loaderId"]
    with patch.object(browser_cdp, "cdp_url_for", lambda profile: endpoint):
        captured = await browser_cdp.capture_profile_document("atlas")
        assert captured is not None
        jpeg, document = captured
        assert jpeg.startswith(b"\xff\xd8\xff") and document == (endpoint, page_id, loader)
        assert await browser_cdp.capture_profile("atlas") is not None

        # 스크린샷 도중 문서가 바뀌면 그림을 주지 않는다.
        original = browser_cdp._shoot

        async def navigate_while_shooting(conn_):
            frame = await original(conn_)
            await live._evaluate(conn, session, "location.reload(), true")
            async with asyncio.timeout(5):
                while (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]["loaderId"] == loader:
                    await asyncio.sleep(0.01)
            return frame

        with patch.object(browser_cdp, "_shoot", navigate_while_shooting):
            assert await browser_cdp.capture_profile_document("atlas") is None
    with patch.object(browser_cdp, "cdp_url_for", lambda profile: None):
        assert await browser_cdp.capture_profile_document("atlas") is None


def test_capture_profile_document_in_isolated_browser(monkeypatch):
    _run_live(monkeypatch, _capture_scenario)
