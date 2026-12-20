"""T05b. HEJO_TEST_BROWSER에 명시한 시험 전용 Chromium 계열 실행 파일만 사용한다."""

import asyncio
import logging
import os
import signal
import subprocess
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest
from websockets.asyncio.client import connect

from hejo_app.head import browser_cdp


_EXCLUDED_PORTS = {9119, 9333, 9334}
_SAMPLE = "synthetic-browser-sample"
_TEST_BROWSERS = {
    "chrome-headless-shell", "headless_shell", "headless-shell",
    "Google Chrome for Testing", "Google Chrome", "Chromium", "chrome", "chromium", "chromium-browser",
}


def _executable():
    configured = os.environ.get("HEJO_TEST_BROWSER")
    if not configured:
        pytest.skip("HEJO_TEST_BROWSER 미지정. T05b 수준 3 미도달")
    path = Path(configured).resolve()
    if path.name not in _TEST_BROWSERS or any(
        part.casefold().startswith("ego") and part.casefold().endswith(".app") for part in path.parts
    ):
        pytest.fail("시험 전용 Chrome·Chromium 실행 파일만 허용합니다")
    if not path.is_file() or not os.access(path, os.X_OK):
        pytest.skip("시험용 브라우저 없음. T05b 수준 3 미도달")
    return path


def test_browser_requires_explicit_test_binary(monkeypatch, tmp_path):
    monkeypatch.delenv("HEJO_TEST_BROWSER", raising=False)
    with pytest.raises(pytest.skip.Exception):
        _executable()
    ego = tmp_path / "Ego Lite.app" / "Contents" / "MacOS" / "ego lite"
    alias = tmp_path / "Chromium"
    alias.symlink_to(ego)
    for candidate in (ego, alias, ego.with_name("Chromium")):
        monkeypatch.setenv("HEJO_TEST_BROWSER", str(candidate))
        with pytest.raises(pytest.fail.Exception):
            _executable()


class _Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/top":
            fields = f'<input id="top"><iframe src="http://localhost:{self.server.server_port}/child"></iframe>'
        elif self.path == "/middle":
            fields = '<iframe src="/child" style="margin-top:50px;border:7px solid"></iframe>'
        elif self.path == "/child":
            fields = '<input id="recipient"><input id="other">'
        else:
            self.send_error(404)
            return
        body = (f"<!doctype html>{fields}" + """
            <script>
              window.counts = {};
              for (const field of document.querySelectorAll('input')) {
                counts[field.id] = 0;
                field.addEventListener('input', () => counts[field.id]++);
              }
            </script>
        """).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


@contextmanager
def _pages():
    while True:
        server = ThreadingHTTPServer(("127.0.0.1", 0), _Page)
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


@contextmanager
def _browser(executable, profile):
    # HOME과 HERMES_HOME은 conftest.isolated_home에서 시험별로 만든다.
    env = {key: os.environ[key] for key in ("HOME", "HERMES_HOME", "PATH")}
    env["TMPDIR"] = str(profile.parent)
    args = [
        str(executable), f"--user-data-dir={profile}", "--remote-debugging-port=0",
        "--remote-debugging-address=127.0.0.1", "--headless=new", "--site-per-process",
        "--enable-automation", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", "--disable-component-update", "--disable-sync",
        "--disable-extensions", "--no-proxy-server", "--use-mock-keychain",
        "--password-store=basic", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1",
        "about:blank",
    ]
    with subprocess.Popen(args, env=env, start_new_session=True, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL) as proc:
        try:
            yield proc
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()


async def _evaluate(conn, session, expression, **options):
    reply = await conn.call("Runtime.evaluate", {"expression": expression, "returnByValue": True, **options}, session)
    assert "exceptionDetails" not in reply
    return reply["result"]["value"]


async def _show_child_key(conn, nested):
    assert await _evaluate(conn, nested, """
        document.body.innerHTML = '<button id=key>7</button>';
        window.clicks = 0;
        document.addEventListener('click', () => clicks++, true);
        window.painted = false;
        requestAnimationFrame(() => requestAnimationFrame(() => painted = true));
        true
    """)
    # 별도 렌더러가 새 버튼을 그려 상위 화면에 합성한 뒤 숫자판이 열린 상태로 시험한다.
    async with asyncio.timeout(5):
        while not await _evaluate(conn, nested, "painted"):
            await asyncio.sleep(0.01)


async def _exercise(conn, endpoint, port):
    top = f"http://127.0.0.1:{port}"
    child = f"http://localhost:{port}"
    page_id = (await conn.call("Target.createTarget", {"url": top + "/top"}))["targetId"]
    await conn.call("Target.activateTarget", {"targetId": page_id})
    # 별도 iframe 타깃이 실제로 생겨야 한다. 같은 프로세스 프레임으로 대체하지 않는다.
    async with asyncio.timeout(10):
        while True:
            targets = (await conn.call("Target.getTargets"))["targetInfos"]
            frames = [t for t in targets if t["type"] == "iframe" and t["url"] == child + "/child"]
            if frames:
                break
            await asyncio.sleep(0.05)
    frame, = frames
    sessions = []
    for target_id in (page_id, frame["targetId"]):
        result = await conn.call("Target.attachToTarget", {"targetId": target_id, "flatten": True})
        sessions.append(result["sessionId"])
    main, nested = sessions
    assert main and nested and main != nested
    async with asyncio.timeout(5):
        while not await _evaluate(conn, main, "document.readyState === 'complete'"):
            await asyncio.sleep(0.05)
    assert await _evaluate(conn, nested, "location.origin") == child
    frame = (await conn.call("Page.getFrameTree", {}, main))["frameTree"]["frame"]
    binding = page_id, frame["loaderId"]

    for moved in ("before", "during", None):
        assert await _evaluate(conn, nested, "recipient.focus(), document.activeElement.id") == "recipient"
        assert await _evaluate(conn, main, "document.activeElement.tagName") == "IFRAME"
        focus = await browser_cdp.focus_snapshot(endpoint, binding=binding)
        assert focus is not None
        assert focus.target_id == page_id
        assert focus.top_origin == top
        assert focus.origin == child
        if moved == "before":
            assert await _evaluate(conn, nested, "other.focus(), document.activeElement.id") == "other"
        elif moved == "during":
            assert await _evaluate(conn, nested, """
                window.emptyEvent = false;
                recipient.addEventListener('beforeinput', event => {
                    emptyEvent = event.cancelable && !event.data && !event.dataTransfer;
                    other.focus();
                }, {once: true});
                true
            """)
        entered = await browser_cdp.insert_text(focus, _SAMPLE)
        assert await _evaluate(conn, main, "counts") == {"top": 0}
        assert await _evaluate(conn, nested, "counts") == {"recipient": 0 if moved else 1, "other": 0}
        if moved:
            assert await _evaluate(conn, nested, "document.activeElement === other && !other.value && !recipient.value")
        if moved == "during":
            assert await _evaluate(conn, nested, "emptyEvent")
        assert entered == ("stale" if moved else "entered")

    assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None
    await _show_child_key(conn, nested)
    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None and keypad.origin == child and keypad.top_origin == top
    assert await browser_cdp.press_keypad(keypad, "7") == "entered"
    assert await _evaluate(conn, nested, "clicks") == 1
    assert await _evaluate(conn, nested, "key.replaceWith(key.cloneNode(true)), true")
    assert await browser_cdp.press_keypad(keypad, "7") == "stale"
    assert await _evaluate(conn, nested, "clicks") == 1
    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None
    assert await _evaluate(conn, main, """
        window.cover = document.createElement('div');
        cover.style.cssText = 'position:fixed;inset:0;z-index:10';
        window.hits = 0;
        cover.onpointerdown = () => hits++;
        cover.onclick = () => hits++;
        document.body.appendChild(cover);
        true
    """)
    assert await browser_cdp.press_keypad(keypad, "7") == "stale"
    assert await _evaluate(conn, main, "hits") == 0
    assert await _evaluate(conn, nested, "clicks") == 1
    # 같은 출처에서 같은 버튼으로 다시 그려도 발급한 하위 문서가 아니면 누르지 않는다.
    assert await _evaluate(conn, main, "cover.remove(), true")
    old = (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"]
    assert await _evaluate(conn, nested, "location.reload(), true")
    async with asyncio.timeout(5):
        while (await conn.call("Page.getFrameTree", {}, nested))["frameTree"]["frame"]["loaderId"] == old:
            await asyncio.sleep(0.01)
        while not await _evaluate(conn, nested, "document.readyState === 'complete' && !!window.counts"):
            await asyncio.sleep(0.01)
    await _show_child_key(conn, nested)
    assert await browser_cdp.press_keypad(keypad, "7") == "stale"
    assert await _evaluate(conn, nested, "clicks") == 0
    await _external_keypad(conn, main, nested, endpoint, binding, top)
    await _other_port_keypad(conn, main, endpoint, binding)
    await _nested_keypad(conn, main, endpoint, binding)
    await _exercise_text(conn, main, endpoint, binding)
    await _exercise_keypad(conn, main, endpoint, binding)


async def _external_keypad(conn, main, nested, endpoint, binding, top):
    # 변형된 상태에서 발급한다. 발급 뒤 위치 변경으로 인한 거절과 구별한다.
    for selector in ("iframe", "body"):
        for css in ("zoom:1.25", "transform:scale(1.25)"):
            assert await _evaluate(conn, main, f"""
                document.querySelector('{selector}').style.cssText = 'transform-origin:top left;{css}';
                true
            """)
            card = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
            assert card is not None
            assert await browser_cdp.press_keypad(card, "7") == "stale", (selector, css)
            assert await _evaluate(conn, nested, "clicks") == 0
            assert await _evaluate(conn, main, f"document.querySelector('{selector}').removeAttribute('style'); true")

    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None
    assert await browser_cdp.press_keypad(keypad, "7") == "entered"
    assert await _evaluate(conn, nested, "clicks") == 1
    assert await _evaluate(conn, nested, "clicks = 0; true")
    # 두 가시성 표본의 최소 간격보다 짧게 만료시킨다. 관측 제한 시간이 지나도 누르면 안 된다.
    assert await browser_cdp.press_keypad(keypad, "7", timeout=0.08) == "stale"
    await asyncio.sleep(1.1)
    assert await _evaluate(conn, nested, "clicks") == 0

    # 첫 누름 뒤 포인터는 통과시키되 다음 숫자를 가린다.
    assert await _evaluate(conn, main, """
        cover.style.cssText += ';background:black;pointer-events:none';
        window.onmessage = e => {
            if (e.source === frames[0] && e.data === 'cover') document.body.append(cover);
        };
        true
    """)
    assert await _evaluate(conn, nested, f"key.onclick = () => parent.postMessage('cover', '{top}'); true")
    assert await browser_cdp.press_keypad(keypad, "77") == "unconfirmed"
    assert await _evaluate(conn, main, """
        const f = document.querySelector('iframe'), r = f.getBoundingClientRect();
        cover.isConnected && document.elementFromPoint(r.x + 18, r.y + 18) === f
    """)
    assert await _evaluate(conn, main, "cover.remove(); window.onmessage = null; true")
    await asyncio.sleep(0.3)
    assert await _evaluate(conn, nested, "clicks") == 1
    assert await _evaluate(conn, main, "hits") == 0


async def _other_port_keypad(conn, main, endpoint, binding):
    # 같은 렌더러에서 포트만 다르면 상위 문서에 동기 접근할 수 없고 별도 세션도 없다.
    with _pages() as other:
        origin = f"http://127.0.0.1:{other}"
        url = origin + "/child"
        assert await _evaluate(conn, main, f"""document.body.innerHTML = '<iframe src="{url}"></iframe>'; true""")
        async with asyncio.timeout(5):
            while True:
                tree = (await conn.call("Page.getFrameTree", {}, main))["frameTree"]
                children = tree.get("childFrames", [])
                if len(children) == 1 and children[0]["frame"]["url"] == url:
                    break
                await asyncio.sleep(0.01)
        frame = children[0]["frame"]["id"]
        context = (await conn.call("Page.createIsolatedWorld", {"frameId": frame}, main))["executionContextId"]
        async with asyncio.timeout(5):
            while not await _evaluate(conn, main, "document.readyState === 'complete'", contextId=context):
                await asyncio.sleep(0.01)
        assert await _evaluate(conn, main, """
            document.body.innerHTML = '<button>7</button>';
            window.presses = 0;
            document.onclick = () => presses++;
            window.frameElement === null
        """, contextId=context)
        keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert keypad is not None and keypad.origin == origin
        assert await browser_cdp.press_keypad(keypad, "7") == "stale"
        assert await _evaluate(conn, main, "presses", contextId=context) == 0


async def _nested_keypad(conn, main, endpoint, binding):
    assert await _evaluate(conn, main, """
        document.body.innerHTML = '<iframe src="/middle" style="border:5px solid"></iframe>';
        true
    """)
    async with asyncio.timeout(5):
        while not await _evaluate(conn, main, "!!frames[0].frames[0]?.document.getElementById('recipient')"):
            await asyncio.sleep(0.01)
    assert await _evaluate(conn, main, """
        window.middle = frames[0];
        middle.scrollTo(0, 30);
        window.pad = middle.frames[0].document;
        pad.body.innerHTML = '<button>7</button><button>3</button>';
        window.presses = '';
        window.times = [performance.now()];
        pad.onclick = e => {
            times.push(performance.now());
            presses += e.target.textContent;
        };
        cover.style.cssText = 'position:fixed;inset:0;opacity:0;z-index:10';
        middle.scrollY === 30
    """)
    keypad = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None and len(keypad.documents) == 3
    digits = "73" * 6
    assert await browser_cdp.press_keypad(keypad, digits) == "entered"
    assert await _evaluate(conn, main, "presses") == digits
    assert await _evaluate(conn, main, "times.every((t,i) => !i || t - times[i-1] >= 100)")
    # 가장 바깥 프레임과 버튼 자체는 그대로 두고 중간 문서에서만 포인터를 가로챈다.
    assert await _evaluate(conn, main, """
        presses = '';
        pad.querySelector('button').onclick = () => middle.document.body.append(cover);
        true
    """)
    assert await browser_cdp.press_keypad(keypad, "73") == "unconfirmed"
    assert await _evaluate(conn, main, "middle.document.elementFromPoint(40, 50) === cover")
    assert await _evaluate(conn, main, "presses === '7' && hits === 0")


async def _exercise_text(conn, session, endpoint, binding):
    for markup, value in (
        ("<input type=password>", "가😀"),
        ("<textarea></textarea>", "가😀"),
        ("<div contenteditable></div>", "가😀"),
        ("<input type=number>", "1234"),
        ("<input type=email>", "user@example.com"),
    ):
        assert await _evaluate(conn, session, f"""
            document.body.innerHTML = '{markup}';
            window.box = document.body.firstChild;
            window.changes = 0;
            box.oninput = () => changes++;
            box.focus();
            box === document.activeElement
        """)
        focus = await browser_cdp.focus_snapshot(endpoint, binding=binding)
        assert focus is not None
        if markup == "<input type=number>":
            assert await browser_cdp.insert_text(focus, "abc") == "rejected"
            assert await _evaluate(conn, session, "changes === 0 && !box.value")
        assert await browser_cdp.insert_text(focus, value) == "entered"
        assert await _evaluate(conn, session, f"changes === 1 && (box.value ?? box.textContent) === '{value}'")
        if markup in ("<input type=number>", "<input type=email>"):
            # 선택 범위를 확인할 수 없을 때 기존 값을 덮어쓰지 않는다.
            assert await browser_cdp.insert_text(focus, "9") == "rejected"
            assert await _evaluate(conn, session, f"changes === 1 && box.value === '{value}'")
    assert await _evaluate(conn, session, """
        document.body.innerHTML = '<input maxlength=4>';
        window.box = document.body.firstChild;
        box.focus();
        box.value = 'abcd';
        box.setSelectionRange(1, 3);
        window.changes = 0;
        box.oninput = () => changes++;
        true
    """)
    focus = await browser_cdp.focus_snapshot(endpoint, binding=binding)
    assert await browser_cdp.insert_text(focus, "가😀") == "rejected"
    assert await _evaluate(conn, session, "changes === 0")
    for handler, expected in (
        ("box.setSelectionRange(0, 2)", "stale"),
        ("box.maxLength = 3", "rejected"),
        ("e.stopImmediatePropagation()", "unconfirmed"),
    ):
        assert await _evaluate(conn, session, f"box.onbeforeinput = e => {{ {handler} }}; true")
        assert await browser_cdp.insert_text(focus, "😀") == expected
        assert await _evaluate(conn, session, "changes === 0 && box.value === 'abcd'")
        assert await _evaluate(conn, session, """
            box.onbeforeinput = null;
            box.maxLength = 4;
            box.setSelectionRange(1, 3);
            true
        """)
    assert await browser_cdp.insert_text(focus, "😀") == "entered"
    assert await _evaluate(conn, session, "changes === 1 && box.value === 'a😀d'")
    for handler in ("box.oninput = () => box.value = 'xxx'",
                    "box.oninput = () => box.value = box.value.slice(0,1)",
                    "box.onbeforeinput = e => {e.preventDefault(); box.dispatchEvent(new InputEvent('input'))}"):
        assert await _evaluate(conn, session, f"box.value = ''; {handler}; true")
        assert await browser_cdp.insert_text(focus, "abc") == "unconfirmed"


async def _exercise_keypad(conn, session, endpoint, binding):
    # 서로 다른 영역의 숫자와 이동용 링크는 숫자판으로 발급하지 않는다.
    for markup in (
        "<div><button>1</button></div><div><button>2</button></div>",
        "<a href='#'>1</a>",
    ):
        assert await _evaluate(conn, session, f"document.body.innerHTML = `{markup}`; true")
        assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None

    for handler, expected, count in [
        ("", "entered", 3),
        ("second.style.marginLeft = '20px'", "unconfirmed", 1),
        ("second.outerHTML = second.outerHTML", "unconfirmed", 1),
        ("second.remove()", "unconfirmed", 1),
    ]:
        assert await _evaluate(conn, session, f"""
            document.body.innerHTML = '<button id=first>1</button><button id=second>2</button>';
            window.clicks = 0;
            window.sequence = '';
            document.onclick = e => {{ clicks++; sequence += e.target.textContent }};
            first.onclick = () => {{ {handler} }};
            true
        """)
        focus = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert focus is not None
        assert await browser_cdp.press_keypad(focus, "121") == expected
        assert await _evaluate(conn, session, "clicks") == count
        assert await _evaluate(conn, session, "sequence === '121'" if count == 3 else "sequence === '1'")
    focus = await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert focus is not None
    assert await browser_cdp.press_keypad(focus, "12") == "keypad_not_found"
    assert await _evaluate(conn, session, "clicks") == 1
    assert await _evaluate(conn, session, "first.onclick = null; true")
    # 첫 누름의 관측 직후와 전송 직전에는 허용하고 다음 누름부터 취소한다.
    permission = iter([True, True, False])
    assert await browser_cdp.press_keypad(focus, "11", live=lambda: next(permission)) == "unconfirmed"
    assert await _evaluate(conn, session, "clicks") == 2
    assert await _evaluate(conn, session, """
        document.addEventListener('click', e => e.stopImmediatePropagation(), {capture:true, once:true});
        true
    """)
    assert await browser_cdp.press_keypad(focus, "1") == "unconfirmed"
    assert await _evaluate(conn, session, "clicks") == 2
    # 탐색 한도를 넘은 뒤 같은 숫자가 숨어 있다면 첫 버튼도 누르지 않는다.
    assert await _evaluate(conn, session, """
        for (let i = 0; i < 256; i++) {
            const host = document.body.appendChild(document.createElement("div"));
            const root = host.attachShadow({mode:"open"});
            if (i === 255) root.innerHTML = "<button>1</button>";
        }
        true
    """)
    assert await browser_cdp.focus_snapshot(endpoint, binding=binding, element=False) is None
    assert await browser_cdp.press_keypad(focus, "1") == "stale"
    assert await _evaluate(conn, session, "clicks") == 2


async def _run(proc, profile, port):
    active = profile / "DevToolsActivePort"
    async with asyncio.timeout(20):
        while True:
            assert proc.poll() is None, "새 브라우저 프로세스가 종료됨"
            if active.exists() and len(lines := active.read_text().splitlines()) == 2:
                break
            await asyncio.sleep(0.05)
    debug_port, path = lines
    assert int(debug_port) not in _EXCLUDED_PORTS
    assert path.startswith("/devtools/browser/")
    address = f"127.0.0.1:{int(debug_port)}"
    async with connect(f"ws://{address}{path}", proxy=None, close_timeout=1) as ws:
        conn = browser_cdp._Conn(ws)
        processes = (await conn.call("SystemInfo.getProcessInfo"))["processInfo"]
        assert [p["id"] for p in processes if p["type"] == "browser"] == [proc.pid]
        args = (await conn.call("Browser.getBrowserCommandLine"))["arguments"]
        assert [a for a in args if a.startswith("--user-data-dir=")] == [f"--user-data-dir={profile}"]
        await _exercise(conn, f"http://{address}", port)


@pytest.fixture
def no_sample_in_logs(caplog):
    caplog.set_level(logging.DEBUG)
    yield
    assert all(_SAMPLE not in record.getMessage() for record in caplog.get_records("call"))


@pytest.mark.usefixtures("no_sample_in_logs")
def test_secure_input_only_once_in_focused_cross_site_frame():
    executable = _executable()
    # Chromium의 임시 Unix 소켓 경로 길이 제한을 넘지 않도록 짧은 전용 경로를 쓴다.
    with TemporaryDirectory(dir="/tmp") as directory, _pages() as port:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            asyncio.run(asyncio.wait_for(_run(proc, profile, port), timeout=50))
