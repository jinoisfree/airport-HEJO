"""시험 전용 Chromium과 로컬에서 가로챈 합성 HTTPS 응답으로 기존 탭 조작을 검증한다."""

import asyncio
import base64
import json
import struct
import time
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest
from websockets.sync.client import connect

from hejo_app.head.browser_cdp import DirectTab, capture_view, preview_input
from hejo_app.head.secure_screen_protocol import ScreenStale
from test_secure_input_browser import _EXCLUDED_PORTS, _browser, _executable


_HTML = b"""<!doctype html><style>
    /* Keep overlay scrollbar fades out of the unchanged-pixel fixture. */
    html {scrollbar-width:none}
    body {margin:0; height:3000px}
    input {height:80px; width:120px; caret-color:transparent; outline:none}
    </style><input id=a><input id=b>
    <script>
        window.hits=0;
        document.onclick=e=>{if(e.isTrusted)hits++};
    </script>"""


def test_direct_tab_uses_existing_document_and_leaves_it_open():
    executable = _executable()
    with TemporaryDirectory(dir="/tmp") as directory:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            path = profile / "DevToolsActivePort"
            deadline = time.monotonic() + 15
            while not path.exists() or len(lines := path.read_text().splitlines()) != 2:
                assert proc.poll() is None and time.monotonic() < deadline
                time.sleep(0.02)
            assert int(lines[0]) not in _EXCLUDED_PORTS
            address = "127.0.0.1:" + lines[0]
            with connect("ws://" + address + lines[1], proxy=None) as ws:
                _exercise(ws, "http://" + address, proc.pid)


def _exercise(ws, endpoint, pid):
    serial = 0
    session = None

    def send(method, **params):
        nonlocal serial
        serial += 1
        message = {"id": serial, "method": method, "params": params}
        if session:
            message["sessionId"] = session
        ws.send(json.dumps(message))
        return serial

    def call(method, **params):
        number = send(method, **params)
        while True:
            reply = json.loads(ws.recv(timeout=5))
            if reply.get("method") == "Fetch.requestPaused":
                send("Fetch.fulfillRequest", requestId=reply["params"]["requestId"], responseCode=200,
                     responseHeaders=[{"name": "Content-Type", "value": "text/html"}],
                     body=base64.b64encode(_HTML).decode())
            elif reply.get("id") == number:
                return reply["result"]

    def evaluate(expression):
        return call("Runtime.evaluate", expression=expression, returnByValue=True)["result"]["value"]

    def navigate(url):
        loader = call("Page.navigate", url=url)["loaderId"]
        deadline = time.monotonic() + 5
        while not evaluate("document.readyState==='complete' && !!document.getElementById('a')"):
            assert time.monotonic() < deadline
            time.sleep(0.02)
        return target, loader

    processes = call("SystemInfo.getProcessInfo")["processInfo"]
    assert [p["id"] for p in processes if p["type"] == "browser"] == [pid]
    target = call("Target.createTarget", url="about:blank")["targetId"]
    call("Target.activateTarget", targetId=target)
    session = call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
    call("Fetch.enable")
    binding = navigate("https://example.com/")
    with pytest.raises(ScreenStale):
        DirectTab(endpoint, (target, "wrong"), lambda: True)
    tab = DirectTab(endpoint, binding, lambda: True)
    # 합성 페이지를 실제 연속 캡처로 읽고 정지 화면의 권한을 한 번만 쓴다.
    single = tab.capture()
    first = tab.stream_capture()
    assert single["frame_id"][:16] == first["frame_id"][:16]
    time.sleep(.12)
    second = tab.stream_capture()
    assert first == second
    action = {"frame_id": first["frame_id"], "scroll": -20}
    tab.apply(action)
    assert tab.stream_capture()["frame_id"] != first["frame_id"]
    with pytest.raises(ScreenStale):
        tab.apply(action)
    # 새 그림을 읽지 않아도 같은 문서에 연속 휠을 전달하고 이전 클릭 권한은 폐기한다.
    old = tab.stream_capture()
    assert evaluate("window.deltas=[]; window.onwheel=e=>{if(e.isTrusted)deltas.push(e.deltaY)}; true")
    for seq in (1, 2, 3):
        tab.wheel({"scroll_id": "ab" * 16, "scroll_seq": seq, "scroll": 80, "x": .5, "y": .5})
    deadline = time.monotonic() + 3
    while not evaluate("scrollY>0 && deltas.reduce((a,b)=>a+b,0)>=240"):
        assert time.monotonic() < deadline
        time.sleep(.02)
    with pytest.raises(ScreenStale):
        tab.apply({"frame_id": old["frame_id"], "x": .5, "y": .5})
    assert evaluate("hits===0")
    tab.stop_stream()
    assert evaluate("scrollTo(0, 0), scrollY===0")
    # 팝업의 sandbox iframe은 초점을 받아도 입력 경로의 출처를 확인할 수 없다.
    assert evaluate("""(() => {
        const popup = document.createElement('iframe');
        popup.id = 'popup';
        popup.sandbox = '';
        popup.srcdoc = '<input>';
        popup.onload = () => {popup.focus(); window.ready = true};
        document.body.append(popup);
        return true;
    })()""")
    deadline = time.monotonic() + 5
    while not evaluate("!!window.ready && document.activeElement===popup"):
        assert time.monotonic() < deadline
        time.sleep(.02)
    for _ in range(2):
        preview_frame = tab.capture()
        assert set(preview_frame) == {"state", "origin", "png", "width", "height"}
        assert preview_frame["state"] == "preview" and preview_frame["origin"] == "https://example.com"
    assert evaluate("popup.remove(), true")
    frame = tab.capture()
    assert struct.unpack_from(">II", base64.b64decode(frame["png"]), 16) == (frame["width"], frame["height"])
    click = {"frame_id": frame["frame_id"], "x": 30 / frame["width"], "y": 30 / frame["height"]}
    # 화면의 일시적인 변화가 사라지기 전에는 입력을 보내지 않는다.
    assert evaluate("""(() => {
        document.body.style.background = 'gray';
        window.earlyClicks = 0;
        document.addEventListener('mousedown', () => {if (document.body.style.background) earlyClicks++});
        setTimeout(() => document.body.style.background = '', 250);
        return true;
    })()""")
    tab.apply(click)
    with pytest.raises(ScreenStale):
        tab.apply(click)
    assert evaluate("hits===1 && document.activeElement===a")
    assert evaluate("earlyClicks===0")
    tab.apply({"frame_id": tab.capture()["frame_id"], "text": "abc"})
    tab.apply({"frame_id": tab.capture()["frame_id"], "key": "Backspace"})
    assert evaluate("a.value==='ab'")
    tab.apply({"frame_id": tab.capture()["frame_id"], "key": "Tab"})
    assert evaluate("document.activeElement===b")
    frame = tab.capture()
    evaluate("a.focus(), true")
    with pytest.raises(ScreenStale):
        tab.apply({"frame_id": frame["frame_id"], "text": "x"})
    assert evaluate("a.value==='ab' && b.value===''")
    def preview(view, **body):
        return asyncio.run(preview_input(endpoint, target, view.ws_url, view.loader_id, body, focus=view.focus))

    view = asyncio.run(capture_view(endpoint))
    assert preview(view, key="Tab")
    assert evaluate("document.activeElement===b")
    assert not preview(view, text="x")
    assert preview(asyncio.run(capture_view(endpoint)), text="가")
    assert evaluate("a.value==='ab' && b.value==='가'")
    view = asyncio.run(capture_view(endpoint))
    assert view.origin == "https://example.com"
    # 여러 줄과 탭이 든 글을 미리보기와 도움 화면의 같은 전송으로 넣는다. 한 줄 입력칸에는 줄바꿈 대신 공백이 들어간다.
    lines, longest = "가 나\n\n\t다\n  라", "가\n나\t" * 500
    assert len(longest) == 2000
    rich = "[...field.childNodes].map(n=>n.textContent).join('\\n')"
    style = "style='height:80px;width:120px;caret-color:transparent;outline:none;white-space:pre-wrap;overflow:hidden'"
    for markup, read, text, expected in (
            (f"<textarea id=field {style}></textarea>", "field.value", lines, lines),
            (f"<textarea id=field {style}></textarea>", "field.value", longest, longest),
            ("<input id=field>", "field.value", lines, lines.replace("\n", " ")),
            (f"<div id=field contenteditable {style}></div>", rich, lines, lines),
            (f"<div id=field contenteditable {style}></div>", rich, longest, longest)):
        for direct in (False, True):
            assert evaluate(f"b.insertAdjacentHTML('afterend', `{markup}`), field.focus(), document.activeElement===field")
            if direct:
                tab.apply({"frame_id": tab.capture()["frame_id"], "text": text})
            else:
                assert preview(asyncio.run(capture_view(endpoint)), text=text)
            assert evaluate(read) == expected
            assert evaluate("field.remove(), true")
    evaluate("window.onwheel=e=>window.wheelPoint=[e.clientX,e.clientY]; true")
    tab.apply({"frame_id": tab.capture()["frame_id"], "scroll": -40, "x": .25, "y": .75})
    deadline = time.monotonic() + 3
    while not evaluate("!!window.wheelPoint"):
        assert time.monotonic() < deadline
        time.sleep(0.02)
    assert evaluate("Math.abs(wheelPoint[0]-innerWidth/4)<1 && Math.abs(wheelPoint[1]-innerHeight*.75)<1")
    stale = tab.capture()
    assert evaluate("scrollTo(0, 150), scrollY===150")
    with pytest.raises(ScreenStale):
        tab.apply({"frame_id": stale["frame_id"], "scroll": 400})
    assert evaluate("scrollTo(0, 0), scrollY===0")
    tab.apply({"frame_id": tab.capture()["frame_id"], "scroll": 400})
    deadline = time.monotonic() + 3
    while not evaluate("scrollY>0"):
        assert time.monotonic() < deadline
        time.sleep(0.02)
    old = tab.capture()
    navigate("https://example.com/next")
    with pytest.raises(ScreenStale):
        tab.apply({"frame_id": old["frame_id"], "key": "Enter"})
    with pytest.raises(ScreenStale):
        tab.capture()
    assert tab.capture()["origin"] == "https://example.com"
    navigate("https://localhost/")
    first = tab.capture()
    second = tab.capture()
    assert first == {"state": "confirm", "origin": "https://localhost", "confirmation_id": first["confirmation_id"]}
    with pytest.raises(ScreenStale):
        tab.apply({"confirmation_id": first["confirmation_id"]})
    tab.apply({"confirmation_id": second["confirmation_id"]})
    assert tab.capture()["origin"] == "https://localhost"
    navigate("http://localhost/")
    with pytest.raises(ScreenStale):
        tab.capture()
    tab.close()
    assert evaluate("location.origin") == "http://localhost"
