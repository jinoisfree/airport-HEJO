"""브라우저 시험 도우미: 시험 전용 Chromium을 띄우고 DevTools 프로토콜로 아이폰 크기 화면을 다룬다.

기다림은 모두 조건을 되묻는 방식이고, 누르기는 실제 터치 입력을 보낸다(가려졌거나 잠긴 버튼은 눌리지 않는다).
"""

from __future__ import annotations

import asyncio
import base64
import contextlib
import json
import os
import signal
import subprocess
import time
from contextlib import asynccontextmanager, contextmanager
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable, Callable, Iterator

from websockets.asyncio.client import connect

WIDTH, HEIGHT = 393, 852
SAFE_AREA = {"top": 59, "bottom": 34, "left": 0, "right": 0}
POLL_SECONDS = 0.02


def css(testid: str, **data: str) -> str:
    """`css('message', message_id='m1')` → `[data-testid="message"][data-message-id="m1"]`."""
    parts = {"testid": testid, **data}
    return "".join(f"[data-{key.replace('_', '-')}={json.dumps(value)}]" for key, value in parts.items())


@contextmanager
def launch(executable: Path, folder: Path) -> Iterator[str]:
    """브라우저를 띄워 DevTools 주소를 준다. 프로필·HOME은 `folder` 아래에만 만든다. 루프백 밖 이름은 풀리지 않는다."""
    profile, home = folder / "profile", folder / "home"
    home.mkdir()
    env = {"HOME": str(home), "PATH": os.environ["PATH"], "TMPDIR": str(folder)}
    args = [
        str(executable), f"--user-data-dir={profile}", "--remote-debugging-port=0", "--remote-debugging-address=127.0.0.1",
        "--headless=new", "--enable-automation", "--no-first-run", "--no-default-browser-check",
        "--disable-background-networking", "--disable-component-update", "--disable-sync", "--disable-extensions",
        "--no-proxy-server", "--use-mock-keychain", "--password-store=basic", "--lang=ko-KR",
        "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1", "about:blank",
    ]
    with subprocess.Popen(args, env=env, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        try:
            port_file = profile / "DevToolsActivePort"
            deadline = time.monotonic() + 20
            while True:
                lines = port_file.read_text().split("\n") if port_file.is_file() else []
                if len(lines) >= 2 and lines[1]:
                    break
                assert proc.poll() is None, "시험용 브라우저가 바로 끝났다"
                assert time.monotonic() < deadline, "시험용 브라우저의 DevTools가 열리지 않았다"
                time.sleep(POLL_SECONDS)
            yield f"ws://127.0.0.1:{lines[0]}{lines[1]}"
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()


class Cdp:
    """DevTools 연결 하나. 응답은 id로, 알림은 세션별 처리 함수로 나눈다."""

    def __init__(self, socket: Any) -> None:
        self._socket = socket
        self._next = 0
        self._replies: dict[int, asyncio.Future] = {}
        self._listeners: dict[str, Callable[[str, dict[str, Any]], None]] = {}
        self._reader = asyncio.create_task(self._read())

    async def _read(self) -> None:
        try:
            async for raw in self._socket:
                message = json.loads(raw)
                if "id" in message:
                    future = self._replies.pop(message["id"], None)
                    if future is not None and not future.done():
                        future.set_result(message)
                elif (listener := self._listeners.get(message.get("sessionId", ""))) is not None:
                    listener(message["method"], message["params"])
        finally:
            for future in self._replies.values():
                if not future.done():
                    future.set_exception(ConnectionError("DevTools 연결이 끊겼다"))

    def listen(self, session: str, listener: Callable[[str, dict[str, Any]], None]) -> None:
        self._listeners[session] = listener

    async def call(self, method: str, params: dict[str, Any] | None = None, session: str | None = None) -> dict[str, Any]:
        self._next += 1
        future = asyncio.get_running_loop().create_future()
        self._replies[self._next] = future
        message = {"id": self._next, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        await self._socket.send(json.dumps(message))
        reply = await asyncio.wait_for(future, 15)
        if "error" in reply:
            raise RuntimeError(f"{method}: {reply['error']['message']}")
        return reply["result"]

    async def close(self) -> None:
        self._reader.cancel()
        await asyncio.gather(self._reader, return_exceptions=True)


# 화면에 보이는 요소만 고른다. 숨긴 요소의 글이나 버튼으로 통과하지 않게 한다.
_VISIBLE = """
const visible = (el) => {
  const box = el.getBoundingClientRect();
  return box.width > 0 && box.height > 0 && el.checkVisibility({visibilityProperty: true, opacityProperty: true});
};
const found = [...document.querySelectorAll(selector)].filter(visible);
"""


class Page:
    def __init__(self, cdp: Cdp, session: str, origin: str, shots: Path | None) -> None:
        self._cdp, self._session, self._origin, self._shots = cdp, session, origin, shots
        self.exceptions: list[str] = []
        self.console: list[str] = []          # 제품 코드는 console을 쓰지 않는다
        self.browser_errors: list[str] = []   # CSP 위반 등. 실패한 응답을 알리는 network 줄은 뺀다(장애 시험의 정상 결과)
        self.external: list[str] = []

    async def call(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        return await self._cdp.call(method, params, self._session)

    def _event(self, method: str, params: dict[str, Any]) -> None:
        if method == "Runtime.exceptionThrown":
            details = params["exceptionDetails"]
            self.exceptions.append(details.get("exception", {}).get("description") or details["text"])
        elif method == "Runtime.consoleAPICalled":
            self.console.append(" ".join(str(a.get("value", a.get("description"))) for a in params["args"]))
        elif method == "Log.entryAdded":
            entry = params["entry"]
            if entry["level"] == "error" and entry["source"] != "network":
                self.browser_errors.append(entry["text"])
        elif method == "Network.requestWillBeSent":
            url = params["request"]["url"]
            if not url.startswith((self._origin + "/", "about:")):
                self.external.append(url)

    async def start(self) -> None:
        self._cdp.listen(self._session, self._event)
        for domain in ("Page", "Runtime", "Network", "Log"):
            await self.call(f"{domain}.enable")
        await self.resize(HEIGHT)
        await self.call("Emulation.setTouchEmulationEnabled", {"enabled": True, "maxTouchPoints": 5})
        await self.call("Emulation.setSafeAreaInsetsOverride", {"insets": SAFE_AREA})
        await self.color_scheme("dark")
        await self.call("Page.addScriptToEvaluateOnNewDocument", {"source": """
            window.__violations = [];
            document.addEventListener('securitypolicyviolation', (e) => window.__violations.push(e.violatedDirective + ' ' + e.blockedURI));
        """})

    async def resize(self, height: int) -> None:
        await self.call("Emulation.setDeviceMetricsOverride", {"width": WIDTH, "height": height, "deviceScaleFactor": 3, "mobile": True})

    async def color_scheme(self, name: str) -> None:
        await self.call("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-color-scheme", "value": name}]})

    async def goto(self, url: str) -> None:
        result = await self.call("Page.navigate", {"url": url})
        assert not result.get("errorText"), result

    async def evaluate(self, expression: str) -> Any:
        reply = await self.call("Runtime.evaluate", {"expression": expression, "returnByValue": True, "awaitPromise": True})
        if "exceptionDetails" in reply:
            details = reply["exceptionDetails"]
            raise AssertionError(details.get("exception", {}).get("description") or details["text"])
        return reply["result"].get("value")

    # -- 기다리기 -------------------------------------------------------------------------------------------------
    async def until(self, check: Callable[[], Awaitable[Any]], what: str, timeout: float = 10) -> Any:
        """`check`가 참인 값을 줄 때까지 되묻고 그 값을 돌려준다."""
        deadline = time.monotonic() + timeout
        while True:
            value = await check()
            if value:
                return value
            if time.monotonic() > deadline:
                raise AssertionError(f"{timeout}초 안에 되지 않았다: {what}\n--- 화면 글 ---\n{await self.evaluate('document.body.innerText')}")
            await asyncio.sleep(POLL_SECONDS)

    async def _find(self, selector: str, expression: str) -> Any:
        return await self.evaluate(f"(() => {{ const selector = {json.dumps(selector)}; {_VISIBLE} return {expression}; }})()")

    async def texts(self, selector: str) -> list[str]:
        return await self._find(selector, "found.map((el) => el.innerText.trim())")

    async def count(self, selector: str) -> int:
        return await self._find(selector, "found.length")

    async def attrs(self, selector: str, name: str) -> list[str | None]:
        return await self._find(selector, f"found.map((el) => el.getAttribute({json.dumps(name)}))")

    async def box(self, selector: str) -> dict[str, float]:
        """화면에 보이는 첫 요소의 자리(배치 뷰포트 기준)."""
        await self.shows(selector)
        return await self._find(selector, "found[0].getBoundingClientRect().toJSON()")

    async def value(self, selector: str) -> str:
        return await self._find(selector, "found[0]?.value ?? null")

    async def shows(self, selector: str, text: str | None = None, timeout: float = 10) -> None:
        async def check() -> bool:
            texts = await self.texts(selector)
            return bool(texts) if text is None else any(text in item for item in texts)

        await self.until(check, f"{selector} 보임" + (f" ({text!r})" if text else ""), timeout)

    async def gone(self, selector: str, timeout: float = 10) -> None:
        async def check() -> bool:
            return await self.count(selector) == 0

        await self.until(check, f"{selector} 사라짐", timeout)

    # -- 조작 ----------------------------------------------------------------------------------------------------
    async def tap(self, selector: str, text: str | None = None) -> None:
        """눌릴 수 있을 때까지 기다렸다가 가운데를 손가락으로 누른다. 자리가 두 번 이어 같아야 누른다(움직이는 중 방지)."""
        previous: list[Any] = [None]
        wanted = "true" if text is None else f"el.innerText.includes({json.dumps(text)})"

        async def check() -> Any:
            point = await self._find(selector, f"""(() => {{
                const el = found.find((el) => {wanted});
                if (!el || el.disabled || el.closest('[inert]')) return null;
                el.scrollIntoView({{block: 'nearest'}});
                const box = el.getBoundingClientRect();
                const x = box.x + box.width / 2, y = box.y + box.height / 2;
                const hit = document.elementFromPoint(x, y);
                return hit && el.contains(hit) ? [x, y] : null;
            }})()""")
            stable = point is not None and point == previous[0]
            previous[0] = point
            return point if stable else None

        x, y = await self.until(check, f"{selector} 누를 수 있음" + (f" ({text!r})" if text else ""))
        await self.call("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [{"x": x, "y": y}]})
        await self.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

    async def type(self, selector: str, text: str) -> None:
        """입력칸을 눌러 초점이 온 뒤 글을 넣는다. 있던 글 뒤에 붙는다."""
        await self.tap(selector)

        async def focused() -> bool:
            return await self._find(selector, "found.includes(document.activeElement)")

        await self.until(focused, f"{selector} 초점")
        await self.call("Input.insertText", {"text": text})

    async def shot(self, name: str) -> None:
        if self._shots is None:
            return
        data = await self.call("Page.captureScreenshot", {"format": "png"})
        self._shots.mkdir(parents=True, exist_ok=True)
        (self._shots / f"{name}.png").write_bytes(base64.b64decode(data["data"]))

    # -- 끝 확인 --------------------------------------------------------------------------------------------------
    async def assert_clean(self) -> None:
        """외부 요청·예외·콘솔·CSP 위반이 없고 브라우저 저장소가 비어 있다."""
        stored = await self.evaluate("""(async () => ({
            local: localStorage.length, session: sessionStorage.length,
            databases: (await indexedDB.databases()).length, caches: (await caches.keys()).length,
            workers: (await navigator.serviceWorker.getRegistrations()).length, cookie: document.cookie,
            violations: window.__violations,
        }))()""")
        assert stored == {"local": 0, "session": 0, "databases": 0, "caches": 0, "workers": 0, "cookie": "", "violations": []}
        assert self.external == []
        assert self.exceptions == []
        assert self.console == []
        assert self.browser_errors == []


@asynccontextmanager
async def open_page(endpoint: str, origin: str) -> AsyncIterator[Page]:
    """새 브라우저 컨텍스트(쿠키·저장소가 비어 있음)의 페이지. `HEJO_WEBAPP_SHOTS` 폴더를 준 때만 캡처를 남긴다."""
    shots = os.environ.get("HEJO_WEBAPP_SHOTS")
    async with connect(endpoint, max_size=None, ping_interval=None) as socket:
        cdp = Cdp(socket)
        context = (await cdp.call("Target.createBrowserContext"))["browserContextId"]
        try:
            target = (await cdp.call("Target.createTarget", {"url": "about:blank", "browserContextId": context}))["targetId"]
            session = (await cdp.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
            page = Page(cdp, session, origin, Path(shots) if shots else None)
            await page.start()
            yield page
        finally:
            with contextlib.suppress(Exception):
                await cdp.call("Target.disposeBrowserContext", {"browserContextId": context})
            await cdp.close()
