"""로컬 시험 페이지와 전용 Chromium 파이프로 실제 화면과 전송 여부를 확인한다."""

import base64
import os
import struct
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from hejo_app.head import secure_screen
from hejo_app.head.secure_browser_broker import SecureBrowserBroker
from hejo_app.head.secure_browser_runtime import SecureBrowserRuntime
from hejo_app.head.secure_screen_protocol import ScreenStale, ScreenUnconfirmed


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        if self.path == "/done":
            self.wfile.write(b"<!doctype html><body>Finished</body>")
            return
        if self.path == "/child":
            self.wfile.write(b"""<body style="margin:0"><input style="width:100px;height:80px"
                oninput="parent.postMessage(event.data.length,'*')">""")
            return
        self.wfile.write(b"""<!doctype html><style>
            body {margin:0} iframe {border:0;display:block;width:200px;height:100px}
            input {width:180px;height:40px}
        </style>
        <script>var hits=0;</script>
        <iframe srcdoc="<body style='margin:0'><canvas width=200 height=100
            onclick='if(event.isTrusted)parent.hits++' style='background:red'></canvas>"></iframe>
        <input id=field>""")


@pytest.fixture
def page(request):
    executable = os.environ.get("HEJO_TEST_BROWSER")
    if not executable:
        pytest.skip("시험용 Chromium 미지정. 실제 화면 시험 미실행")
    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
        origin = f"http://127.0.0.1:{server.server_port}"
        worker = threading.Thread(target=server.serve_forever, args=(0.05,))
        browser = SecureBrowserRuntime(executable)
        worker.start()
        try:
            broker = SecureBrowserBroker(browser, test_origin=origin)
            ai = broker.connect_ai()
            target = ai.open(origin + "/login")
            session = browser.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]

            def evaluate(expression):
                return browser.call("Runtime.evaluate", {
                    "expression": expression, "returnByValue": True,
                }, session)["result"].get("value")

            until = time.monotonic() + 5
            while not evaluate("document.readyState==='complete' && !!document.getElementById('field')"):
                assert time.monotonic() < until
                time.sleep(0.01)
            revoked = threading.Event()
            approved = getattr(request, "param", origin)
            screen = secure_screen.SecureScreen(broker, ai.binding(target), lambda: not revoked.is_set(),
                                                approved_origin=approved)
            assert screen.origin == approved
            yield screen, evaluate, broker, revoked
        finally:
            browser.close()
            server.shutdown()
            worker.join()


def click(frame, y=50):
    return {"frame_id": frame["frame_id"], "x": 50 / frame["width"], "y": y / frame["height"]}


def test_pixels_trusted_iframe_canvas_click_and_text(page):
    screen, evaluate, broker, _ = page
    frame = screen.capture()
    assert frame["origin"] == evaluate("location.origin")
    assert struct.unpack_from(">II", base64.b64decode(frame["png"]), 16) == (frame["width"], frame["height"])
    screen.apply(click(frame))
    assert evaluate("hits") == 1
    with pytest.raises(ScreenStale):
        screen.apply({"frame_id": screen.capture()["frame_id"], "text": "ignored"})
    screen.apply(click(screen.capture(), 120))
    editable = screen.capture()
    time.sleep(0.6)  # 커서가 한 번 깜박이는 동안에도 같은 화면이어야 한다.
    screen.apply({"frame_id": editable["frame_id"], "text": "가1"})
    assert evaluate("field.value") == "가1"
    screen.close()
    with pytest.raises(PermissionError):
        broker.connect_ai()
    with pytest.raises(PermissionError):
        screen.capture()


LINES = "가 나\n\n\t다\n  라"
FIELDS = {
    "textarea": ("<textarea id=field style='width:180px;height:40px'></textarea>", "field.value", LINES),
    # Chromium은 한 줄 입력칸에 줄바꿈 대신 공백을 넣는다.
    "input": ("<input id=field>", "field.value", LINES.replace("\n", " ")),
    "editable": ("<div id=field contenteditable style='width:180px;height:40px;white-space:pre-wrap'></div>",
                 "[...field.childNodes].map(n=>n.textContent).join('\\n')", LINES),
}


def _use_field(page, markup):
    screen, evaluate, _, _ = page
    assert evaluate(f"field.outerHTML = `{markup}`; document.getElementById('field') !== null")
    screen.apply(click(screen.capture(), 120))
    return screen, evaluate


@pytest.mark.parametrize("kind", FIELDS)
def test_lines_and_tabs_are_applied_once(page, kind):
    markup, read, expected = FIELDS[kind]
    screen, evaluate = _use_field(page, markup)
    request = {"frame_id": screen.capture()["frame_id"], "text": LINES}
    screen.apply(request)
    assert evaluate(read) == expected
    with pytest.raises(ScreenStale):
        screen.apply(request)
    assert evaluate(read) == expected


@pytest.mark.parametrize("kind", ["textarea", "editable"])
def test_longest_text_is_applied(page, kind):
    markup, read, _ = FIELDS[kind]
    screen, evaluate = _use_field(page, markup)
    text = "가\n나\t" * 500
    screen.apply({"frame_id": screen.capture()["frame_id"], "text": text})
    # 편집 문서의 마지막 줄바꿈은 빈 줄 하나로 남는다.
    assert len(text) == 2000 and evaluate(read) == text


@pytest.mark.parametrize("markup, left", [
    ("<textarea id=field maxlength=5 style='width:180px;height:40px'></textarea>", "ab\ncd"),   # 끝이 잘린다
    ("<textarea id=field maxlength=2 style='width:180px;height:40px'></textarea>", "ab"),       # 줄바꿈부터 잘린다
    ("<input id=field maxlength=5>", "ab cd"),
    ("<input id=field type=number>", ""),                                                        # 하나도 들어가지 않는다
])
def test_partly_entered_lines_are_never_reported_as_applied(page, markup, left):
    screen, evaluate = _use_field(page, markup)
    with pytest.raises(ScreenUnconfirmed):
        screen.apply({"frame_id": screen.capture()["frame_id"], "text": "ab\ncd\nef"})
    assert evaluate("field.value") == left


def test_lines_stay_in_the_field_when_the_page_moves_focus(page):
    """Chromium은 모든 줄을 넣은 뒤에 `input`을 알린다. 사이트가 그때 초점을 옮겨도 줄이 갈라지지 않는다."""
    screen, evaluate = _use_field(page, "<textarea id=field style='width:180px;height:40px' oninput='other.focus()'>"
                                        "</textarea><textarea id=other></textarea>")
    screen.apply({"frame_id": screen.capture()["frame_id"], "text": "ab\ncd"})
    assert evaluate("[field.value, other.value, document.activeElement.id]") == ["ab\ncd", "", "other"]


def test_changed_focus_never_receives_text(page):
    screen, evaluate, _, _ = page
    screen.apply(click(screen.capture(), 120))
    frame = screen.capture()
    evaluate("field.replaceWith(field.cloneNode()); field.focus()")
    with pytest.raises(ScreenStale):
        screen.apply({"frame_id": frame["frame_id"], "text": "ignored"})
    assert evaluate("field.value") == ""


@pytest.mark.parametrize("page", ["https://example.com"], indirect=True)
def test_confirmation_unlocks_only_a_new_frame(page):
    screen, evaluate, _, _ = page
    prompt = screen.capture()
    assert prompt["state"] == "confirm" and "png" not in prompt
    screen.apply({"confirmation_id": prompt["confirmation_id"]})
    with pytest.raises(ScreenStale):
        screen.apply({"frame_id": prompt["confirmation_id"], "scroll": 100})
    frame = screen.capture()
    assert frame["origin"] == prompt["origin"] == evaluate("location.origin")
    screen.apply(click(frame))
    assert evaluate("hits") == 1


def test_same_origin_navigation_requires_fresh_frame(page):
    screen, evaluate, _, _ = page
    old = screen.capture()
    evaluate("location.replace('/next')")
    until = time.monotonic() + 5
    while not evaluate("location.pathname === '/next' && document.readyState === 'complete'"):
        assert time.monotonic() < until
        time.sleep(0.01)
    with pytest.raises(ScreenStale):
        screen.apply(click(old))
    assert evaluate("hits") == 0
    current = screen.capture()
    assert current["origin"] == old["origin"] == evaluate("location.origin")
    screen.apply(click(current))
    assert evaluate("hits") == 1


def test_scroll_once_per_frame(page):
    screen, evaluate, _, _ = page
    # 스크롤 막대의 표시 애니메이션과 직전 레이아웃의 미완료 페인트를 제외한다.
    evaluate("document.documentElement.style.scrollbarWidth = 'none'; document.body.style.height = '3000px'")
    for delta, expected in ((800, 800), (-800, 0)):
        evaluate("window.painted = false; requestAnimationFrame(() => requestAnimationFrame(() => window.painted = true))")
        until = time.monotonic() + 3
        while not evaluate("window.painted"):
            assert time.monotonic() < until
            time.sleep(0.01)
        request = {"frame_id": screen.capture()["frame_id"], "scroll": delta}
        screen.apply(request)
        with pytest.raises(ScreenStale):
            screen.apply(request)
        until = time.monotonic() + 3
        while evaluate("window.scrollY") != expected:
            assert time.monotonic() < until
            time.sleep(0.01)


def test_other_origin_focused_child(page):
    screen, evaluate, _, _ = page
    evaluate("""
        window.onmessage = event => { window.received = event.data; };
        const child = document.querySelector('iframe');
        child.onload = () => { window.loaded = true; };
        child.src = location.origin.replace('127.0.0.1', 'localhost') + '/child';
        child.removeAttribute('srcdoc');
    """)
    until = time.monotonic() + 5
    while not evaluate("window.loaded"):
        assert time.monotonic() < until
        time.sleep(0.01)
    screen.apply(click(screen.capture()))
    screen.apply({"frame_id": screen.capture()["frame_id"], "text": "가1"})
    until = time.monotonic() + 3
    while evaluate("window.received") is None:
        assert time.monotonic() < until
        time.sleep(0.01)
    assert evaluate("window.received") == 2


def test_latest_only_once_under_contention(page):
    screen, evaluate, _, _ = page
    old, current = screen.capture(), screen.capture()
    with pytest.raises(ScreenStale):
        screen.apply(click(old))
    with ThreadPoolExecutor(2) as pool:
        results = [pool.submit(screen.apply, click(current)) for _ in range(2)]
    assert sum(isinstance(result.exception(), ScreenStale) for result in results) == 1
    assert evaluate("hits") == 1


def _finished_page(page):
    screen, evaluate, _, revoked = page
    events = []
    screen.resume_live = lambda: True
    screen.on_resume = lambda: events.append("resume")
    screen.on_closed = lambda: events.append("closed")
    screen.apply(click(screen.capture(), 120))
    screen.apply({"frame_id": screen.capture()["frame_id"], "text": "sample"})
    evaluate("location.replace('/done')")
    until = time.monotonic() + 5
    while not evaluate("location.pathname === '/done' && document.readyState === 'complete'"):
        assert time.monotonic() < until
        time.sleep(0.01)
    frame = screen.capture()
    revoked.set()  # DONE은 카드만 종료하고 원 전달의 권한은 따로 검사한다.
    return events, frame


def test_complete_returns_only_current_document_once(page):
    screen, _, broker, _ = page
    events, frame = _finished_page(page)
    screen.complete()
    screen.complete()
    screen.close()
    assert events == ["resume", "closed"]
    assert len(broker.connect_ai().tabs()) == 1
    with pytest.raises(PermissionError):
        screen.apply(click(frame))


@pytest.mark.parametrize("change", [
    "document.body.textContent = 'Different'",
    "document.body.insertAdjacentHTML('beforeend','<form hidden></form>')",
    "document.body.insertAdjacentHTML('beforeend','<input hidden type=password>')",
    "document.body.insertAdjacentHTML('beforeend','<iframe hidden></iframe>')",
    "history.pushState(null,'','/changed')",
])
def test_complete_rejects_changed_or_unsafe_document(page, change):
    screen, evaluate, broker, _ = page
    events, _ = _finished_page(page)
    evaluate(change)
    screen.complete()
    screen.close()
    assert events == ["closed"]
    with pytest.raises(PermissionError):
        broker.connect_ai()


@pytest.mark.parametrize("failure", ["last_input", "removed_form", "revoked", "registration"])
def test_complete_discards_unverified_session(page, failure):
    screen, evaluate, broker, revoked = page
    events, frame = _finished_page(page)
    if failure == "last_input":
        revoked.clear()
        screen.apply(click(frame))
        screen.capture()
        revoked.set()
    elif failure == "removed_form":
        revoked.clear()
        evaluate("document.body.insertAdjacentHTML('beforeend','<form hidden></form>')")
        screen.capture()
        evaluate("document.querySelector('form').remove()")
        screen.capture()
        revoked.set()
    elif failure == "revoked":
        screen.resume_live = lambda: False
    else:
        def fail():
            events.append("attempt")
            raise PermissionError

        screen.on_resume = fail
    screen.complete()
    screen.close()
    assert events == (["attempt", "closed"] if failure == "registration" else ["closed"])
    with pytest.raises(PermissionError):
        broker.connect_ai()


@pytest.mark.parametrize("change", [
    "document.body.style.background='green'",
    "history.pushState(null,'','/other')",
    "frames[0].location.reload()",
])
def test_stale_never_sends(page, change):
    screen, evaluate, _, _ = page
    frame = screen.capture()
    evaluate(change)
    with pytest.raises(ScreenStale):
        screen.apply(click(frame))
    assert evaluate("hits") == 0


def test_expired_or_revoked(page, monkeypatch):
    screen, evaluate, _, revoked = page
    with monkeypatch.context() as patch:
        patch.setattr(secure_screen, "_FRAME_SECONDS", 0)
        frame = screen.capture()
        with pytest.raises(ScreenStale):
            screen.apply(click(frame))
    frame = screen.capture()
    revoked.set()
    with pytest.raises(PermissionError):
        screen.apply(click(frame))
    assert evaluate("hits") == 0


def test_close_interrupts_press_without_retry(page, monkeypatch):
    screen, _, broker, _ = page
    frame = screen.capture()
    pressed = threading.Event()
    resume = threading.Event()
    sent = []
    call = broker.user_cdp

    def pause(token, method, params=None, session_id=None):
        response = call(token, method, params, session_id)
        if method == "Input.dispatchMouseEvent":
            sent.append(params["type"])
            pressed.set()
            assert resume.wait(3)
        return response

    monkeypatch.setattr(broker, "user_cdp", pause)
    with ThreadPoolExecutor(1) as pool:
        future = pool.submit(screen.apply, click(frame))
        try:
            assert pressed.wait(3)
            screen.close()
            screen.close()
        finally:
            resume.set()
        with pytest.raises(ScreenUnconfirmed):
            future.result()
    assert sent == ["mousePressed"]
    with pytest.raises(PermissionError):
        screen.capture()
