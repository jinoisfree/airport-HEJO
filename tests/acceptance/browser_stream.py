"""화면 연속 전송 수락 시험과 성능 측정기(plan.md 6.1·6.2·6.5, AC-01·02·04·05·06·08·11, NFR-01).

실제 Chromium → 플러그인 ASGI 응답까지를 잰다(구간 (가)). 앱 처리·실제 표시 시간은 포함하지 않는다.

측정기 구조
- 합성 페이지(루프백 CDP의 `Fetch`로 `https://example.com/`에 정적 HTML을 넣는다): 스크롤되는 내용은 24px 줄이고 줄마다
  왼쪽에 줄 번호를 24px 흑백 칸 16개의 이진수로 그린다(서버가 만든 정적 마크업, 스크립트가 다시 그리지 않음). 바깥 문서
  스크롤 판과 화면 아래쪽 고정 내부 스크롤 영역(`#pane`) 판이 함께 있다. 위쪽 고정 띠에는 `requestAnimationFrame` 횟수를
  같은 칸으로 그리는 보조 표식이 있고(측정 구간에서만 돌린다) FPS·지연 판정에는 쓰지 않는다. 페이지는 받은 신뢰 wheel의
  deltaY와 좌표를 `wheels`·`points`에 기록한다. 작은 화면 시험은 칸을 두 배(48px)로 그린 변형을 쓴다.
- 해석기: 받은 그림(JPEG·PNG)을 Pillow로 메모리에서 풀어(디스크에 저장하지 않는다) 고정 화면 위치의 한 줄을 읽는다. 칸 중심
  3×3 화소 평균이 흑 ≤64·백 ≥192가 아니면, 또는 줄 안 위·가운데·아래 세 높이의 값이 다르면(줄 경계에 걸림) 판독 실패다.
  판독 실패율이 1%를 넘는 측정은 무효로 실패 처리한다. 휠 이동량은 칸 높이의 배수만 보낸다.
- 전송 어댑터: `HEJO_STREAM_FORMAT`(기본 `frames`)이 `frames`면 `Accept: application/vnd.hejo.screen-frames` 이진 레코드를,
  `ndjson`이면 기준 커밋(d60c05d)의 `Accept: application/x-ndjson`(한 줄 JSON + Base64 그림)을 읽는다. 옛 형식에서는 측정과
  음성 대조만 돌고 새 기능 시험은 건너뛴다. 새 모듈은 함수 안에서만 import한다(옛 서버에서도 이 파일이 import된다).
- 수신 연결은 ASGI 앱을 직접 불러 만든다. 앱의 본문 send는 시험이 그 조각을 꺼낼 때까지 끝나지 않는다(버퍼 없는 랑데부).
  그래서 시험이 읽기를 멈추면 서버의 전송이 그 자리에서 막힌다. 멈춘 순간 이미 전송 중이던 레코드 한 개는 `stale`로 표시한다.
- 시험과 서버(플러그인)는 같은 프로세스·같은 이벤트 루프에서 돈다. CPU 시간·최대 RSS는 `resource.getrusage(RUSAGE_SELF)`의
  측정 전후 값이므로 시험 자신의 수신·POST 비용이 섞인다(그림 해석은 측정 구간이 끝난 뒤에 한다).

브라우저 설정과 단언 스위치
- 브라우저는 `HEJO_TEST_BROWSER`(시험 전용 Chromium)만 쓴다. `HEJO_TEST_BROWSER_FLAGS`(공백 구분)가 있으면 실행 인자에 더한다.
- 기본 설정의 headless shell은 페이지 자체를 초당 12~14번만 그린다(research.md 5절). 이 조건에서는 서버와 무관하게 30fps가
  불가능하므로 AC-01a(≥30fps)·AC-01b(p50 ≤50ms)·AC-04 POST p95 ≤50ms·AC-08a(≥15fps)는 `HEJO_MEASURE_ASSERT=1`일 때만
  단언하고 기본은 수치만 출력한다. 합격선을 낮추는 것이 아니라 측정 조건을 명시하는 것이다. 브라우저 상한을 걷어 낸 측정은
  `HEJO_TEST_BROWSER_FLAGS="--use-angle=metal --enable-gpu --ignore-gpu-blocklist --disable-frame-rate-limit"`로 돌린다.
  출력에는 사용한 옵션과 페이지 rAF 빈도(보조 표식 증가량/초, 브라우저 자체 상한)를 늘 함께 찍는다.
- 그 밖의 정상 구간 단언(DOM 휠 순서·좌표·내부 스크롤 시 바깥 불변·원복·빈 화면 0)과 음성 대조는 늘 단언한다.

실행: `cd plugin && HEJO_TEST_BROWSER=... PYTHONPATH="tests:../tests/acceptance:." .venv/bin/python -B -m pytest
../tests/acceptance/browser_stream.py -s -q -p no:cacheprovider`
"""

import asyncio
import base64
import io
import itertools
import json
import logging
import os
import re
import resource
import secrets
import signal
import struct
import subprocess
import time
import urllib.request
from contextlib import asynccontextmanager, contextmanager
from dataclasses import dataclass
from pathlib import Path
from statistics import median, quantiles
from tempfile import TemporaryDirectory
from time import monotonic

import pytest
from websockets.asyncio.client import connect

from harness import MOUNT_PREFIX, async_test, messages
from hejo_app.head import browser_cdp
from test_browser_direct_handoff import _tab, release_preview, take_preview
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _EXCLUDED_PORTS, _evaluate, _executable

FORMAT = os.environ.get("HEJO_STREAM_FORMAT", "frames")
if FORMAT not in ("frames", "ndjson"):
    raise RuntimeError("HEJO_STREAM_FORMAT은 frames 또는 ndjson")
ASSERT = os.environ.get("HEJO_MEASURE_ASSERT") == "1"
FLAGS = os.environ.get("HEJO_TEST_BROWSER_FLAGS", "").split()
FRAMES_TYPE = "application/vnd.hejo.screen-frames"
NDJSON_TYPE = "application/x-ndjson"
ACCEPT = FRAMES_TYPE if FORMAT == "frames" else NDJSON_TYPE
NEW_ONLY = "옛 형식(HEJO_STREAM_FORMAT=ndjson) 기준 측정에서는 측정·음성 대조만 돌고 새 기능 시험은 건너뛴다"
WHEEL_TIMEOUT = 2.0         # 입력→변화 표본의 시간 초과(초). 넘으면 표본 없이 시간 초과로 센다
PANE_TOP = 312              # 내부 스크롤 영역의 화면 위치(CSS px, 8의 배수라 JPEG 블록 경계와 맞는다)
ROWS = 300
HEAD = "default"            # test_acceptance_delegation.HEAD(시험 환경의 헤드 프로필)
POINTS = {"page": (0.5, 0.3), "pane": (0.5, 0.75)}


def _note(text):
    print(text, flush=True)


# -- 페이지 ----------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Layout:
    scale: int = 1

    @property
    def cell(self) -> int:
        return 24 * self.scale

    @property
    def offset(self) -> int:
        """읽는 줄이 그 판의 맨 위 줄에서 몇 줄 아래인가."""
        return 5 // self.scale

    def line(self, region: str) -> float:
        top = self.cell if region == "outer" else PANE_TOP
        return top + self.offset * self.cell + self.cell / 2

    def row(self, scroll: float) -> float:
        return scroll / self.cell + self.offset


SMALL = Layout(2)
NORMAL = Layout(1)


def _rows(layout: Layout, count: int) -> str:
    cell = layout.cell
    return "".join("<b>" + "".join(f'<i style="left:{cell * k}px"></i>' for k in range(16) if n >> (15 - k) & 1)
                   + "</b>" for n in range(count))


def marker_page(layout: Layout = NORMAL, *, prevent: bool = False) -> bytes:
    """정적 표식 페이지. `prevent`면 휠을 기록만 하고 스크롤하지 않는다(음성 대조 ①)."""
    cell = layout.cell
    strip = "".join(f'<i style="left:{cell * k}px"></i>' for k in range(16))
    listen = "{capture:true, passive:false}" if prevent else "{capture:true, passive:true}"
    stop = "e.preventDefault();" if prevent else ""
    return f"""<!doctype html><html><head><style>
html,body{{margin:0;padding:0;background:#fff;scrollbar-width:none}}
body{{padding-top:{cell}px}}
b{{display:block;position:relative;height:{cell}px}}
i{{position:absolute;top:0;width:{cell}px;height:{cell}px;background:#000}}
#strip{{position:fixed;left:0;top:0;width:100%;height:{cell}px;background:#fff;z-index:3}}
#strip i{{visibility:hidden}} #strip i.on{{visibility:visible}}
#pane{{position:fixed;left:0;right:0;top:{PANE_TOP}px;bottom:0;overflow:auto;background:#fff;scrollbar-width:none;
overscroll-behavior:contain;z-index:2}}
</style></head><body><div id=strip>{strip}</div><div id=outer>{_rows(layout, ROWS)}</div>
<div id=pane>{_rows(layout, ROWS)}</div>
<script>
window.wheels = []; window.points = []; window.stamps = []; window.clicks = 0; window.keys = 0; window.raf = 0;
addEventListener('wheel', e => {{ if (e.isTrusted) {{ wheels.push(e.deltaY);
  stamps.push([performance.timeOrigin + e.timeStamp, Date.now()]);
  points.push([e.clientX, e.clientY, innerWidth, innerHeight]); {stop} }} }}, {listen});
addEventListener('click', e => {{ if (e.isTrusted) clicks++; }}, true);
addEventListener('keydown', e => {{ if (e.isTrusted) keys++; }}, true);
const cells = Array.from(document.querySelectorAll('#strip i'));
let running = false;
function tick() {{ if (!running) return; raf++;
  for (let k = 0; k < 16; k++) cells[k].className = (raf >> (15 - k)) & 1 ? 'on' : '';
  requestAnimationFrame(tick); }}
window.rafStart = () => {{ if (!running) {{ running = true; requestAnimationFrame(tick); }} return true; }};
window.rafStop = () => {{ running = false; return true; }};
</script></body></html>""".encode()


def frames_page(origin: str) -> tuple[bytes, dict[str, bytes]]:
    """같은 문서 안의 두 같은 출처 iframe(시나리오 15). 각 iframe이 자기 wheel을 기록한다.
    `srcdoc`(about:srcdoc)는 서버의 문서 출처 확인을 통과하지 못해 초점 경로를 만들 수 없으므로 같은 출처 주소로 넣는다."""
    inner = ('<!doctype html><body style="margin:0;height:5000px"><input id=f style="caret-color:transparent">'
             "<script>window.wheels=[];addEventListener('wheel',e=>{if(e.isTrusted)wheels.push(e.deltaY)},"
             "{passive:true})</script></body>").encode()
    top = (f'<!doctype html><style>body{{margin:0}} iframe{{position:absolute;top:0;width:400px;height:600px;'
           f'border:0}}</style><iframe id=A style="left:0" src="{origin}frame-a"></iframe>'
           f'<iframe id=B style="left:400px" src="{origin}frame-b"></iframe>').encode()
    return top, {origin + "frame-a": inner, origin + "frame-b": inner}


# -- 해석기 ----------------------------------------------------------------------------------------------------
def decode(image: bytes, view, layout: Layout, why: dict | None = None) -> dict:
    """그림 한 장에서 바깥·내부 내용 위치(줄 번호)와 보조 표식(rAF 횟수). 읽지 못하면 그 값은 None이고
    `why`가 주어지면 영역별 원인(`mid`: 흑백 사이 밝기, `boundary`: 줄 경계에 걸림)을 적는다."""
    from PIL import Image

    with Image.open(io.BytesIO(image)) as picture:
        if picture.format == "JPEG":
            picture.draft("L", picture.size)
        gray = picture.convert("L")
    sx, sy = gray.width / view[0], gray.height / view[1]
    pixels = gray.load()
    w, h = gray.width, gray.height

    def mean(x: float, y: float) -> float:
        cx, cy = round(x * sx), round(y * sy)
        total = 0
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                total += pixels[min(max(cx + dx, 0), w - 1), min(max(cy + dy, 0), h - 1)]
        return total / 9

    def number(name: str, y: float, offsets) -> int | None:
        values = set()
        for dy in offsets:
            value = 0
            for k in range(16):
                level = mean(layout.cell * k + layout.cell / 2, y + dy)
                if level <= 64:
                    bit = 1
                elif level >= 192:
                    bit = 0
                else:
                    if why is not None:
                        why[name] = f"mid({round(level)})"
                    return None
                value = value << 1 | bit
            values.add(value)
        if len(values) != 1:
            if why is not None:
                why[name] = f"boundary{sorted(values)}"
            return None
        return values.pop()

    third = layout.cell / 3
    return {"outer": number("outer", layout.line("outer"), (-third, 0, third)),
            "pane": number("pane", layout.line("pane"), (-third, 0, third)),
            "raf": number("raf", layout.cell / 2, (0,))}


# -- 브라우저 ----------------------------------------------------------------------------------------------------
@contextmanager
def _browser(executable, profile):
    """test_secure_input_browser._browser와 같은 인자에 `HEJO_TEST_BROWSER_FLAGS`만 더한다(그 파일은 고치지 않는다)."""
    env = {key: os.environ[key] for key in ("HOME", "HERMES_HOME", "PATH")}
    env["TMPDIR"] = str(profile.parent)
    args = [
        str(executable), f"--user-data-dir={profile}", "--remote-debugging-port=0",
        "--remote-debugging-address=127.0.0.1", "--headless=new", "--site-per-process",
        "--enable-automation", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", "--disable-component-update", "--disable-sync",
        "--disable-extensions", "--no-proxy-server", "--use-mock-keychain",
        "--password-store=basic", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1",
        *FLAGS, "about:blank",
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


@asynccontextmanager
async def launch(page: bytes):
    """외부 통신을 막은 새 시험 프로필에 합성 페이지를 연다(test_browser_direct_handoff.existing_tab과 같고 옵션만 더함)."""
    executable = _executable()
    with TemporaryDirectory(dir="/tmp") as directory:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            path = profile / "DevToolsActivePort"
            async with asyncio.timeout(15):
                while not path.exists() or len(lines := path.read_text().splitlines()) != 2:
                    assert proc.poll() is None
                    await asyncio.sleep(0.02)
            port, path = lines
            assert int(port) not in _EXCLUDED_PORTS and path.startswith("/devtools/browser/")
            address = f"127.0.0.1:{int(port)}"
            async with connect(f"ws://{address}{path}", proxy=None, max_size=None) as ws:
                conn = browser_cdp._Conn(ws)
                async with asyncio.timeout(10):
                    processes = (await conn.call("SystemInfo.getProcessInfo"))["processInfo"]
                    assert [p["id"] for p in processes if p["type"] == "browser"] == [proc.pid]
                    session, binding = await _tab(conn, page)
                yield conn, session, f"http://{address}", binding


async def navigate(conn, session, url: str, page: bytes, resources: dict[str, bytes] | None = None) -> None:
    """같은 탭을 새 문서로 옮긴다(`Fetch`로 정적 HTML을 넣는다. 외부 통신 없음). `resources`는 그 문서가 부르는
    같은 출처 하위 문서(주소 → HTML)다."""
    pending = {url: page, **(resources or {})}
    await conn._ws.send(json.dumps({"id": -(secrets.randbelow(10 ** 6) + 10), "method": "Page.navigate",
                                    "sessionId": session, "params": {"url": url}}))
    async with asyncio.timeout(10):
        while pending:
            event = json.loads(await conn._ws.recv())
            if event.get("method") != "Fetch.requestPaused" or event.get("sessionId") != session:
                continue
            requested = event["params"]["request"]["url"]
            assert requested in pending, requested
            await conn._ws.send(json.dumps({"id": -(secrets.randbelow(10 ** 6) + 10), "sessionId": session,
                                            "method": "Fetch.fulfillRequest", "params": {
                "requestId": event["params"]["requestId"], "responseCode": 200,
                "responseHeaders": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}],
                "body": base64.b64encode(pending.pop(requested)).decode()}}))
        while not await _evaluate(conn, session, f"location.href==={json.dumps(url)} && document.readyState==='complete'"):
            await asyncio.sleep(0.02)


# -- 수신 연결(전송 어댑터) --------------------------------------------------------------------------------------
@dataclass
class Rec:
    t: float                # 시험이 이 레코드의 마지막 조각을 꺼낸 시각(monotonic)
    kind: str               # display / verified / pointer / state
    header: dict
    image: bytes
    size: int               # 전송 바이트
    stale: bool = False     # 읽기를 멈춘 순간 이미 전송 중이던 레코드


def _ndjson_record(line: bytes, now: float, stale: bool) -> Rec:
    obj = json.loads(line)
    encoded = obj.get("frame") or obj.get("png")
    image = base64.b64decode(encoded) if encoded else b""
    header = {k: v for k, v in obj.items() if k not in ("frame", "png")}
    kind = ("verified" if obj.get("frame_id") else "display") if image else "state"
    return Rec(now, kind, header, image, len(line) + 1, stale)


class Wire:
    """GET 하나를 ASGI로 직접 불러 레코드를 읽는다. 본문 send는 시험이 꺼낼 때까지 끝나지 않는다(버퍼 없음)."""

    def __init__(self, app, path: str, *, control: str | None = None, small: bool = False,
                 accept: str | None = None, headers: dict | None = None):
        self.app, self.path = app, path
        self.headers = {"accept": accept or ACCEPT}
        if control:
            self.headers["x-hejo-control"] = control
        if small:
            self.headers["x-hejo-screen-size"] = "small"
        self.headers.update(headers or {})
        self.records: list[Rec] = []
        self.bytes = 0
        self.raw = b""
        self.status: int | None = None
        self.content_type = ""
        self.ended = False
        self.opened = 0.0
        self._buffer = b""
        self._queue: asyncio.Queue = asyncio.Queue(maxsize=1)
        self._flowing = asyncio.Event()
        self._flowing.set()
        self._changed = asyncio.Event()
        self._disconnect = asyncio.Event()
        self._finished = asyncio.Event()
        self._task = self._reader = None

    async def __aenter__(self):
        await self.start()
        return self

    async def __aexit__(self, *exc):
        await self.close()

    @property
    def mode(self) -> str:
        if self.content_type.startswith(FRAMES_TYPE):
            return "frames"
        if self.content_type.startswith(NDJSON_TYPE):
            return "ndjson"
        return "raw"

    async def start(self) -> None:
        headers = [(b"host", b"127.0.0.1:9119")] + [(k.encode(), v.encode()) for k, v in self.headers.items()]
        scope = {
            "type": "http", "asgi": {"version": "3.0", "spec_version": "2.3"}, "http_version": "1.1",
            "method": "GET", "scheme": "http", "path": self.path, "raw_path": self.path.encode(), "root_path": "",
            "query_string": b"", "headers": headers, "client": ("127.0.0.1", 50000), "server": ("127.0.0.1", 9119),
        }
        requested = False
        started = asyncio.get_running_loop().create_future()

        async def receive():
            nonlocal requested
            if not requested:
                requested = True
                return {"type": "http.request", "body": b"", "more_body": False}
            await self._disconnect.wait()
            return {"type": "http.disconnect"}

        async def send(message):
            if message["type"] == "http.response.start":
                if not started.done():
                    started.set_result(message)
                return
            if message["type"] == "http.response.body":
                if self._disconnect.is_set():
                    raise OSError("closed")
                await self._queue.put(message)
                await self._queue.join()

        async def run():
            try:
                await self.app(scope, receive, send)
            finally:
                self._finished.set()
                if not started.done():
                    started.set_exception(AssertionError("응답 시작이 없다"))

        self.opened = monotonic()
        self._task = asyncio.create_task(run())
        self._reader = asyncio.create_task(self._pump())
        message = await asyncio.wait_for(started, 20)
        self.status = message["status"]
        for key, value in message["headers"]:
            if key.decode().lower() == "content-type":
                self.content_type = value.decode().lower()

    async def _pump(self) -> None:
        try:
            while True:
                getter = asyncio.ensure_future(self._queue.get())
                finished = asyncio.ensure_future(self._finished.wait())
                try:
                    await asyncio.wait({getter, finished}, return_when=asyncio.FIRST_COMPLETED)
                finally:
                    finished.cancel()
                if not getter.done():
                    getter.cancel()
                    break
                message = getter.result()
                stale = not self._flowing.is_set()
                if stale:
                    await self._flowing.wait()
                now = monotonic()
                self._queue.task_done()
                self._feed(message.get("body", b""), now, stale)
                if not message.get("more_body", False):
                    break
        finally:
            self.ended = True
            self._pulse()

    def _pulse(self) -> None:
        changed, self._changed = self._changed, asyncio.Event()
        changed.set()

    def _feed(self, data: bytes, now: float, stale: bool) -> None:
        self.bytes += len(data)
        mode = self.mode
        if mode == "raw":
            self.raw += data
            return
        self._buffer += data
        if mode == "frames":
            while len(self._buffer) >= 4:
                size = struct.unpack(">I", self._buffer[:4])[0]
                assert 1 <= size <= 65536, "레코드 헤더 길이 범위 밖"
                if len(self._buffer) < 8 + size:
                    break
                length = struct.unpack(">I", self._buffer[4 + size:8 + size])[0]
                if len(self._buffer) < 8 + size + length:
                    break
                header = json.loads(self._buffer[4:4 + size])
                body = bytes(self._buffer[8 + size:8 + size + length])
                self._buffer = self._buffer[8 + size + length:]
                assert header.get("kind") in ("display", "verified", "pointer", "state"), header
                self.records.append(Rec(now, header["kind"], header, body, 8 + size + length, stale))
                stale = False
        else:
            while b"\n" in self._buffer:
                line, self._buffer = self._buffer.split(b"\n", 1)
                if line.strip():
                    self.records.append(_ndjson_record(line, now, stale))
                    stale = False
        self._pulse()

    def pause(self) -> None:
        self._flowing.clear()

    def resume(self) -> None:
        self._flowing.set()

    async def wait_for(self, predicate, timeout: float, start: int = 0) -> tuple[int, Rec]:
        loop = asyncio.get_running_loop()
        deadline = loop.time() + timeout
        index = start
        while True:
            while index < len(self.records):
                if predicate(self.records[index]):
                    return index, self.records[index]
                index += 1
            if self.ended:
                raise AssertionError(f"연결이 끝났다: status={self.status} kinds={self.kinds()}")
            changed = self._changed
            remaining = deadline - loop.time()
            if remaining <= 0:
                raise AssertionError(f"기다린 레코드가 오지 않았다: kinds={self.kinds()}")
            try:
                await asyncio.wait_for(changed.wait(), remaining)
            except TimeoutError:
                pass

    def kinds(self, start: int = 0) -> list[str]:
        return [r.kind for r in self.records[start:]]

    def json(self):
        return json.loads(self.raw)

    async def close(self) -> None:
        if self._task is None:
            return
        self._disconnect.set()
        self._flowing.set()
        try:
            await asyncio.wait_for(asyncio.shield(self._task), 6)
        except (TimeoutError, asyncio.CancelledError):
            self._task.cancel()
            await asyncio.gather(self._task, return_exceptions=True)
        except Exception:  # noqa: BLE001 - 응답 처리 중 오류는 여기서 묻지 않는다
            pass
        self._reader.cancel()
        await asyncio.gather(self._reader, return_exceptions=True)
        self._task = None


def picture(rec: Rec) -> bool:
    return bool(rec.image)


def heartbeat(rec: Rec) -> bool:
    return rec.kind == "state" and rec.header == {"kind": "state"}


@dataclass
class Target:
    """화면 하나(일반 확대 또는 도움 화면)의 읽기·쓰기 경로와 제어 증명."""

    env: object
    conn: object
    session: str
    read: str
    write: str
    kind: str                # preview / help
    control: str | None
    view: tuple
    layout: Layout = NORMAL

    def wire(self, **options) -> Wire:
        options.setdefault("control", self.control)
        return Wire(self.env.app, MOUNT_PREFIX + self.read, **options)

    async def post(self, path: str, body: dict, control: str | None = "same"):
        control = self.control if control == "same" else control
        headers = {"X-Hejo-Control": control} if control else None
        return await self.env.request("POST", path, body=body, headers=headers)

    async def js(self, expression: str):
        return await _evaluate(self.conn, self.session, expression)


async def drive(t: Target, token: str, start: int, deltas, point, *, rate: float = 60, on_sent=None):
    """60Hz 일정으로 휠 POST를 순서대로 보낸다(앞 응답을 받은 뒤 다음 요청. 앱과 같다)."""
    sent, posts, statuses = [], [], []
    began = monotonic()
    for i, delta in enumerate(deltas):
        await asyncio.sleep(max(0.0, began + i / rate - monotonic()))
        body = dict(scroll_id=token, scroll_seq=start + i + 1, scroll=delta, x=point[0], y=point[1])
        sent.append(monotonic())
        response = await t.post(t.write, body)
        posts.append(monotonic() - sent[-1])
        statuses.append(response.status_code)
        if on_sent is not None:
            on_sent(i)
    return sent, posts, statuses


async def reset_page(t: Target, point=None) -> None:
    if point is not None:
        # Chromium은 앞선 휠 제스처의 스크롤 대상을 다음 휠 하나에 그대로 쓰는 경우가 있다(휠 래칭. 시험이 CDP로 직접 보내도
        # 재현된다). 측정 휠이 엉뚱한 영역으로 가지 않도록 시험이 측정 위치에 휠 두 번을 직접 보내 래칭을 옮긴 뒤 위치를 되돌린다.
        x, y = point[0] * t.view[0], point[1] * t.view[1]
        await t.conn.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y}, t.session)
        for delta in (t.layout.cell, -t.layout.cell):
            await t.conn.call("Input.dispatchMouseEvent", {"type": "mouseWheel", "x": x, "y": y, "deltaX": 0,
                                                           "deltaY": delta}, t.session)
            await asyncio.sleep(0.15)
        await asyncio.sleep(0.3)
    assert await t.js("rafStop(), scrollTo(0, 0), pane.scrollTop = 0, "
                      "wheels.length = points.length = stamps.length = 0, clicks = keys = 0, true")


async def settle_dom(t: Target, quiet: float = 0.3, limit: float = 5.0) -> list:
    """DOM 휠 기록이 `quiet` 동안 늘지 않을 때까지 기다린 뒤 그 기록."""
    deadline = monotonic() + limit
    wheels = await t.js("wheels")
    changed = monotonic()
    while monotonic() < deadline and monotonic() - changed < quiet:
        await asyncio.sleep(0.05)
        current = await t.js("wheels")
        if current != wheels:
            wheels, changed = current, monotonic()
    return wheels


def grouped(dom, sent) -> bool:
    """DOM 휠이 보낸 휠의 연속 구간 합으로 정확히 나뉘는가(누락·중복·역순 없음).

    Chromium은 렌더러가 아직 처리하지 못한 연속 wheel 이벤트를 하나로 합쳐(이동량 합) 페이지에 전달한다. 같은 연결에서
    CDP로 직접 보내도 같다(시험 브라우저에서 확인). 그래서 페이지 그리기 빈도보다 빠른 휠에서는 DOM 이벤트 수가 보낸 수보다
    적을 수 있고, 이 경우 순서와 합계로 판정한다. 합쳐진 수는 결과에 `coalesced`로 따로 보고한다."""
    index = 0
    for value in dom:
        total, start = 0, index
        while index < len(sent) and (index == start or total != value):
            total += sent[index]
            index += 1
            if total == value:
                break
        if total != value:
            return False
    return index == len(sent)


async def ready(wire: Wire, *, timeout: float = 15) -> tuple[int, Rec]:
    """증명(`scroll_id`)이 붙은 첫 그림."""
    return await wire.wait_for(lambda r: picture(r) and "scroll_id" in r.header, timeout)


async def newest_verified(wire: Wire, after: float, timeout: float = 6) -> Rec:
    """`after` 뒤에 받은 입력 가능 화면 가운데 그 뒤로 다른 그림이 오지 않은 가장 새 것(앱도 이것으로 누른다).
    서버는 새 표시 그림을 보내면 이전 frame_id를 폐기하므로 그보다 오래된 verified로 누르면 409가 맞다."""
    deadline = monotonic() + timeout
    while True:
        last = max((i for i, r in enumerate(wire.records) if picture(r)), default=-1)
        if last >= 0 and wire.records[last].kind == "verified" and wire.records[last].t > after:
            return wire.records[last]
        remaining = deadline - monotonic()
        assert remaining > 0, f"입력 가능 화면이 오지 않았다: kinds={wire.kinds()}"
        await wire.wait_for(lambda r: r.kind == "verified" and r.t > after, remaining, start=last + 1)


def _p(values, q: float) -> float | None:
    if not values:
        return None
    if len(values) == 1:
        return values[0]
    return quantiles(values, n=100, method="inclusive")[round(q * 100) - 1] if q < 1 else max(values)


def _ms(value):
    return None if value is None else round(value * 1000, 1)


def analyze(wire: Wire, sent, deltas, layout: Layout, region: str, view) -> dict:
    """측정 구간(첫 휠 전송부터)의 그림을 해석해 지표를 만든다. 해석은 측정이 끝난 뒤에 한다."""
    pics = [r for r in wire.records if picture(r)]
    before = [r for r in pics if r.t < sent[0]]
    window = [r for r in pics if r.t >= sent[0]]
    reads = {}

    def read(r):
        if id(r) not in reads:
            reads[id(r)] = decode(r.image, view, layout)
        return reads[id(r)]

    base = None
    base_outer = None
    for r in reversed(before):
        base, base_outer = read(r)[region], read(r)["outer"]
        if base is not None:
            break
    failures = sum(read(r)[region] is None for r in window) + (base is None)
    total = len(window) + 1
    details = []
    for r in window:
        if read(r)[region] is None:
            why = {}
            decode(r.image, view, layout, why)
            details.append(f"{r.kind}@{round((r.t - sent[0]) * 1000)}ms:{why.get(region)}")
    if base is None:
        details.append("base")
    track = [(r.t, read(r)[region]) for r in window if read(r)[region] is not None]

    expected, position = [], base if base is not None else 0
    for delta in deltas:
        position += delta // layout.cell
        expected.append(position)
    final = expected[-1] if expected else base
    end = next((t for t, p in track if p == final and t >= sent[-1]), track[-1][0] if track else sent[-1])

    changes, previous = [], base
    for t, p in track:
        if p != previous:
            changes.append(t)
            previous = p
    gaps = [b - a for a, b in zip([sent[0]] + changes, changes)]

    latencies, timeouts, reached = [], 0, 0
    for i, delta in enumerate(deltas):
        direction = 1 if delta > 0 else -1
        j = max(reached, next((k for k, (t, _) in enumerate(track) if t >= sent[i]), len(track)))
        hit = next((k for k in range(j, len(track)) if (track[k][1] - expected[i]) * direction >= 0), None)
        if hit is not None and track[hit][0] - sent[i] <= WHEEL_TIMEOUT:
            latencies.append(track[hit][0] - sent[i])
            reached = hit
        else:
            timeouts += 1

    moving = [r for r in wire.records if sent[0] <= r.t <= end]
    blanks = sum(1 for r in moving if not picture(r) and r.kind != "pointer" and not heartbeat(r))
    displays = [r.t for r in window if r.kind == "display"] if wire.mode == "frames" else [r.t for r in window]
    strip = [(r.t, read(r)["raf"]) for r in window if read(r)["raf"] is not None]
    strip_rate = None
    if len(strip) >= 2 and strip[-1][0] > strip[0][0]:
        strip_rate = (strip[-1][1] - strip[0][1]) / (strip[-1][0] - strip[0][0])
    outer_moved = None
    if region == "pane":
        outer = {read(r)["outer"] for r in window if read(r)["outer"] is not None}
        outer_moved = bool(outer - {base_outer})
    span = (changes[-1] - sent[0]) if changes else 0.0
    return {
        "base": base, "final": final, "pictures": len(window), "changed": len(changes),
        "fps": round(len(changes) / span, 2) if span > 0 else 0.0,
        "max_gap_ms": _ms(max(gaps)) if gaps else None,
        "latency_p50_ms": _ms(median(latencies)) if latencies else None,
        "latency_p95_ms": _ms(_p(latencies, 0.95)), "samples": len(latencies), "timeouts": timeouts,
        "blanks": blanks, "heartbeats": sum(1 for r in moving if heartbeat(r)),
        "capture_interval_p50_ms": _ms(median([b - a for a, b in zip(displays, displays[1:])]))
        if len(displays) > 1 else None,
        "strip_raf_per_s": round(strip_rate, 1) if strip_rate is not None else None,
        "read_failures": failures, "reads": total, "failure_rate": round(failures / total, 4),
        "read_failure_details": details[:10],
        "outer_moved": outer_moved,
        "verified_in_motion": sum(1 for r in wire.records if r.kind == "verified" and sent[0] <= r.t <= sent[-1]),
        "display_with_frame_id": sum(1 for r in window if r.kind == "display" and "frame_id" in r.header),
    }


async def measure_scroll(t: Target, mode: str, *, deltas=None, raf: bool = True, label: str = "") -> dict:
    """시나리오 1(page)·2(pane): 60Hz 휠 위아래. 단언할 문제는 result["problems"]에 모으고 수치는 늘 돌려준다."""
    layout = t.layout
    deltas = deltas or [layout.cell] * 60 + [-layout.cell] * 60
    region = "outer" if mode == "page" else "pane"
    point = POINTS[mode]
    await reset_page(t, point)
    problems = []
    async with t.wire() as wire:
        assert wire.status == 200, wire.raw
        assert wire.mode == FORMAT, wire.content_type
        _, first = await ready(wire)
        first_ms = _ms(first.t - wire.opened)
        token, seq = first.header["scroll_id"], first.header["scroll_seq"]
        if raf:
            assert await t.js("rafStart()")
        raf0 = await t.js("[raf, performance.now()]")
        usage0, bytes0 = resource.getrusage(resource.RUSAGE_SELF), wire.bytes
        sent, posts, statuses = await drive(t, token, seq, deltas, point)
        await settle_dom(t)
        await asyncio.sleep(0.3)
        usage1, bytes1 = resource.getrusage(resource.RUSAGE_SELF), wire.bytes
        raf1 = await t.js("[raf, performance.now()]")
        assert await t.js("rafStop()")
    wheels, points, page_y, pane_y = await t.js("[wheels, points, scrollY, pane.scrollTop]")
    result = analyze(wire, sent, deltas, layout, region, t.view)
    result.update({
        "label": label or f"{t.kind}/{mode}", "format": FORMAT, "flags": " ".join(FLAGS) or "(기본)",
        "image": t.kind, "mode": mode, "wheels": len(deltas),
        "wheel_rate_hz": round((len(sent) - 1) / (sent[-1] - sent[0]), 1) if len(sent) > 1 else None,
        "first_ms": first_ms,
        "post_p50_ms": _ms(median(posts)), "post_p95_ms": _ms(_p(posts, 0.95)),
        "bytes": bytes1 - bytes0,
        "cpu_s": round((usage1.ru_utime + usage1.ru_stime) - (usage0.ru_utime + usage0.ru_stime), 3),
        "maxrss_mb": round(usage1.ru_maxrss / 2 ** 20, 1), "maxrss_delta_mb": round((usage1.ru_maxrss - usage0.ru_maxrss) / 2 ** 20, 2),
        "page_raf_per_s": round((raf1[0] - raf0[0]) / ((raf1[1] - raf0[1]) / 1000), 1) if raf else 0.0,
        "statuses": sorted(set(statuses)), "dom_events": len(wheels), "coalesced": len(deltas) - len(wheels),
    })
    if any(s != 200 for s in statuses):
        problems.append(f"정상 구간 휠 응답 {statuses}")
    if not grouped(wheels, deltas):
        problems.append(f"DOM 휠 누락·중복·역순: 보낸 {len(deltas)} 받은 {wheels}")
    if any(abs(x - point[0] * w) > 1 or abs(y - point[1] * h) > 1 for x, y, w, h in points):
        problems.append("휠 좌표가 ±1px 밖")
    if region == "pane":
        if page_y != 0:
            problems.append(f"내부 스크롤 중 바깥 문서가 움직임 scrollY={page_y}")
        if result["outer_moved"]:
            problems.append("내부 스크롤 중 바깥 내용 위치 표식이 바뀜")
    if pane_y != 0 or (region == "outer" and page_y != 0):
        problems.append(f"스크롤 종료 뒤 원위치 아님 pane={pane_y} page={page_y}")
    if result["blanks"]:
        problems.append(f"스크롤 중 빈 화면 {result['blanks']}")
    if result["failure_rate"] > 0.01:
        problems.append(f"판독 실패율 {result['failure_rate']:.2%} > 1% (측정 무효)")
    if FORMAT == "frames" and result["display_with_frame_id"]:
        problems.append("display 레코드에 frame_id")
    result["problems"] = problems
    _report(result)
    return result


def _report(r: dict) -> None:
    _note(f"[측정] {r['label']} format={r['format']} flags={r['flags']} wheels={r.get('wheels')}@{r.get('wheel_rate_hz')}Hz "
          f"first={r.get('first_ms')}ms changed={r['changed']}/{r['pictures']} fps={r['fps']} "
          f"page_raf={r.get('page_raf_per_s')}/s strip_raf={r['strip_raf_per_s']}/s "
          f"capture_p50={r['capture_interval_p50_ms']}ms max_gap={r['max_gap_ms']}ms "
          f"latency_p50/p95={r['latency_p50_ms']}/{r['latency_p95_ms']}ms samples={r['samples']} timeouts={r['timeouts']} "
          f"blanks={r['blanks']} dom_events={r.get('dom_events')}(합쳐짐 {r.get('coalesced')}) post_p50/p95={r.get('post_p50_ms')}/{r.get('post_p95_ms')}ms bytes={r.get('bytes')} "
          f"cpu={r.get('cpu_s')}s maxrss={r.get('maxrss_mb')}MB(+{r.get('maxrss_delta_mb')}) "
          f"read_fail={r['read_failures']}/{r['reads']}{r['read_failure_details'] or ''} (시험·서버 같은 프로세스)")


def _emit(test: str, payload) -> None:
    _note("HEJO_MEASURE " + json.dumps({"test": test, "format": FORMAT, "flags": " ".join(FLAGS) or "(기본)",
                                        "assert": ASSERT, "results": payload}, ensure_ascii=False))


def _check_targets(results) -> list[str]:
    """AC-01a·b(스위치가 켜졌을 때만)."""
    problems = []
    if not ASSERT:
        return problems
    for r in results:
        if r["fps"] < 30:
            problems.append(f"AC-01a {r['label']} fps {r['fps']} < 30")
        if r["latency_p50_ms"] is None or r["latency_p50_ms"] > 50:
            problems.append(f"AC-01b {r['label']} p50 {r['latency_p50_ms']}ms > 50")
    return problems


# -- 공통 준비 ----------------------------------------------------------------------------------------------------
@pytest.fixture
def isolated(tmp_path, monkeypatch):
    """HOME·HERMES_HOME을 임시 폴더로 돌리고 플러그인 전역 상태를 비운다(수락 폴더에는 conftest가 없다)."""
    from hejo_app import runtime

    home = tmp_path / "home"
    home.mkdir()
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    runtime.reset()
    yield root
    runtime.reset()


async def _preview_path(env, topic) -> str:
    [delivery] = [m["delivery_id"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
    return f"/topics/{topic}/deliveries/{delivery}/browser-preview"


def _new_only():
    if FORMAT != "frames":
        pytest.skip(NEW_ONLY)


async def _release(env, preview) -> None:
    """반환. 이미 권한이 없어진 경우(대상 변경)도 머리를 지우고 넘어간다."""
    response = await env.post(preview + "/control", {"action": "release"})
    assert response.status_code in (200, 409), response.text
    env.client.headers.pop("X-Hejo-Control", None)


# -- B. 측정 ------------------------------------------------------------------------------------------------------
@async_test
async def test_measure_scroll(isolated, monkeypatch):
    """시나리오 1·2: 일반 확대(제어 중)와 도움 화면 각각 바깥 문서·내부 영역 60Hz 휠 120회."""
    root = isolated
    results = []
    async with launch(marker_page()) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call, env, topic):
            preview = await _preview_path(env, topic)
            await take_preview(env, preview)
            target = Target(env, conn, session, preview, preview + "/input", "preview",
                            env.client.headers["X-Hejo-Control"], view)
            for mode in ("page", "pane"):
                results.append(await measure_scroll(target, mode))
            await release_preview(env, preview)

            async def help_user(env, topic):
                [item] = env.runtime.service.secure_inputs.list(topic)
                path = "/secure-inputs/" + item["id"]
                control = secrets.token_hex(32)
                env.client.headers["X-Hejo-Control"] = control
                help_target = Target(env, conn, session, path + "/screen", path + "/screen", "help", control, view)
                for mode in ("page", "pane"):
                    results.append(await measure_scroll(help_target, mode))
                # 연결 종료 때 늦게 끝난 캡처는 무효이므로 현재 화면으로 완료 권한을 확인한다.
                current = await env.ok(await env.get(path + "/screen"))
                assert current.get("frame_id"), current.get("state")
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                del env.client.headers["X-Hejo-Control"]

            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
    _emit("measure_scroll", results)
    problems = [f"{r['label']}: {p}" for r in results for p in r["problems"]] + _check_targets(results)
    assert not problems, problems


@async_test
async def test_negative_controls(isolated, monkeypatch):
    """측정기 자체 시험: ① preventDefault 페이지 → 변경 0·지연 표본 0, ② 내용이 멈추고 보조 표식만 바뀜 → 변경 0.
    ③(내부 영역만 스크롤 → 바깥 표식 불변)은 test_measure_scroll의 pane 측정에서 늘 단언한다."""
    root = isolated
    async with launch(marker_page(prevent=True)) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call, env, topic):
            preview = await _preview_path(env, topic)
            await take_preview(env, preview)
            t = Target(env, conn, session, preview, preview + "/input", "preview",
                       env.client.headers["X-Hejo-Control"], view)
            deltas = [24] * 30
            prevented = await measure_scroll(t, "pane", deltas=deltas, label="음성대조①/preventDefault")
            wheels, pane = await t.js("[wheels, pane.scrollTop]")

            await reset_page(t)
            async with t.wire() as wire:
                await ready(wire)
                start = len(wire.records)
                assert await t.js("rafStart()")
                began = monotonic()
                await asyncio.sleep(2)
                assert await t.js("rafStop()")
            frozen = [r for r in wire.records[start:] if picture(r)]
            reads = [decode(r.image, view, NORMAL) for r in frozen]
            contents = [(d["outer"], d["pane"]) for d in reads]
            failures = sum(None in c for c in contents)
            changed = sum(1 for a, b in zip(contents, contents[1:]) if None not in a and None not in b and a != b)
            strip = [d["raf"] for d in reads if d["raf"] is not None]
            still = {"label": "음성대조②/정지+보조표식", "pictures": len(frozen), "changed": changed,
                     "strip_first": strip[0] if strip else None, "strip_last": strip[-1] if strip else None,
                     "read_failures": failures, "seconds": round(monotonic() - began, 2)}
            _note(f"[음성대조②] {still}")
            await release_preview(env, preview)
    _emit("negative_controls", [prevented, still])
    assert grouped(wheels, deltas) and pane == 0, (wheels, pane)
    assert prevented["changed"] == 0 and prevented["samples"] == 0 and prevented["timeouts"] == len(deltas), prevented
    assert prevented["failure_rate"] <= 0.01, prevented
    # 그림이 실제로 오고 보조 표식이 움직였는데도 내용 위치는 그대로여야 한다.
    assert len(frozen) >= 5 and strip and strip[-1] > strip[0], still
    assert changed == 0 and failures <= 0.01 * max(1, len(frozen)), still


# -- C. 안전 ------------------------------------------------------------------------------------------------------
@async_test
async def test_scroll_safety(isolated, monkeypatch):
    """AC-05a, AC-06a·b·c(시나리오 4), 시나리오 5, AC-04, AC-02."""
    _new_only()
    root = isolated
    out = {}
    async with launch(marker_page()) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call, env, topic):
            preview = await _preview_path(env, topic)
            await take_preview(env, preview)
            t = Target(env, conn, session, preview, preview + "/input", "preview",
                       env.client.headers["X-Hejo-Control"], view)
            point = POINTS["pane"]

            # AC-05a: 중복·역순·건너뛴 순번은 409이고 DOM에 닿지 않는다.
            await reset_page(t)
            async with t.wire() as wire:
                _, first = await ready(wire)
                token = first.header["scroll_id"]
                plan = [(1, 24, 200), (2, 48, 200), (2, 72, 409), (1, 96, 409), (4, 120, 409)]
                codes = []
                for seq, delta, _ in plan:
                    body = dict(scroll_id=token, scroll_seq=seq, scroll=delta, x=point[0], y=point[1])
                    codes.append((await t.post(t.write, body)).status_code)
                    await asyncio.sleep(0.15)   # 페이지가 휠을 합치지 않게 한 프레임 이상 띄운다
                dom = await settle_dom(t)
            out["AC-05a"] = {"codes": codes, "dom": dom}
            _note(f"[AC-05a] {out['AC-05a']}")
            assert codes == [code for _, _, code in plan], codes
            assert dom == [24, 48], dom

            # AC-06a·b·c: 휠 직후 이전 frame_id 거절, 움직이는 동안 frame_id 없음, 멈춘 뒤 새 화면의 위치와 한 번 소비.
            await reset_page(t)
            async with t.wire() as wire:
                _, first = await ready(wire)
                old = first.header["frame_id"]
                base = decode(first.image, view, NORMAL)["pane"]
                sent, _, statuses = await drive(t, first.header["scroll_id"], first.header["scroll_seq"], [24] * 5, point)
                stale_click = await t.post(preview + "/click", {"frame_id": old, "x": 0.5, "y": 0.3})
                stale_key = await t.post(t.write, {"frame_id": old, "key": "Tab"})
                last = monotonic()
                await wire.wait_for(lambda r: r.kind == "verified" and r.t > last, 6)
                await asyncio.sleep(0.2)
                fresh = await newest_verified(wire, last)
                moving = [r for r in wire.records if sent[0] <= r.t < fresh.t and picture(r)]
                position = decode(fresh.image, view, NORMAL)["pane"]
                click = {"frame_id": fresh.header["frame_id"], "x": 0.5, "y": 0.3}
                first_click = await t.post(preview + "/click", click)
                second_click = await t.post(preview + "/click", click)
                await asyncio.sleep(0.2)
                clicks, keys = await t.js("[clicks, keys]")
            out["AC-06"] = {"wheel": statuses, "stale_click": stale_click.status_code, "stale_key": stale_key.status_code,
                            "moving": [r.kind for r in moving], "base": base, "verified_pos": position,
                            "click": [first_click.status_code, second_click.status_code], "dom": [clicks, keys]}
            _note(f"[AC-06] {out['AC-06']}")
            assert statuses == [200] * 5
            assert stale_click.status_code == 409 and stale_key.status_code == 409
            assert all("frame_id" not in r.header for r in moving if r.kind == "display")
            assert not [r for r in wire.records if r.kind == "verified" and sent[0] <= r.t <= last]
            assert base is not None and position == base + 5, (base, position)
            assert fresh.header["frame_id"] != old
            assert (first_click.status_code, second_click.status_code) == (200, 409)
            assert (clicks, keys) == (1, 0)

            # 시나리오 5: 스크롤 직후 반환 → 반환 성공, 반환 응답 뒤 DOM 휠이 늘지 않는다.
            await reset_page(t)
            async with t.wire() as wire:
                _, first = await ready(wire)
                tenth = asyncio.Event()
                task = asyncio.create_task(drive(t, first.header["scroll_id"], first.header["scroll_seq"], [24] * 30,
                                                 point, on_sent=lambda i: i == 9 and tenth.set()))
                await tenth.wait()
                released = await env.post(preview + "/control", {"action": "release"})
                total = "wheels.reduce((a, b) => a + b, 0)"
                answered = time.time() * 1000
                after_release = await t.js(total)
                sent, _, statuses = await task
                await asyncio.sleep(0.5)
                settled, stamps, pane_top = await t.js(f"[{total}, stamps, pane.scrollTop]")
            env.client.headers.pop("X-Hejo-Control", None)
            # DOM은 합쳐진 휠을 한 이벤트로 받을 수 있으므로 이동량 합으로 센다. 200(브라우저에 전송) 수와 DOM 합의 차이는
            # 정상 구간이 아니므로 단언하지 않고 보고한다(plan.md 6.5).
            out["scenario5"] = {"release": released.status_code, "ok": statuses.count(200),
                                "dom_sum_after_release": after_release, "dom_sum_later": settled,
                                "pane_scroll": pane_top,
                                "dom_events_after_release_ms": [round(d - answered, 1) for _, d in stamps if d > answered]}
            _note(f"[시나리오5] {out['scenario5']}")
            assert released.status_code == 200 and released.json() == {"owner": "ai"}
            assert 409 in statuses and 200 not in statuses[statuses.index(409):], statuses
            scenario5_ok = after_release == settled

            # AC-04: 수신을 멈춘 채 휠 20건 → 모두 응답하고 순서대로 DOM에 도착.
            await take_preview(env, preview)
            t.control = env.client.headers["X-Hejo-Control"]
            await reset_page(t)
            deltas = [24 * (i % 4 + 1) for i in range(20)]
            async with t.wire() as wire:
                _, first = await ready(wire)
                wire.pause()
                sent, posts, statuses = await drive(t, first.header["scroll_id"], first.header["scroll_seq"], deltas, point)
                dom = await settle_dom(t)
                wire.resume()
            out["AC-04"] = {"statuses": sorted(set(statuses)), "post_p50_ms": _ms(median(posts)),
                            "post_p95_ms": _ms(_p(posts, 0.95)), "post_max_ms": _ms(max(posts)),
                            "dom_in_order": grouped(dom, deltas), "dom_events": len(dom)}
            _note(f"[AC-04] {out['AC-04']}")
            assert statuses == [200] * len(deltas) and grouped(dom, deltas), (statuses, dom)
            if ASSERT:
                assert out["AC-04"]["post_p95_ms"] <= 50, out["AC-04"]

            # AC-02: 한 방향 스크롤 중 수신을 500ms 멈췄다 재개 → 재개 뒤 첫 그림이 실제 위치와 2줄 이하, 뒤로 가지 않음.
            await reset_page(t)
            async with t.wire() as wire:
                _, first = await ready(wire)
                fifteenth = asyncio.Event()
                task = asyncio.create_task(drive(t, first.header["scroll_id"], first.header["scroll_seq"], [24] * 60,
                                                 point, on_sent=lambda i: i == 14 and fifteenth.set()))
                await fifteenth.wait()
                wire.pause()
                paused = monotonic()
                await asyncio.sleep(0.5)
                index = len(wire.records)
                wire.resume()
                _, fresh = await wire.wait_for(lambda r: picture(r) and not r.stale, 3, start=index)
                actual = NORMAL.row(await t.js("pane.scrollTop"))
                stale = [r for r in wire.records[index:] if r.stale]
                sent, _, statuses = await task
                await asyncio.sleep(0.3)
            seen = [decode(r.image, view, NORMAL)["pane"] for r in wire.records if picture(r) and r.t >= sent[0]]
            seen = [p for p in seen if p is not None]
            got = decode(fresh.image, view, NORMAL)["pane"]
            out["AC-02"] = {"pause_ms": _ms(fresh.t - paused), "first_after_resume": got, "actual": actual,
                            "diff_rows": None if got is None else round(abs(got - actual), 2),
                            "in_flight_at_pause": [decode(r.image, view, NORMAL)["pane"] for r in stale if picture(r)],
                            "backwards": sum(1 for a, b in zip(seen, seen[1:]) if b < a), "statuses": sorted(set(statuses))}
            _note(f"[AC-02] {out['AC-02']}")
            await release_preview(env, preview)
    _emit("scroll_safety", out)
    assert scenario5_ok, ("시나리오5: 반환 응답 뒤 DOM 휠이 늘었다", out["scenario5"])
    assert statuses == [200] * 60
    assert got is not None and abs(got - actual) <= 2, out["AC-02"]
    assert out["AC-02"]["backwards"] == 0, out["AC-02"]


@async_test
async def test_compat_small_and_idle(isolated, monkeypatch):
    """AC-11a, AC-08a·b·c(서버 쪽), NFR-01."""
    _new_only()
    from hejo_app.head import browser_cast, browser_stream

    root = isolated
    out = {}
    instances = []
    original = browser_cdp.PreviewStream

    class Observed(original):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            instances.append(self)

    # 내부 관측: 같은 탭에 별도 CDP 연결을 붙여도 다른 연결의 스크린캐스트 중지를 알 수 없으므로 서버의 연결 객체와
    # `Page.stopScreencast` 호출, `browser_stream._active`를 본다(서버 코드는 고치지 않고 감싸기만 한다).
    monkeypatch.setattr(browser_cdp, "PreviewStream", Observed)
    stops = []
    call = browser_cast.CastSession.call

    async def observed_call(self, method, params=None, session=None):
        if method == "Page.stopScreencast":
            stops.append(monotonic())
        return await call(self, method, params, session)

    monkeypatch.setattr(browser_cast.CastSession, "call", observed_call)
    async with launch(marker_page(SMALL)) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call_tool, env, topic):
            preview = await _preview_path(env, topic)
            t = Target(env, conn, session, preview, preview + "/input", "preview", None, view, SMALL)

            # AC-11a: 옛 Accept와 JSON은 단건 JSON, 그 frame_id로 입력 성공. 잘못된 화면 크기는 400.
            compat = {}
            for accept in (NDJSON_TYPE, "application/json"):
                response = await env.request("GET", preview, headers={"Accept": accept})
                frame = response.json()
                clicked = await t.post(preview + "/click", {"frame_id": frame.get("frame_id", ""), "x": 0.9, "y": 0.3},
                                       control=None)
                compat[accept] = [response.status_code, response.headers["content-type"], bool(frame.get("frame")),
                                  clicked.status_code]
            big = await env.request("GET", preview, headers={"Accept": FRAMES_TYPE, "X-Hejo-Screen-Size": "big"})
            await asyncio.sleep(0.2)
            clicks = await t.js("clicks")
            out["AC-11a"] = {"responses": compat, "big": big.status_code, "clicks": clicks}
            _note(f"[AC-11a] {out['AC-11a']}")
            for status, kind, has_frame, clicked in compat.values():
                assert (status, kind.split(";")[0], has_frame, clicked) == (200, "application/json", True, 200)
            assert big.status_code == 400 and clicks == 2

            # AC-08a·b: 작은 화면 연결의 변경 fps(AI 화면. 스크롤은 시험의 CDP 휠), 같은 화면 두 번째 동시 연결 거절.
            await reset_page(t, POINTS["pane"])
            async with t.wire(small=True) as small:
                assert small.status == 200 and small.mode == "frames"
                await small.wait_for(picture, 10)
                second = Wire(env.app, MOUNT_PREFIX + preview)
                await second.start()
                await second.close()
                third = Wire(env.app, MOUNT_PREFIX + preview, small=True)
                await third.start()
                await third.close()
                assert await t.js("rafStart()")
                raf0 = await t.js("[raf, performance.now()]")
                deltas = [SMALL.cell] * 60 + [-SMALL.cell] * 60
                sent = []
                began = monotonic()
                for i, delta in enumerate(deltas):
                    await asyncio.sleep(max(0.0, began + i / 60 - monotonic()))
                    sent.append(monotonic())
                    # 응답(렌더러 처리)을 기다리지 않고 60Hz로 쓴다. 응답은 다음 호출이 읽고 버린다.
                    await conn._ws.send(json.dumps({"id": -(i + 1000), "method": "Input.dispatchMouseEvent",
                                                    "sessionId": session, "params": {
                                                        "type": "mouseWheel", "x": 0.5 * view[0], "y": 0.75 * view[1],
                                                        "deltaX": 0, "deltaY": delta}}))
                await asyncio.sleep(0.6)
                raf1 = await t.js("[raf, performance.now()]")
                assert await t.js("rafStop()")
                result = analyze(small, sent, deltas, SMALL, "pane", view)
                result.update(label="preview/small(AI화면,CDP휠)", format=FORMAT, flags=" ".join(FLAGS) or "(기본)",
                              page_raf_per_s=round((raf1[0] - raf0[0]) / ((raf1[1] - raf0[1]) / 1000), 1))
                _report(result)
                closed_at = monotonic()
            busy = [second.status, third.status]
            async with asyncio.timeout(1.0):
                while browser_stream._active or any(s._cast is not None or s._input is not None for s in instances):
                    await asyncio.sleep(0.01)
            stopped = monotonic() - closed_at
            out["AC-08"] = {"small_fps": result["fps"], "read_fail": f"{result['read_failures']}/{result['reads']}",
                            "page_raf_per_s": result["page_raf_per_s"], "second_connections": busy,
                            "closed_in_ms": _ms(stopped), "stop_screencast": any(s >= closed_at for s in stops)}
            _note(f"[AC-08] {out['AC-08']}")
            assert busy == [409, 409], busy
            assert any(s >= closed_at for s in stops), "연결을 닫은 뒤 Page.stopScreencast 없음"
            assert result["failure_rate"] <= 0.01, result
            if ASSERT:
                assert result["fps"] >= 15, result

            # NFR-01: 정지 화면 10초 동안의 레코드·바이트·CPU.
            await reset_page(t)
            async with t.wire() as wire:
                await wire.wait_for(picture, 10)
                await asyncio.sleep(0.5)
                start, bytes0 = len(wire.records), wire.bytes
                usage0 = resource.getrusage(resource.RUSAGE_SELF)
                await asyncio.sleep(10)
                usage1 = resource.getrusage(resource.RUSAGE_SELF)
                idle = wire.records[start:]
                idle_bytes = wire.bytes - bytes0
            out["NFR-01"] = {"records": len(idle), "kinds": sorted({r.kind for r in idle}),
                             "only_heartbeat": all(heartbeat(r) for r in idle), "bytes": idle_bytes,
                             "cpu_s": round((usage1.ru_utime + usage1.ru_stime) - (usage0.ru_utime + usage0.ru_stime), 3),
                             "maxrss_mb": round(usage1.ru_maxrss / 2 ** 20, 1)}
            _note(f"[NFR-01] {out['NFR-01']} (합격선 없음, 시험·서버 같은 프로세스)")
    _emit("compat_small_idle", out)


# -- D. 실패 주입 ---------------------------------------------------------------------------------------------------
_QUIET = logging.getLogger("hejo_test.relay")
_QUIET.setLevel(logging.CRITICAL + 1)
_QUIET.propagate = False
_ID = re.compile(r'^\{"id":(\d+)')


class Relay:
    """플러그인과 Chromium 사이의 기록용 CDP 중계(서버 코드 밖, 루프백 임의 포트).

    `/json`·`/json/list`·`/json/version` HTTP는 그대로 받아 넘기되 디버거 주소의 포트를 중계 포트로 바꾼다(서버의 `_ws_ok`·
    `_bound_url` 검증을 그대로 통과한다). 웹소켓은 같은 경로로 브라우저에 붙여 양방향으로 넘긴다. 플러그인이 쓴
    `Input.dispatchMouseEvent(mouseWheel)`를 순서대로 기록하고(전송 기록), 시험이 지정한 응답을 삼키거나 오류로 바꾸고,
    `Runtime.bindingCalled` 알림을 붙잡았다 놓을 수 있다."""

    def __init__(self, endpoint: str):
        self.upstream = int(endpoint.rsplit(":", 1)[1])
        self.port = 0
        self.wheels: list[tuple[float, int, float]] = []
        self.methods: list[tuple[float, int, str]] = []
        self.connections: dict[int, str] = {}
        self.closed: list[tuple[float, int, str]] = []
        self.hold_bindings = False
        self.held: list[tuple[object, str]] = []
        self._swallow: set[str] = set()
        self._swallow_ids: set[tuple[int, int]] = set()
        self._fail = 0
        self._fail_ids: set[tuple[int, int]] = set()
        self._numbers = itertools.count(1)
        self._server = None
        self.wheel_seen = asyncio.Event()

    @property
    def endpoint(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    async def __aenter__(self):
        from websockets.asyncio.server import serve

        while True:
            server = await serve(self._handle, "127.0.0.1", 0, process_request=self._http, max_size=None,
                                 compression=None, ping_interval=None, logger=_QUIET)
            port = server.sockets[0].getsockname()[1]
            if port not in _EXCLUDED_PORTS:
                break
            server.close()
            await server.wait_closed()
        self._server, self.port = server, port
        return self

    async def __aexit__(self, *exc):
        self._server.close()
        await self._server.wait_closed()

    def swallow_next(self, method: str) -> None:
        self._swallow.add(method)

    def fail_next_wheel(self) -> None:
        self._fail += 1

    async def release_bindings(self) -> None:
        held, self.held = self.held, []
        for client, raw in held:
            try:
                await client.send(raw)
            except Exception:  # noqa: BLE001
                pass

    def _fetch(self, path: str) -> tuple[int, bytes]:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(f"http://127.0.0.1:{self.upstream}{path}", timeout=5) as response:
            return response.status, response.read()

    async def _http(self, connection, request):
        if request.headers.get("Upgrade", "").lower() == "websocket":
            return None
        status, body = await asyncio.to_thread(self._fetch, request.path)
        body = body.replace(f"127.0.0.1:{self.upstream}".encode(), f"127.0.0.1:{self.port}".encode())
        response = connection.respond(status, "")
        response.body = body
        del response.headers["Content-Type"]
        del response.headers["Content-Length"]
        response.headers["Content-Type"] = "application/json; charset=UTF-8"
        response.headers["Content-Length"] = str(len(body))
        return response

    def _outbound(self, number: int, raw: str) -> None:
        try:
            message = json.loads(raw)
        except ValueError:
            return
        method = message.get("method", "")
        self.methods.append((monotonic(), number, method))
        if method == "Input.dispatchMouseEvent" and message.get("params", {}).get("type") == "mouseWheel":
            self.wheels.append((monotonic(), number, message["params"].get("deltaY")))
            if self._fail:
                self._fail -= 1
                self._fail_ids.add((number, message["id"]))
            self.wheel_seen.set()
        if method in self._swallow:
            self._swallow.discard(method)
            self._swallow_ids.add((number, message["id"]))

    def _inbound(self, number: int, raw: str, client) -> str | None:
        if self._swallow_ids or self._fail_ids:
            match = _ID.match(raw)
            if match:
                key = (number, int(match.group(1)))
                if key in self._swallow_ids:
                    self._swallow_ids.discard(key)
                    return None
                if key in self._fail_ids:
                    self._fail_ids.discard(key)
                    reply = {"id": key[1], "error": {"code": -32000, "message": "injected"}}
                    original = json.loads(raw)
                    if "sessionId" in original:
                        reply["sessionId"] = original["sessionId"]
                    return json.dumps(reply)
        if self.hold_bindings and '"Runtime.bindingCalled"' in raw[:64]:
            self.held.append((client, raw))
            return None
        return raw

    async def _handle(self, client):
        path = client.request.path
        number = next(self._numbers)
        try:
            async with connect(f"ws://127.0.0.1:{self.upstream}{path}", proxy=None, max_size=None, compression=None,
                               ping_interval=None, open_timeout=5, logger=_QUIET) as browser:
                self.connections[number] = path

                async def outbound():
                    async for raw in client:
                        self._outbound(number, raw)
                        await browser.send(raw)

                async def inbound():
                    async for raw in browser:
                        forwarded = self._inbound(number, raw, client)
                        if forwarded is not None:
                            await client.send(forwarded)

                tasks = [asyncio.create_task(outbound()), asyncio.create_task(inbound())]
                try:
                    await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                finally:
                    for task in tasks:
                        task.cancel()
                    await asyncio.gather(*tasks, return_exceptions=True)
        except Exception:  # noqa: BLE001 - 한쪽이 닫히면 다른 쪽도 닫는다
            pass
        finally:
            self.connections.pop(number, None)
            self.closed.append((monotonic(), number, path))

    def wheel_deltas(self, since: float) -> list:
        return [delta for at, _, delta in self.wheels if at >= since]


async def post_lost(env, path: str, body: dict, control: str) -> None:
    """요청은 끝까지 처리되지만 응답이 시험에 닿지 않는다(전송 후 HTTP 응답 유실)."""
    data = json.dumps(body).encode()
    scope = {
        "type": "http", "asgi": {"version": "3.0", "spec_version": "2.3"}, "http_version": "1.1", "method": "POST",
        "scheme": "http", "path": MOUNT_PREFIX + path, "raw_path": (MOUNT_PREFIX + path).encode(), "root_path": "",
        "query_string": b"", "client": ("127.0.0.1", 50001), "server": ("127.0.0.1", 9119),
        "headers": [(b"host", b"127.0.0.1:9119"), (b"content-type", b"application/json"),
                    (b"content-length", str(len(data)).encode()), (b"x-hejo-control", control.encode())],
    }
    sent = False

    async def receive():
        nonlocal sent
        if not sent:
            sent = True
            return {"type": "http.request", "body": data, "more_body": False}
        await asyncio.sleep(3600)

    async def send(message):
        pass  # 응답을 버린다

    await asyncio.wait_for(env.app(scope, receive, send), 10)


@async_test
async def test_failure_injection(isolated, monkeypatch):
    """AC-05b(plan.md 6.5): (a) 전송 전(직접 확인 응답 삼킴) (b) 전송 후 HTTP 응답 유실 (c) 전송 후 CDP 오류 응답."""
    _new_only()
    root = isolated
    out = {}
    async with launch(marker_page()) as (conn, session, endpoint, binding):
        async with Relay(endpoint) as relay:
            monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: relay.endpoint)
            view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
            async with gateway(root) as (call, env, topic):
                preview = await _preview_path(env, topic)
                await take_preview(env, preview)
                t = Target(env, conn, session, preview, preview + "/input", "preview",
                           env.client.headers["X-Hejo-Control"], view)
                point = POINTS["pane"]

                def body(token, seq, delta):
                    return dict(scroll_id=token, scroll_seq=seq, scroll=delta, x=point[0], y=point[1])

                for case in ("a", "b", "c"):
                    await reset_page(t)
                    began = monotonic()
                    wire = t.wire()
                    await wire.start()
                    try:
                        _, first = await ready(wire)
                        token = first.header["scroll_id"]
                        codes = []
                        for seq in (1, 2, 3):
                            codes.append((await t.post(t.write, body(token, seq, 24 * seq))).status_code)
                            await asyncio.sleep(0.15)   # 페이지가 휠을 합치지 않게 한 프레임 이상 띄운다
                        before = list(relay.wheel_deltas(began))
                        if case == "a":
                            relay.swallow_next("Page.getLayoutMetrics")
                            codes.append((await t.post(t.write, body(token, 4, 96))).status_code)
                        elif case == "b":
                            relay.wheel_seen.clear()
                            await post_lost(env, t.write, body(token, 4, 96), t.control)
                            async with asyncio.timeout(2):
                                await relay.wheel_seen.wait()
                            codes.append("lost")
                            await asyncio.sleep(0.5)
                            # 앱처럼 다시 보내지 않는다. 같은 순번을 다시 보내도(가상의 재전송) 거절돼야 한다.
                            codes.append((await t.post(t.write, body(token, 4, 96))).status_code)
                            # 앱은 결과 불명 뒤 대기 입력을 버리고 다시 연결한다. 이전 증명은 쓸 수 없다.
                            await wire.close()
                        else:
                            relay.fail_next_wheel()
                            codes.append((await t.post(t.write, body(token, 4, 96))).status_code)
                        await asyncio.sleep(0.3)
                        later = [(await t.post(t.write, body(token, seq, 24 * seq))).status_code for seq in (5, 6)]
                        dom = await settle_dom(t, quiet=0.4)
                        log = relay.wheel_deltas(began)
                        # 주입한 휠(96, (b)·(c)에서 한 번 전송됨) 뒤의 전송 기록. 서버가 새로 쓰거나 다시 보낸 휠이 없어야 한다.
                        after_failure = log[log.index(96) + 1:] if 96 in log else log[3:]
                    finally:
                        await wire.close()
                    out[case] = {"codes": codes, "later": later, "relay": log, "dom": dom,
                                 "relay_after_failure": after_failure}
                    _note(f"[AC-05b {case}] {out[case]}")
                    assert codes[:3] == [200, 200, 200] and before == [24, 48, 72], (codes, before)
                    if case == "a":
                        assert codes[3] == 409 and log == [24, 48, 72], out[case]
                    elif case == "b":
                        assert codes[4] == 409 and log.count(96) == 1, out[case]
                    else:
                        assert codes[3] == 200 and log.count(96) == 1, out[case]
                    assert dom.count(96) <= 1 and len(dom) == len(set(dom)), out[case]   # ① 같은 순번 두 번 없음
                    assert dom == log, out[case]                                        # ② DOM 순서 == 전송 기록 순서
                    assert later == [409, 409], out[case]                               # ③ 실패 뒤 같은 scroll_id 409
                    assert not after_failure, out[case]                                 # ④ 실패 뒤 새 휠 없음
                await release_preview(env, preview)
    _emit("failure_injection", out)


# -- E. 대상 변경 ---------------------------------------------------------------------------------------------------
@async_test
async def test_target_changes(isolated, monkeypatch):
    """시나리오 14(60Hz 휠 도중 문서 이동·출처 변경·다른 탭 활성화·창 크기 변경)와 15(같은 문서 iframe 사이 초점 이동)."""
    _new_only()
    root = isolated
    out = {}
    home = "https://example.com/"
    page = marker_page()
    async with launch(page) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call, env, topic):
            preview = await _preview_path(env, topic)
            point = POINTS["pane"]

            async def same_origin():
                await navigate(conn, session, home + "next", page)

            async def other_origin():
                await navigate(conn, session, "https://example.org/", page)

            async def resize():
                await conn.call("Emulation.setDeviceMetricsOverride", {"width": 700, "height": 600,
                                                                      "deviceScaleFactor": 1, "mobile": False}, session)

            other = {}

            async def activate_other():
                await conn.call("Target.activateTarget", {"targetId": other["id"]})

            failures = []
            cases = {"①문서이동": (same_origin, "wheels.length"), "②출처변경": (other_origin, "wheels.length"),
                     "③다른탭활성화": (activate_other, "wheels.length"),
                     "④창크기변경": (resize, "points.filter(p => p[2] === 700).length")}
            for name, (change, count) in cases.items():
                if name.startswith("③"):
                    other_session, (other["id"], _) = await _tab(conn, page)
                    hidden = await _evaluate(conn, session, "document.visibilityState")
                    await conn.call("Target.activateTarget", {"targetId": binding[0]})
                    if hidden == "visible":
                        await conn.call("Target.closeTarget", {"targetId": other["id"]})
                        out[name] = "건너뜀: 이 브라우저(headless shell)는 다른 탭을 활성화해도 작업 탭을 숨기지 않아 재현 불가"
                        _note(f"[시나리오14 {name}] {out[name]}")
                        continue
                await take_preview(env, preview)
                t = Target(env, conn, session, preview, preview + "/input", "preview",
                           env.client.headers["X-Hejo-Control"], view)
                await reset_page(t)
                async with t.wire() as wire:
                    _, first = await ready(wire)
                    twentieth = asyncio.Event()
                    task = asyncio.create_task(drive(t, first.header["scroll_id"], first.header["scroll_seq"], [24] * 50,
                                                     point, on_sent=lambda i: i == 19 and twentieth.set()))
                    await twentieth.wait()
                    change_started = monotonic()
                    epoch = time.time() * 1000 - change_started * 1000
                    await change()
                    changed_at = monotonic()
                    sent, _, statuses = await task
                    await asyncio.sleep(0.4)
                    landed, events = await t.js(f"[{count}, stamps.filter((s, i) => {'points[i][2] === 700' if name.startswith('④') else 'true'})]")
                after = [s for at, s in zip(sent, statuses) if at > changed_at]

                def rel(at):
                    return round((at - change_started) * 1000, 1)

                # 시각은 모두 변경을 시작한 순간 기준(ms). 새 대상에 닿은 휠이 언제 만들어졌는지(브라우저가 입력을 받은 시각)와
                # 변경 중에 200을 받은 POST를 함께 남겨 원인(서버 확인과 전송 사이의 경합인지)을 구분한다.
                out[name] = {"statuses_after_change": sorted(set(after)), "sent_after_change": len(after),
                             "new_target_wheels": landed, "ok_total": statuses.count(200),
                             "change_done_ms": rel(changed_at),
                             "ok_sent_since_change_ms": [rel(at) for at, s in zip(sent, statuses)
                                                          if s == 200 and at >= change_started],
                             "new_target_created_ms": [round(c - epoch - change_started * 1000, 1) for c, _ in events]}
                _note(f"[시나리오14 {name}] {out[name]}")
                await _release(env, preview)
                if name.startswith("④"):
                    await conn.call("Emulation.clearDeviceMetricsOverride", {}, session)
                elif name.startswith("③"):
                    await conn.call("Target.closeTarget", {"targetId": other["id"]})
                    await conn.call("Target.activateTarget", {"targetId": binding[0]})
                if name.startswith(("①", "②")):
                    await navigate(conn, session, home, page)
                if not after or set(after) != {409}:
                    failures.append((name, "변경 뒤 POST가 409가 아님", out[name]))
                # 변경 뒤 발생한 휠: 변경을 시작한 뒤에 보낸 POST가 200을 받아 브라우저에 쓰였으면 그 휠은 새 대상에 갈 수 있다.
                # 변경 전에 이미 브라우저에 쓰인 휠이 새 문서·새 크기에서 DOM에 전달되는 것(`new_target_wheels`)은 브라우저의
                # 입력 큐 동작이라 따로 보고한다(아래 `before_change_landed`).
                if out[name]["ok_sent_since_change_ms"]:
                    failures.append((name, "변경 뒤 발생한 휠이 브라우저에 전송됨", out[name]))
                out[name]["before_change_landed"] = landed if not out[name]["ok_sent_since_change_ms"] else None

            # 시나리오 15: 같은 문서의 iframe A→B로 초점만 옮긴 뒤 이전 증명의 다음 순번 → 409, 두 iframe 모두 0건.
            await navigate(conn, session, home, *frames_page(home))
            async with asyncio.timeout(5):
                while not await _evaluate(conn, session, "!!(A.contentWindow.wheels && B.contentWindow.wheels)"):
                    await asyncio.sleep(0.05)
            assert await _evaluate(conn, session, "A.contentDocument.getElementById('f').focus(), "
                                                  "document.activeElement === A")
            await take_preview(env, preview)
            t = Target(env, conn, session, preview, preview + "/input", "preview",
                       env.client.headers["X-Hejo-Control"], view)
            over_a = (0.25, 0.5)
            async with t.wire() as wire:
                _, first = await ready(wire)
                token = first.header["scroll_id"]
                one = await t.post(t.write, dict(scroll_id=token, scroll_seq=1, scroll=24, x=over_a[0], y=over_a[1]))
                await asyncio.sleep(0.2)
                assert await _evaluate(conn, session, "B.contentDocument.getElementById('f').focus(), "
                                                      "document.activeElement === B")
                index = len(wire.records)
                two = await t.post(t.write, dict(scroll_id=token, scroll_seq=2, scroll=48, x=over_a[0], y=over_a[1]))
                await asyncio.sleep(0.3)
                counts = await _evaluate(conn, session, "[A.contentWindow.wheels, B.contentWindow.wheels]")
                try:
                    _, renewed = await wire.wait_for(
                        lambda r: picture(r) and r.header.get("scroll_id") not in (None, token), 6, start=index)
                except AssertionError:
                    renewed = None
                fresh = None
                if renewed is not None:
                    fresh = (await t.post(t.write, dict(scroll_id=renewed.header["scroll_id"],
                                                        scroll_seq=renewed.header["scroll_seq"] + 1, scroll=72,
                                                        x=over_a[0], y=over_a[1]))).status_code
                await asyncio.sleep(0.3)
                final = await _evaluate(conn, session, "[A.contentWindow.wheels, B.contentWindow.wheels]")
            # 새 증명이 오지 않으면 그동안 받은 레코드의 머리(그림 제외)를 남긴다.
            out["15"] = {"first": one.status_code, "after_focus_move": two.status_code, "frames": counts,
                         "new_proof": fresh, "frames_final": final,
                         "records_after_focus_move": [{k: v for k, v in r.header.items() if k != "profile"}
                                                      for r in wire.records[index:index + 8]]}
            _note(f"[시나리오15] {out['15']}")
            await _release(env, preview)
    _emit("target_changes", out)
    assert not failures, failures
    assert out["15"]["first"] == 200 and out["15"]["after_focus_move"] == 409, out["15"]
    assert out["15"]["frames"] == [[24], []], out["15"]
    assert out["15"]["new_proof"] == 200 and out["15"]["frames_final"] == [[24, 72], []], out["15"]


# -- F. 권한 전환 ---------------------------------------------------------------------------------------------------
@async_test
async def test_other_tab_and_device(isolated, monkeypatch):
    """시나리오 6: 다른 탭이 있어도 작업 탭만 입력·표시. 다른 기기 증명(X-Hejo-Control 불일치)은 거절."""
    _new_only()
    root = isolated
    out = {}
    page = marker_page()
    async with launch(page) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        view = tuple(await _evaluate(conn, session, "[innerWidth, innerHeight]"))
        async with gateway(root) as (call, env, topic):
            preview = await _preview_path(env, topic)
            frame = await env.ok(await env.get(preview))
            other, _ = await _tab(conn, page)     # 같은 주소·제목의 다른 탭이 앞에 온다
            await take_preview(env, preview, frame=frame)
            t = Target(env, conn, session, preview, preview + "/input", "preview",
                       env.client.headers["X-Hejo-Control"], view)
            await reset_page(t)
            stranger = secrets.token_hex(32)
            async with t.wire() as wire:
                _, first = await ready(wire)
                base = decode(first.image, view, NORMAL)["pane"]
                token = first.header["scroll_id"]
                sent, _, statuses = await drive(t, token, first.header["scroll_seq"], [24] * 10, POINTS["pane"])
                foreign_wheel = await t.post(t.write, dict(scroll_id=token, scroll_seq=11, scroll=24, x=0.5, y=0.75),
                                             control=stranger)
                last = monotonic()
                _, fresh = await wire.wait_for(lambda r: r.kind == "verified" and r.t > last, 6)
                click = {"frame_id": fresh.header["frame_id"], "x": 0.5, "y": 0.3}
                foreign_click = await t.post(preview + "/click", click, control=stranger)
                foreign_stream = Wire(env.app, MOUNT_PREFIX + preview, control=stranger)
                await foreign_stream.start()
                await foreign_stream.close()
                # 그 사이 새 그림이 오면 서버는 이전 frame_id를 폐기한다(앱도 가장 새 입력 가능 화면으로 누른다).
                click = dict(click, frame_id=(await newest_verified(wire, last)).header["frame_id"])
                own_click = await t.post(preview + "/click", click)
                await asyncio.sleep(0.3)
                position = decode(fresh.image, view, NORMAL)["pane"]
            mine = await t.js("[wheels.reduce((a, b) => a + b, 0), clicks]")
            theirs = await _evaluate(conn, other, "[wheels.length, clicks, pane.scrollTop]")
            out = {"wheels": sorted(set(statuses)), "foreign": [foreign_wheel.status_code, foreign_click.status_code,
                                                              foreign_stream.status],
                   "own_click": own_click.status_code, "work_tab": mine, "other_tab": theirs,
                   "verified_pos": position, "expected": None if base is None else base + 10}
            _note(f"[시나리오6/다른기기] {out}")
            await release_preview(env, preview)
    _emit("other_tab_and_device", out)
    assert out["wheels"] == [200] and out["foreign"] == [409, 409, 409] and out["own_click"] == 200, out
    assert out["work_tab"] == [240, 1] and out["other_tab"] == [0, 0, 0], out
    assert position is not None and position == out["expected"], out
