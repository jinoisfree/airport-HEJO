"""사용자가 부탁한 결과 사진과 카드 입력 허용 화면(`head.result_photo`).

앞부분은 대역으로 순서·거절 문장·보관 한도를 보고, `test_browser_*`는 HEJO_TEST_BROWSER에 명시한 시험용 Chromium의 임시 프로필과
로컬 페이지로만 본다(임의 포트. 운영 포트는 쓰지 않는다).
"""

import asyncio
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from http.server import BaseHTTPRequestHandler

import pytest

import test_auth_watch_browser as chromium
from hejo_app.head import browser_cdp, result_photo
from hejo_app.head.result_photo import ResultPhotos, capture_origin
from hejo_app.head.secure_input import SecureInputs

URL = "http://127.0.0.1:9"
TAB, DOC = "A" * 32, "B" * 32
LINE = f"HEJO_TAB {TAB} {DOC}"
JPEG = b"\xff\xd8\xffphoto\xff\xd9"


# -- 대역 --------------------------------------------------------------------------------------------------------
class Screens:
    def __init__(self):
        self.ticket, self.allowed, self.calls = 7, True, []

    async def screen_ticket(self, url):
        self.calls.append(("ticket", url))
        return self.ticket

    def result_allowed(self, ticket, document, opened_at):
        self.calls.append(("allowed", ticket, document, opened_at))
        return self.allowed


@pytest.fixture
def screens(monkeypatch):
    screens = Screens()

    async def photograph(url, binding):
        screens.calls.append(("photo", url, binding))
        return JPEG, 12.5

    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: URL if profile == "head" else None)
    monkeypatch.setattr(result_photo, "_photograph", photograph)
    return screens


def test_take_keeps_one_photo_per_delivery_and_rechecks_without_the_open_time(screens):
    photos = ResultPhotos(screens)
    assert photos.take("head", "d1", LINE) is None
    document = (URL, TAB, DOC)
    assert screens.calls == [("ticket", URL), ("photo", URL, (TAB, DOC)), ("allowed", 7, document, 12.5)]
    assert photos.take("head", "d1", LINE + "\n") is None  # 다시 찍으면 바꾼다
    screens.calls.clear()
    jpeg, check = photos.pop("d1")
    assert jpeg == JPEG and check() is True and screens.calls == [("allowed", 7, document, None)]
    screens.allowed = False
    assert check() is False
    assert photos.pop("d1") is None and photos.pop("d2") is None


@pytest.mark.parametrize("tab", [
    None, 7, "", TAB, f"{TAB} {DOC}", f" {LINE}", f"{LINE} ", f"{LINE}\n\n", f"{LINE}\nHEJO_TAB {TAB} {DOC}",
    f"HEJO_TAB  {TAB} {DOC}", f"hejo_tab {TAB} {DOC}", f"HEJO_TAB {TAB[1:]} {DOC}", f"HEJO_TAB {TAB} {'G' * 32}",
    f"HEJO_TAB {TAB}\t{DOC}",
])
def test_take_needs_the_exact_tab_line(screens, tab):
    photos = ResultPhotos(screens)
    assert photos.take("head", "d1", tab) == result_photo.BAD_TAB
    assert not screens.calls and photos.pop("d1") is None


def test_every_refusal_keeps_the_earlier_photo(screens, monkeypatch):
    photos = ResultPhotos(screens)
    assert photos.take("head", "d1", LINE) is None

    def refused(expected, **changes):
        with monkeypatch.context() as patch:
            for name, value in changes.items():
                target = screens if hasattr(screens, name) else result_photo
                patch.setattr(target, name, value)
            assert photos.take("head", "d1", LINE) == expected

    async def broken(url, binding):
        raise ValueError("https://example.com/secret")

    async def slow(url, binding):
        await asyncio.sleep(30)

    async def sensitive(url, binding):
        raise result_photo._Rejected(result_photo.SENSITIVE)

    refused(result_photo.WAITING, ticket=None)
    refused(result_photo.PROTECTED, allowed=False)
    refused(result_photo.SENSITIVE, _photograph=sensitive)
    refused(result_photo.UNAVAILABLE, _photograph=broken)
    started = time.monotonic()
    refused(result_photo.SLOW, _photograph=slow, TIMEOUT=0.1)
    assert time.monotonic() - started < 5
    assert photos.take("other", "d1", LINE) == result_photo.UNAVAILABLE  # 브라우저 설정이 없는 프로필
    assert photos.pop("d1")[0] == JPEG


def test_refusals_are_one_korean_sentence_and_never_suggest_a_reload():
    texts = [result_photo.UNAVAILABLE, result_photo.BAD_TAB, result_photo.MOVED, result_photo.WAITING,
             result_photo.SENSITIVE, result_photo.UNCHECKED, result_photo.PROTECTED, result_photo.SLOW]
    assert len(set(texts)) == len(texts)
    for text in texts:
        assert text.endswith("다.") and text.count(".") == 1 and len(text) <= 80
        assert not any(word in text for word in ("새로고침", "새로 고침", "다시", "제출", "http"))


def test_unclaimed_photos_and_requests_are_bounded_across_threads(screens):
    photos = ResultPhotos(screens)
    with ThreadPoolExecutor(8) as pool:
        assert set(pool.map(lambda i: photos.take("head", f"d{i}", LINE), range(40))) == {None}
        list(pool.map(photos.request, [f"r{i}" for i in range(200)]))
    assert len(photos._photos) == result_photo.MAX_PHOTOS and len(photos._requests) == result_photo.MAX_REQUESTS
    photos.request("last")
    assert photos.requested("last") is True and photos.requested("last") is False
    assert photos.requested("never") is False


@pytest.mark.parametrize("pages, attached, origin, chosen", [
    (["https://a.example.com/x"], [], None, 0),
    (["https://a.example.com/x", "https://b.example.com/"], [], None, None),
    (["https://a.example.com/x", "https://b.example.com/"], [1], None, 1),
    (["https://a.example.com/x", "https://b.example.com/"], [0, 1], None, None),
    (["about:blank", "https://a.example.com/x", "chrome://settings"], [], None, 1),
    ([], [], None, None),
    (["https://a.example.com/x", "https://b.example.com/"], [0], "https://b.example.com", 1),
    (["https://b.example.com/1", "https://b.example.com/2"], [], "https://b.example.com", None),
    (["https://b.example.com/1", "https://b.example.com/2"], [1], "https://b.example.com", 1),
    (["https://b.example.com/1", "https://b.example.com/2"], [0, 1], "https://b.example.com", None),
    (["http://b.example.com/", "https://b.example.com:8443/", "https://b.example.com.evil.example/",
      "https://sub.b.example.com/", "https://evil.example/https://b.example.com"], [], "https://b.example.com", None),
])
def test_only_a_single_certain_tab_is_chosen(monkeypatch, pages, attached, origin, chosen):
    async def listed(host, port, secure, path):
        return [{"id": f"P{i}", "type": "page", "url": url} for i, url in enumerate(pages)]

    async def attachments(host, port, secure):
        return frozenset(f"P{i}" for i in attached)

    monkeypatch.setattr(result_photo, "_get_json", listed)
    monkeypatch.setattr(result_photo, "_attached_pages", attachments)
    assert asyncio.run(result_photo._one_page(URL, origin)) == (None if chosen is None else f"P{chosen}")


# -- 실제 Chromium --------------------------------------------------------------------------------------------------
PAGES: dict[str, str] = {}


class _Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        name = self.path.split("?", 1)[0]
        body = PAGES.get(name, "<p>빈 화면</p>").replace("{other}", f"http://localhost:{self.server.server_port}")
        data = ("<!doctype html><meta charset=utf-8>" + body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        if name.startswith("/sandboxed"):
            self.send_header("Content-Security-Policy", "sandbox allow-scripts")
        if name == "/denied":
            self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except OSError:
            pass


class Shop:
    """시험 브라우저 하나와 실제 보호 저장소."""

    def __init__(self, conn, endpoint, top):
        self.conn, self.endpoint, self.top = conn, endpoint, top
        self.store = SecureInputs()
        self.photos = ResultPhotos(self.store)

    async def open(self, body, *, name="/page"):
        PAGES[name] = body
        return await chromium._open_tab(self.conn, self.top + name, size=(800, 600))

    async def take(self, tab, delivery="d"):
        line = "HEJO_TAB {} {}".format(*await tab.binding())
        return await asyncio.to_thread(self.photos.take, "head", delivery, line)

    async def close(self, tab):
        await self.conn.call("Target.closeTarget", {"targetId": tab.id})

    async def verdict(self, body):
        tab = await self.open(body)
        result = await self.take(tab)
        photo = self.photos.pop("d")
        assert (photo is not None) == (result is None)
        if photo is not None:
            assert photo[0].startswith(b"\xff\xd8\xff") and photo[1]() is True
        await self.close(tab)
        return result


def browser_test(work):
    def test(monkeypatch):
        async def run():
            async with chromium._session() as opened:
                shop = Shop(*opened)
                monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: shop.endpoint)
                await work(shop, monkeypatch)

        monkeypatch.setattr(chromium, "_Page", _Page)
        PAGES.clear()
        asyncio.run(asyncio.wait_for(run(), timeout=240))

    test.__name__, test.__doc__ = work.__name__, work.__doc__
    return test


KEYS = "".join(f"<button style='width:60px;height:40px'>{d}</button>" + ("<br>" if d in "369" else "") for d in "1234567890")
SENSITIVE = {
    "비밀번호": "<input type=password>",
    "읽기 전용 비밀번호": "<input type=password readonly value=x>",
    "글자를 가린 칸": "<input style='-webkit-text-security:disc'>",
    "아이디 이름표": "<label>아이디 <input></label>",
    "아이디 표": "<table><tr><th>아이디</th><td><input></td></tr></table>",
    "아이디 속성": "<input name=mb_id>",
    "아이디 id": "<input id=id>",
    "userName": "<input name=userName>",
    "autocomplete username": "<input type=email autocomplete='section-a username'>",
    "로그인 폼의 이메일": "<form><h2>로그인</h2><input type=email placeholder=이메일><button>계속</button></form>",
    "폼 없는 로그인의 휴대폰": "<div><div><input placeholder='휴대폰 번호'></div><button>로그인</button></div>",
    "영어 로그인": "<form action=/session/sign-in><input placeholder=Email><button>Next</button></form>",
    "카드 자동 완성": "<input autocomplete=cc-number>",
    "유효기간 고르기": "<select autocomplete='billing cc-exp-month'><option>01</select>",
    "카드번호 안내": "<input placeholder='카드 번호'>",
    "cardNo1": "<input name=cardNo1>",
    "영어 카드": "<label for=a>Card number</label><p>..</p><input id=a>",
    "CVC": "<input aria-label=CVC>",
    "MM/YY": "<input placeholder='MM / YY'>",
    "네 자리 넷": "<input maxlength=4>" * 4,
    "인증번호": "<input placeholder='인증번호 6자리'>",
    "일회용 코드": "<input autocomplete=one-time-code>",
    "OTP 이름": "<input name=otpCode type=tel>",
    "보안코드 이름표": "<span id=l>Verification code</span><input aria-labelledby=l>",
    "한 글자 여섯": "<input maxlength=1 style='width:30px'>" * 6,
    "투명 인증번호": "<div style='position:relative;width:200px;height:40px'>1 2 3"
                "<input name=otp style='position:absolute;inset:0;opacity:0'></div>",
    "화면 밖 인증번호": "<input name=otp style='position:absolute;left:-9999px' autofocus><b>1</b><b>2</b>",
    "아주 작은 인증번호": "<input name=otp style='width:1px;height:1px;padding:0;border:0' autofocus>",
    "편집 상자": "<div contenteditable aria-label=비밀번호>x</div>",
    "shadow": "<div id=h></div><script>h.attachShadow({mode:'open'}).innerHTML='<p><input type=password>'</script>",
    "겹친 shadow": "<div id=h></div><script>let r=h.attachShadow({mode:'open'});r.innerHTML='<div></div>';"
                 "r.firstChild.attachShadow({mode:'open'}).innerHTML='<input name=otp>'</script>",
    "닫힌 shadow": "<div id=h></div><script>h.attachShadow({mode:'closed'}).innerHTML='<input name=cardNumber>'</script>",
    "slot": "<div id=h><input type=password></div><script>h.attachShadow({mode:'closed'}).innerHTML='<slot></slot>'</script>",
    "숫자판": KEYS,
    "섞인 숫자판": "".join(f"<div style='cursor:pointer;width:80px'>{d}</div>" for d in "5820714936"),
    "이름표 숫자판": "".join(f"<a href=# aria-label='숫자 {d}'><img width=20 height=20></a>" for d in "5820714936"),
    "그림 숫자판": "<style>a{display:inline-block;width:40px;height:40px;background:red}</style>"
              + "<a class=pad-key></a>" * 10,
    "캔버스 숫자판": "<canvas id=securityKeypad width=200 height=200></canvas>",
    "숫자판과 쪽 번호": KEYS + "<p>" + "".join(f"<a href=#>{d} </a>" for d in range(1, 11)) + "</p>",
    "같은 프로세스 iframe": "<iframe srcdoc='<input type=password>'></iframe>",
    "겹친 iframe": "<iframe srcdoc=\"<iframe srcdoc='<input name=cvc>'></iframe>\"></iframe>",
    "다른 출처 iframe": "<iframe src={other}/card></iframe>",
    "다른 출처 안의 닫힌 shadow": "<iframe src={other}/shadow></iframe>",
    "다른 출처 안의 다른 출처": "<iframe src={other}/nest></iframe>",
    "스크립트를 막은 iframe": "<iframe sandbox src=/card></iframe>",
    "object": "<object type=text/html data=/card width=300 height=100></object>",
    "돌린 iframe": "<iframe src={other}/card style='transform:rotate(180deg)'></iframe>",
    "모달": "<div style='overflow:hidden;height:0'><dialog id=d><input type=password></dialog></div><script>d.showModal()</script>",
    "고정 위치": "<div style='overflow:hidden;height:0'><div style='position:fixed;top:0'><input type=password></div></div>",
    "덮은 절대 위치": "<div style='overflow:hidden;height:0'><div style='position:absolute;top:9px'><input type=password></div></div>",
    "display:contents": "<div style='display:contents;overflow:hidden'><input type=password></div>",
    "검색칸으로 꾸민 카드": "<input type=search placeholder='카드번호'>",
    "떠 있는 이름표": "<div><input placeholder=' '><span>비밀번호</span></div>",
    "이름 없는 여섯 자리": "<p>문자로 받은 숫자를 넣으세요</p><input inputmode=numeric maxlength=6>",
    "이메일부터 받는 로그인": "<div><h1>Welcome</h1><input type=email placeholder=Email><button>Continue</button></div>",
    "거의 투명": "<div style='opacity:0.01'><input type=password></div>",
    "투명한 iframe": "<iframe src={other}/card style='opacity:0'></iframe>",
    "blob iframe": "<iframe id=b></iframe><script>b.src=URL.createObjectURL(new Blob(['<input type=password>'],{type:'text/html'}))</script>",
    "data iframe": "<iframe src='data:text/html,<input type=password>'></iframe>",
    "frameset": "<script>document.open();document.write('<frameset cols=*><frame src={other}/card></frameset>');document.close()</script>",
    "popover": "<div style='height:0;overflow:hidden'><div popover id=p style='position:absolute'><input type=password></div></div>"
               "<script>p.showPopover()</script>",
    "foreignObject": "<svg width=300 height=99><foreignObject width=300 height=99><input type=password /></foreignObject></svg>",
    "확대한 iframe": "<div style='zoom:2'><iframe src={other}/card></iframe></div>",
    "일부만 보임":"<input type=password style='position:absolute;top:590px;height:40px'>",
}
ALONE = {"화면 밖 인증번호", "일부만 보임", "frameset"}   # 완료 화면의 글자와 함께 둘 수 없는 것
RESULT = """<header><form><input type=search name=q placeholder='상품 검색'><button>검색</button></form>
  <button>로그인</button><a href=#>로그인</a></header>
  <h1>결제 완료</h1><p>주문번호 20261224-0000123</p><p>결제 금액 12,900원</p><p>신용카드 ****1234 승인번호 12345678</p>
  <p>비밀번호와 카드번호, 인증번호는 다른 사람에게 알려 주지 마세요.</p>"""
CLEAR = {
    "주문 완료": RESULT,
    "구독칸": "<form><input type=email name=email placeholder='이메일을 입력하세요'><button>구독</button></form>" + RESULT,
    "가린 카드번호 칸": "<label>카드번호 <input readonly value='****-****-****-1234'></label>",
    "남길 말과 수량": "<label>배송 메모 <textarea></textarea></label><input type=number name=qty value=1><select><option>1</select>",
    "전화번호 세 칸": "<input maxlength=3><input maxlength=4><input maxlength=4>",
    "저장 선택": "<label><input type=checkbox> 비밀번호 표시</label><label><input type=radio> 카드번호</label>",
    "숨은 칸": "<input type=hidden name=password><input type=password hidden><input type=password style='visibility:hidden'>"
            "<div style='display:none'><input name=otp></div>",
    "투명해서 누를 수 없음": "<div style='opacity:0;pointer-events:none'><input type=password></div>",
    "접힌 서랍": "<div style='height:0;overflow:hidden'><input type=password></div>",
    "화면 밖": "<input type=password style='position:absolute;left:-9999px'><div style='height:2000px'></div><input type=password>",
    "넘겨 보는 칸": "<div style='width:200px;overflow:hidden;white-space:nowrap'><span style='display:inline-block;width:300px'>완료"
              "</span><input type=password></div>",
    "점수 고르기": "".join(f"<button>{d}</button>" for d in range(11)),
    "달력": "<table>" + "".join(f"<td><button>{d}</button></td>" + ("<tr>" if d % 7 == 0 else "") for d in range(1, 32)) + "</table>",
    "숨은 iframe": "<iframe style='display:none' srcdoc='<input type=password>'></iframe><iframe src={other}/card width=0 height=0></iframe>",
    "iframe 안의 아래쪽": "<iframe style='width:300px;height:80px' srcdoc=\"<div style='height:900px'></div><input type=password>\"></iframe>",
    "긴 iframe의 화면 밖": "<iframe style='width:300px;height:3000px' src={other}/below></iframe>",
    "안전한 iframe": "<iframe src={other}/fine></iframe><iframe src=/fine sandbox></iframe><iframe></iframe>",
    "막힌 iframe": "<iframe src={other}/denied></iframe>",
    "글자뿐인 iframe": "<iframe srcdoc='<p>카드번호 비밀번호</p>'></iframe>",
    "문의와 쿠폰": "<form><label>이름<input name=name></label><label>이메일<input type=email></label><textarea></textarea>"
              "<button>보내기</button></form><label>쿠폰 번호 <input></label><p>유효기간 2026-12-31</p>",
    "주문 조회와 우편번호": "<form><input name=orderNo placeholder=주문번호><button>조회</button></form><label>우편번호 <input maxlength=5></label>",
    "그림 object":"<object type=image/png data=/x.png width=40 height=40></object>",
}
FRAMES = {
    "/card": "<label>Card number <input></label>",
    "/shadow": "<div id=h></div><script>h.attachShadow({mode:'closed'}).innerHTML='<input type=password>'</script>",
    "/nest": "<iframe src=http://127.0.0.1:{port}/card></iframe>",
    "/below": "<div style='height:2500px'></div><input type=password>",
    "/fine": "<p>주문 완료</p>",
}


def _frames(shop):
    port = shop.top.rsplit(":", 1)[1]
    PAGES.update({name: body.replace("{port}", port) for name, body in FRAMES.items()})


@browser_test
async def test_browser_refuses_every_visible_sensitive_field(shop, monkeypatch):
    """로그인·카드·인증번호·숫자판을 하위 프레임과 shadow root까지 찾는다."""
    _frames(shop)
    wrong = {name: got for name, body in SENSITIVE.items()
             if (got := await shop.verdict(body if name in ALONE else RESULT + body)) != result_photo.SENSITIVE}
    assert wrong == {}


@browser_test
async def test_browser_takes_finished_screens(shop, monkeypatch):
    """완료 화면의 글자, 검색창, 구독칸, 보이지 않는 칸 때문에 거절하지 않는다."""
    _frames(shop)
    wrong = {name: got for name, body in CLEAR.items() if (got := await shop.verdict(body)) is not None}
    assert wrong == {}


@browser_test
async def test_browser_scan_ignores_page_tricks_and_changes_nothing(shop, monkeypatch):
    """페이지가 함수를 바꾸거나 이름으로 속성을 가려도 결과가 같고, 페이지는 그대로다."""
    tab = await shop.open("""
        <form id=f><input name=parentElement><input name=matches><input name=getAttribute><input name=innerText>
        <input name=childNodes><p><input type=password id=secret></p></form>
        <img name=body><img name=host><form name=querySelectorAll></form><form name=activeElement></form>
        <script>
          for (const proto of [Document, Element, ShadowRoot]) {
            proto.prototype.querySelectorAll = () => [];
          }
          Element.prototype.checkVisibility = () => false;
          Element.prototype.getBoundingClientRect = () => new DOMRect();
          Element.prototype.getAttribute = () => null;
          window.getComputedStyle = () => ({display: 'none'});
          Object.defineProperty(Performance.prototype, 'timeOrigin', {get: () => Date.now() + 1e9});
          Object.defineProperty(document, 'defaultView', {get: () => null});
          window.changes = 0;
          new MutationObserver(list => changes += list.length)
            .observe(document, {subtree: true, childList: true, attributes: true, characterData: true});
          for (const kind of ['focus', 'blur', 'scroll', 'input', 'click', 'mousemove', 'resize'])
            addEventListener(kind, () => changes++, true);
        </script>""")
    globals_before = await tab.eval("Object.getOwnPropertyNames(window).sort().join()")
    assert await shop.take(tab) == result_photo.SENSITIVE
    await tab.eval("secret.remove()")
    before = await tab.eval("changes")
    assert await shop.take(tab) is None
    assert await tab.eval("changes") == before
    assert await tab.eval("Object.getOwnPropertyNames(window).sort().join()") == globals_before
    # 여는 시각을 속여도 조작한 뒤의 문서로 보이지 않는다.
    shop.store.manual_touched((shop.endpoint, tab.id), True)
    shop.store.manual_touched((shop.endpoint, tab.id), False)
    assert await shop.take(tab) == result_photo.PROTECTED


@browser_test
async def test_browser_protects_manual_card_and_startup_documents(shop, monkeypatch):
    """조작 중·조작 전에 열린 문서, 카드가 떴던 문서, 서버 시작 전 문서는 찍지 않고 그 뒤 새로 열린 문서는 찍는다."""
    async def reload(tab):
        old = await tab.loader()
        await tab.eval("setTimeout(() => location.assign(location.pathname + '?' + Math.random()), 0), true")
        await tab.ready(old)

    tab = await shop.open(RESULT)
    target = (shop.endpoint.replace("127.0.0.1", "localhost"), tab.id)
    assert await shop.take(tab) is None
    shop.store.manual_touched(target, True)
    assert await shop.take(tab) == result_photo.PROTECTED
    await reload(tab)
    assert await shop.take(tab) == result_photo.PROTECTED  # 조작 중에 열렸다
    shop.store.manual_touched(target, False)
    assert await shop.take(tab) == result_photo.PROTECTED
    await tab.eval("history.pushState(0, '', '/done'), document.body.append('완료'), true")
    assert await shop.take(tab) == result_photo.PROTECTED  # 문서가 그대로다
    # 거절된 뒤에도 앞서 찍은 사진은 남는다.
    assert shop.photos.pop("d") is not None
    await reload(tab)
    assert await shop.take(tab) is None
    jpeg, check = shop.photos.pop("d")
    shop.store.manual_touched(target, True)  # 촬영 뒤의 조작은 정상 사진을 버리지 않는다
    assert check() is True
    shop.store.manual_touched(target, False)
    await reload(tab)

    class Screen:
        capture = staticmethod(lambda: {})
        close = staticmethod(lambda: None)

    for mode in ("screen", "text"):
        focus = Screen() if mode == "screen" else browser_cdp.Focus(shop.endpoint, tab.id, "", "https://example.com")
        card = shop.store.create(profile="head", session="s", topic_id="t", mode=mode, label="x", focus=focus,
                                 live=lambda: True, document=(shop.endpoint, *await tab.binding()))
        assert check() is False
        assert await shop.take(tab) == result_photo.WAITING
        if mode == "screen":
            await reload(tab)  # 도움 화면 중에 열린 문서
        shop.store.cancel(card.id)
        assert await shop.take(tab) == result_photo.PROTECTED
        await reload(tab)
        assert await shop.take(tab) is None

    # 서버를 다시 시작하면 열려 있던 문서는 막고, 그 뒤 열린 문서는 처음부터 찍는다.
    shop.store = SecureInputs()
    shop.photos = ResultPhotos(shop.store)
    assert await shop.take(tab) == result_photo.PROTECTED
    await reload(tab)
    assert await shop.take(tab) is None


@browser_test
async def test_browser_refuses_changes_around_the_shot(shop, monkeypatch):
    """촬영 도중 이동하거나 칸이 나타나면, 또 지정한 문서가 아니면 찍지 않는다."""
    _frames(shop)
    shoot = result_photo._shoot
    tab = await shop.open(RESULT)
    first = await tab.binding()

    loop = asyncio.get_running_loop()

    async def after(expression, wait=None):
        async def change():
            await tab.eval(expression)
            if wait:
                await tab.ready(wait)

        async def work(conn):
            jpeg = await shoot(conn)
            # 촬영은 도구 스레드의 루프에서 돌고 시험 쪽 연결은 이 시험의 루프에 묶여 있다.
            await asyncio.wrap_future(asyncio.run_coroutine_threadsafe(change(), loop))
            return jpeg

        monkeypatch.setattr(result_photo, "_shoot", work)
        result = await shop.take(tab)
        monkeypatch.setattr(result_photo, "_shoot", shoot)
        assert shop.photos.pop("d") is None
        return result

    assert await after("setTimeout(() => location.assign('/fine'), 0), true", first[1]) == result_photo.MOVED
    for line in (f"HEJO_TAB {first[0]} {first[1]}", f"HEJO_TAB {'0' * 32} {await tab.loader()}"):
        assert await asyncio.to_thread(shop.photos.take, "head", "d", line) == result_photo.MOVED
    assert await after("document.body.insertAdjacentHTML('beforeend', '<input type=password>'), true") == result_photo.SENSITIVE
    await tab.eval("document.querySelector('input').remove(), true")
    assert await after("document.body.insertAdjacentHTML('beforeend', '<iframe srcdoc=\"<input name=cvc>\"></iframe>'),"
                       "new Promise(r => document.querySelector('iframe').onload = () => r(true))") == result_photo.SENSITIVE
    await tab.eval("document.querySelector('iframe').remove(), true")
    assert await shop.take(tab) is None

    # 확인하지 못한 보이는 프레임이 있으면 거절하고, 보이지 않으면 찍는다.
    subtree = result_photo._subtree

    async def unknown(*args):
        raise browser_cdp._Refused("test")

    monkeypatch.setattr(result_photo, "_subtree", unknown)
    await tab.eval("document.body.insertAdjacentHTML('beforeend', '<iframe></iframe>'), true")
    assert await shop.take(tab) == result_photo.UNCHECKED
    await tab.eval("document.querySelector('iframe').hidden = true")
    assert await shop.take(tab) is None
    monkeypatch.setattr(result_photo, "_subtree", subtree)

    # 응답하지 않는 페이지는 정한 시간 안에 끝낸다.
    monkeypatch.setattr(result_photo, "TIMEOUT", 1)
    line = "HEJO_TAB {} {}".format(*await tab.binding())
    await tab.eval("setTimeout(() => { const end = Date.now() + 8000; while (Date.now() < end); }, 0), true")
    started = time.monotonic()
    assert await asyncio.to_thread(shop.photos.take, "head", "d", line) == result_photo.SLOW
    assert time.monotonic() - started < 6


@browser_test
async def test_browser_captures_only_the_certain_tab(shop, monkeypatch):
    """탭 지정이 없는 사진과 카드 입력 허용 화면은 탭이 하나로 확정될 때만 찍는다."""
    other = shop.top.replace("127.0.0.1", "localhost")
    first = await shop.open(RESULT, name="/first")

    async def detach(tab):
        await shop.conn.call("Target.detachFromTarget", {"sessionId": tab.session})

    jpeg, check = await shop.photos.capture_only_tab("head")
    assert jpeg.startswith(b"\xff\xd8\xff") and check() is True
    assert (await capture_origin("head", shop.top)).startswith(b"\xff\xd8\xff")
    assert await capture_origin("head", other) is None  # 출처가 다른 탭뿐이다

    PAGES["/card"] = "<input autocomplete=cc-number>"
    second = await chromium._open_tab(shop.conn, other + "/card")
    assert await shop.photos.capture_only_tab("head") is None  # 둘 다 붙어 있다
    assert (await capture_origin("head", other)).startswith(b"\xff\xd8\xff")  # 카드 칸이 있어도 허용 화면은 찍는다
    await detach(second)
    assert await shop.photos.capture_only_tab("head") is not None
    await detach(first)
    assert await shop.photos.capture_only_tab("head") is None  # 아무것도 붙어 있지 않고 둘이다

    third = await chromium._open_tab(shop.conn, other + "/fine")
    assert (await capture_origin("head", other)).startswith(b"\xff\xd8\xff")  # 같은 출처 둘 가운데 하나만 붙어 있다
    await detach(third)
    assert await capture_origin("head", other) is None
    await shop.close(first), await shop.close(third)
    assert await shop.photos.capture_only_tab("head") is None  # 하나뿐이지만 카드 칸이 보인다
    await shop.close(second)

    # 주소가 같아도 출처가 없어진 문서, 촬영 도중 다른 출처로 간 문서는 찍지 않는다.
    sandboxed = await shop.open("<p>x</p>", name="/sandboxed")
    assert await capture_origin("head", shop.top) is None
    await shop.close(sandboxed)
    tab = await shop.open(RESULT)
    shoot = result_photo._shoot

    async def moving(conn):
        jpeg, old = await shoot(conn), await tab.loader()
        await tab.eval(f"setTimeout(() => location.assign('{other}/fine'), 0), true")
        await tab.ready(old)
        return jpeg

    monkeypatch.setattr(result_photo, "_shoot", moving)
    assert await capture_origin("head", shop.top) is None


@browser_test
async def test_browser_take_works_from_plain_threads_at_once(shop, monkeypatch):
    """이벤트 루프가 없는 도구 스레드 여럿이 같은 저장소로 동시에 찍는다."""
    tabs = [await shop.open(RESULT) for _ in range(2)]
    lines = ["HEJO_TAB {} {}".format(*await tab.binding()) for tab in tabs]
    results = {}
    workers = [threading.Thread(target=lambda i=i: results.update({i: shop.photos.take("head", f"d{i}", lines[i])}))
               for i in range(2)]
    for worker in workers:
        worker.start()
    for worker in workers:
        await asyncio.to_thread(worker.join, 30)
    assert results == {0: None, 1: None}
    assert shop.photos.pop("d0") and shop.photos.pop("d1")
