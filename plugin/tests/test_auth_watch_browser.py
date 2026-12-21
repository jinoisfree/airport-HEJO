"""인증 대기 감시(`head.auth_watch`)를 HEJO_TEST_BROWSER에 명시한 시험 전용 Chromium 계열 실행 파일로만 시험한다.

임시 프로필·임의 루프백 포트만 쓰고 운영 포트(9119·9333·9334)는 쓰지 않는다.
"""

import asyncio
import logging
import os
import signal
import struct
import subprocess
import threading
import zlib
from contextlib import asynccontextmanager, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest
from websockets.asyncio.client import connect

from hejo_app.head import auth_watch


_EXCLUDED_PORTS = {9119, 9333, 9334}
_TEST_BROWSERS = {
    "chrome-headless-shell", "headless_shell", "headless-shell",
    "Google Chrome for Testing", "Google Chrome", "Chromium", "chrome", "chromium", "chromium-browser",
}
_RED = (255, 0, 0)
_GREEN = (0, 255, 0)

_QR_PAGE = """<!doctype html>
<style>
  body { margin: 0; background: rgb(0, 0, 255); height: 3000px; }
  canvas, svg, div { display: block; }
  .box { width: 100px; height: 40px; }
  #qr { margin-top: 100px; }
</style>
<canvas id=qr width=120 height=120></canvas>
<div id=code class=box>12 34</div>
<div id=long class=box>12345678901234567</div>
<div id=form class=box><input></div>
<div id=shadowed class=box></div>
<div id=hidden class=box style="visibility:hidden">1</div>
<div class="box dup">a</div><div class="box dup">b</div>
<div id=tiny style="width:20px;height:20px;background:red"></div>
<svg id=pic width=64 height=64><rect width=64 height=64 fill=red></rect></svg>
<iframe src="/inner" style="width:200px;height:100px;border:0"></iframe>
<script>
  // 가속 캔버스는 headless에서 첫 그림이 합성되지 않는 일이 있어 소프트웨어 캔버스를 쓴다.
  window.paint = color => {
    const c = document.getElementById('qr').getContext('2d', {willReadFrequently: true});
    c.fillStyle = color;
    c.fillRect(0, 0, 120, 120);
  };
  paint('rgb(255, 0, 0)');
  document.getElementById('shadowed').attachShadow({mode: 'closed'}).innerHTML = '<input>';
</script>
"""


def _executable():
    configured = os.environ.get("HEJO_TEST_BROWSER")
    if not configured:
        pytest.skip("HEJO_TEST_BROWSER 미지정. 수준 3 미도달")
    path = Path(configured).resolve()
    if path.name not in _TEST_BROWSERS or any(
        part.casefold().startswith("ego") and part.casefold().endswith(".app") for part in path.parts
    ):
        pytest.fail("시험 전용 Chrome·Chromium 실행 파일만 허용합니다")
    if not path.is_file() or not os.access(path, os.X_OK):
        pytest.skip("시험용 브라우저 없음. 수준 3 미도달")
    return path


class _Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/qr":
            body = _QR_PAGE
        elif path == "/inner":
            body = "<!doctype html><canvas id=inner width=64 height=64></canvas>"
        elif path == "/other":
            body = "<!doctype html><p>other</p>"
        else:
            self.send_error(404)
            return
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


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
        "--remote-debugging-address=127.0.0.1", "--headless=new",
        "--enable-automation", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", "--disable-component-update", "--disable-sync",
        "--disable-extensions", "--no-proxy-server", "--use-mock-keychain", "--disable-popup-blocking",
        # 시험 브라우저에서 2D 캔버스 문맥이 가끔 잃어지는(`isContextLost`) 일이 있어 GPU 가속을 끈다.
        "--disable-gpu", "--disable-accelerated-2d-canvas",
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


class _Tab:
    """시험 쪽 연결의 탭 하나(평탄화 세션)."""

    def __init__(self, conn, target_id, session):
        self.conn, self.id, self.session = conn, target_id, session

    async def eval(self, expression, *, gesture=False):
        reply = await self.conn.call("Runtime.evaluate", {"expression": expression, "returnByValue": True,
                                                          "awaitPromise": True, "userGesture": gesture},
                                     self.session)
        assert "exceptionDetails" not in reply, reply
        return reply["result"].get("value")

    async def loader(self):
        return (await self.conn.call("Page.getFrameTree", None, self.session))["frameTree"]["frame"]["loaderId"]

    async def binding(self):
        return self.id, await self.loader()

    async def ready(self, old_loader=None):
        async with asyncio.timeout(10):
            while True:
                try:
                    if (old_loader is None or await self.loader() != old_loader) and \
                            await self.eval("document.readyState === 'complete'"):
                        return
                except (AssertionError, auth_watch._CdpError):
                    pass
                await asyncio.sleep(0.02)

    async def painted(self):
        assert await self.eval("new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))")


async def _open_tab(conn, url, *, size=(800, 1000), scale=1):
    target = (await conn.call("Target.createTarget", {"url": url}))["targetId"]
    session = (await conn.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
    tab = _Tab(conn, target, session)
    await conn.call("Emulation.setDeviceMetricsOverride", {"width": size[0], "height": size[1],
                                                           "deviceScaleFactor": scale, "mobile": False}, session)
    await tab.ready()
    await tab.painted()
    return tab


@asynccontextmanager
async def _session():
    """새 시험 브라우저와 페이지 서버를 띄우고 `(시험 연결, CDP 주소, 페이지 출처)`를 준다."""
    executable = _executable()
    # Chromium의 임시 Unix 소켓 경로 길이 제한을 넘지 않도록 짧은 전용 경로를 쓴다.
    with TemporaryDirectory(dir="/tmp") as directory, _pages() as port:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            active = profile / "DevToolsActivePort"
            async with asyncio.timeout(20):
                while True:
                    assert proc.poll() is None, "새 브라우저 프로세스가 종료됨"
                    if active.exists() and len(lines := active.read_text().splitlines()) == 2:
                        break
                    await asyncio.sleep(0.05)
            debug_port, path = lines
            assert int(debug_port) not in _EXCLUDED_PORTS
            address = f"127.0.0.1:{int(debug_port)}"
            async with connect(f"ws://{address}{path}", proxy=None, close_timeout=1, max_size=None,
                               logger=auth_watch._quiet) as ws:
                conn = auth_watch._Cdp(ws)
                processes = (await conn.call("SystemInfo.getProcessInfo"))["processInfo"]
                assert [p["id"] for p in processes if p["type"] == "browser"] == [proc.pid]
                yield conn, f"http://{address}", f"http://127.0.0.1:{port}"


def _run(work):
    asyncio.run(asyncio.wait_for(work, timeout=90))


def _pixels(png):
    """8비트 RGB·RGBA 비월행 PNG를 (너비, 높이, 화소 집합)으로 푼다(시험 확인용)."""
    assert png.startswith(b"\x89PNG\r\n\x1a\n")
    pos, idat, header = 8, b"", None
    while pos < len(png):
        length, kind = struct.unpack(">I4s", png[pos:pos + 8])
        chunk = png[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", chunk)
        elif kind == b"IDAT":
            idat += chunk
        pos += 12 + length
    width, height, depth, color, _, _, interlace = header
    assert depth == 8 and color in (2, 6) and interlace == 0
    channels = 3 if color == 2 else 4
    raw, stride, rows, prev = zlib.decompress(idat), width * channels, [], bytearray(width * channels)
    for y in range(height):
        kind, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - channels] if i >= channels else 0
            b, c = prev[i], prev[i - channels] if i >= channels else 0
            if kind == 1:
                line[i] = (line[i] + a) & 255
            elif kind == 2:
                line[i] = (line[i] + b) & 255
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 255
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    colors = {tuple(row[x * channels:x * channels + 3]) for row in rows for x in range(width)}
    return width, height, colors


@pytest.fixture
def no_image_in_logs(caplog):
    caplog.set_level(logging.DEBUG)
    yield
    assert all("iVBOR" not in record.getMessage() for record in caplog.get_records("call"))


@pytest.mark.usefixtures("no_image_in_logs")
def test_show_selection_and_capture():
    async def work():
        async with _session() as (conn, endpoint, top):
            tab = await _open_tab(conn, top + "/qr")
            # 불러올 때 그린 캔버스가 비어 있는 일이 있어 준비된 뒤 다시 그리고 확인한다.
            assert await tab.eval("""
                paint('rgb(255, 0, 0)');
                Array.from(document.getElementById('qr').getContext('2d', {willReadFrequently: true})
                    .getImageData(60, 60, 1, 1).data).join()
            """) == "255,0,0,255"
            await tab.painted()
            binding = await tab.binding()
            assert await auth_watch.snapshot(endpoint, binding=(tab.id, "other-loader")) is None
            assert await auth_watch.snapshot(endpoint, binding=("missing", binding[1])) is None
            # 없음·여럿·숨김·입력칸 포함(닫힌 그림자 포함)·17자 이상·프레임 안·잘못된 선택자는 고정하지 않는다.
            # 32px 미만(#tiny)도 그림을 줄 수 없으므로 발급하지 않는다.
            for show in ("#missing", ".dup", "#hidden", "#form", "#shadowed", "#long", "#inner", "iframe",
                         "#tiny", "[[", "", "#" + "a" * 200):
                assert await auth_watch.snapshot(endpoint, binding=binding, show=show) is None, show
            for show in ("#code", "#pic"):
                assert await auth_watch.snapshot(endpoint, binding=binding, show=show) is not None, show

            # 일부만 보이거나 가려진 요소는 발급하지 않는다. 스크롤해 전체가 보이면 발급되고 그림이 나온다.
            assert await tab.eval("scrollTo(0, 160), scrollY") == 160
            await tab.painted()
            assert await auth_watch.snapshot(endpoint, binding=binding, show="#qr") is None
            await tab.eval("""
                window.cover = document.createElement('div');
                cover.style.cssText = 'position:fixed;left:40px;top:80px;width:40px;height:40px;z-index:9';
                document.body.append(cover);
                scrollTo(0, 60);
                true
            """)
            await tab.painted()
            assert await auth_watch.snapshot(endpoint, binding=binding, show="#qr") is None
            await tab.eval("cover.remove(), true")
            await tab.painted()
            watch = await auth_watch.snapshot(endpoint, binding=binding, show="#qr")
            assert watch is not None and watch.show == "#qr" and isinstance(watch.node, int)
            assert auth_watch.origin(watch) == top
            assert await auth_watch.changed(watch) is False
            assert await auth_watch.capture(watch) is not None

            # 스크롤된 상태에서도 정확히 그 요소의 상자만 찍는다.
            assert await tab.eval("scrollTo(0, 60), scrollY") == 60
            await tab.painted()
            first = await auth_watch.capture(watch)
            assert first is not None
            assert _pixels(first) == (120, 120, {_RED})

            # QR 갱신(같은 노드의 그림만 바뀜)은 변화가 아니고 새 그림이 나온다.
            await tab.eval("paint('rgb(0, 255, 0)'), true")
            await tab.painted()
            assert await auth_watch.changed(watch) is False
            second = await auth_watch.capture(watch)
            assert second is not None and second != first
            assert _pixels(second) == (120, 120, {_GREEN})

            # 가리면(가운데·구석, 포인터를 통과시키는 덮개 포함) 그림을 주지 않는다. 감시는 계속된다.
            # 요소는 보이는 영역 기준 (0, 40)~(120, 160)에 있다.
            for style in ("left:40px;top:80px;", "pointer-events:none;left:40px;top:80px;",
                          "left:0;top:40px;width:20px;height:20px;"):
                await tab.eval(f"""
                    window.cover = document.createElement('div');
                    cover.style.cssText = 'position:fixed;width:40px;height:40px;background:black;z-index:9;' +
                                          '{style}';
                    document.body.append(cover);
                    true
                """)
                await tab.painted()
                assert await auth_watch.capture(watch) is None, style
                assert await auth_watch.changed(watch) is False
                await tab.eval("cover.remove(), true")
            await tab.painted()
            assert await auth_watch.capture(watch) is not None

            # 보이는 영역을 벗어나면 그림이 없다.
            await tab.eval("scrollTo(0, 150), true")
            await tab.painted()
            assert await auth_watch.capture(watch) is None
            await tab.eval("scrollTo(0, 0), true")
            await tab.painted()

            # 허용 조건이 깨지면(안에 입력칸) 그림이 없다. 다른 노드로 교체되면 감시가 끝나고 그림이 없다.
            code = await auth_watch.snapshot(endpoint, binding=binding, show="#code")
            assert await auth_watch.capture(code) is not None
            await tab.eval("document.getElementById('code').append(document.createElement('input')), true")
            assert await auth_watch.capture(code) is None
            assert await auth_watch.changed(code) is False
            await tab.eval("const q = document.getElementById('qr'); q.replaceWith(q.cloneNode(true)); true")
            await tab.painted()
            assert await auth_watch.changed(watch) is True
            assert await auth_watch.capture(watch) is None
            # 고정한 노드를 다시 찾지 않는다(같은 선택자로 새 노드가 있어도 그림이 없다).
            assert await tab.eval("document.querySelectorAll('#qr').length") == 1
            assert await auth_watch.capture(watch) is None

            # 문서가 바뀌면 그림이 없다.
            fresh = await auth_watch.snapshot(endpoint, binding=binding, show="#pic")
            assert await auth_watch.capture(fresh) is not None
            old = await tab.loader()
            await tab.eval("location.reload(), true")
            await tab.ready(old)
            assert await auth_watch.changed(fresh) is True
            assert await auth_watch.capture(fresh) is None
            await conn.call("Target.closeTarget", {"targetId": tab.id})
    _run(work())


@pytest.mark.usefixtures("no_image_in_logs")
def test_capture_scales_large_and_heavy_images():
    async def work():
        async with _session() as (conn, endpoint, top):
            # 1200 CSS 픽셀 잡음 캔버스: 한 변이 1024를 넘고, 압축되지 않아 줄여도 처음에는 512KiB를 넘는다.
            for size, scale in (((1400, 1400), 1), ((1400, 1400), 2)):
                tab = await _open_tab(conn, top + "/qr", size=size, scale=scale)
                await tab.eval("""
                    const c = document.createElement('canvas');
                    c.id = 'noise'; c.width = 1200; c.height = 1200;
                    c.style.cssText = 'position:fixed;left:0;top:0;z-index:5';
                    const g = c.getContext('2d'), img = g.createImageData(1200, 1200);
                    for (let i = 0; i < img.data.length; i += 65536)
                        crypto.getRandomValues(img.data.subarray(i, Math.min(i + 65536, img.data.length)));
                    for (let i = 3; i < img.data.length; i += 4) img.data[i] = 255;
                    g.putImageData(img, 0, 0);
                    document.body.append(c);
                    true
                """)
                await tab.painted()
                watch = await auth_watch.snapshot(endpoint, binding=await tab.binding(), show="#noise")
                image = await auth_watch.capture(watch, timeout=15)
                assert image is not None, scale
                width, height = struct.unpack(">II", image[16:24])
                assert auth_watch.MIN_SIDE <= width <= auth_watch.MAX_SIDE and width == height
                assert len(image) <= auth_watch.MAX_IMAGE_BYTES
                await conn.call("Target.closeTarget", {"targetId": tab.id})
    _run(work())


def test_changes_url_popup_close_and_documents():
    async def work():
        async with _session() as (conn, endpoint, top):
            tab = await _open_tab(conn, top + "/qr")
            other = await _open_tab(conn, top + "/other")

            # 조각·pushState·replaceState 주소 변경
            for script in ("location.hash = 'next'", "history.pushState(null, '', '/qr?step=2')",
                           "history.replaceState(null, '', '/qr?step=3')"):
                watch = await auth_watch.snapshot(endpoint, binding=await tab.binding())
                assert watch is not None and await auth_watch.changed(watch) is False
                await tab.eval(script + "; true")
                assert await auth_watch.changed(watch) is True, script

            # 발급 전에 열린 팝업이 닫히는 것은 변화가 아니다.
            before = await _popup(conn, tab)
            watch = await auth_watch.snapshot(endpoint, binding=await tab.binding())
            await conn.call("Target.closeTarget", {"targetId": before})
            await _gone(conn, before)
            assert await auth_watch.changed(watch) is False
            # 발급 뒤 연 팝업은 열려 있는 동안 변화가 아니고 닫히면 변화다.
            after = await _popup(conn, tab)
            assert await auth_watch.changed(watch) is False
            assert await tab.eval("window.popup.close(), true")
            await _gone(conn, after)
            assert await auth_watch.changed(watch) is True

            # 열린 문서 목록: 이동한 탭은 새 문서로, 닫힌 탭은 빠진다.
            first = await auth_watch.open_documents(endpoint)
            assert first is not None
            assert {(tab.id, await tab.loader()), (other.id, await other.loader())} <= first
            watch = await auth_watch.snapshot(endpoint, binding=await tab.binding())
            old = await tab.loader()
            await conn.call("Page.navigate", {"url": top + "/other"}, tab.session)
            await tab.ready(old)
            assert await auth_watch.changed(watch) is True
            second = await auth_watch.open_documents(endpoint)
            assert (tab.id, old) not in second and (tab.id, await tab.loader()) in second

            watch = await auth_watch.snapshot(endpoint, binding=await other.binding())
            assert await auth_watch.changed(watch) is False
            await conn.call("Target.closeTarget", {"targetId": other.id})
            await _gone(conn, other.id)
            assert await auth_watch.changed(watch) is True
            third = await auth_watch.open_documents(endpoint)
            assert third is not None and all(target != other.id for target, _ in third)
            assert await auth_watch.snapshot(endpoint, binding=(other.id, "closed")) is None
    _run(work())


async def _popup(conn, tab):
    known = {t["targetId"] for t in (await conn.call("Target.getTargets"))["targetInfos"]}
    assert await tab.eval("window.popup = window.open('/other', '_blank', 'popup'), !!window.popup", gesture=True)
    async with asyncio.timeout(10):
        while True:
            for info in (await conn.call("Target.getTargets"))["targetInfos"]:
                if info["type"] == "page" and info["targetId"] not in known and info.get("openerId") == tab.id:
                    return info["targetId"]
            await asyncio.sleep(0.02)


async def _gone(conn, target_id):
    async with asyncio.timeout(10):
        while any(t["targetId"] == target_id for t in (await conn.call("Target.getTargets"))["targetInfos"]):
            await asyncio.sleep(0.02)
