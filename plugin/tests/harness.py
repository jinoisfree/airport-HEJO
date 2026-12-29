"""시험 도우미: Hermes 대시보드 로더 흉내, 테스트용 앱·ASGI 클라이언트, SSE 수신기, 시계, 값 종류 비교."""

from __future__ import annotations

import asyncio
import base64
import functools
import hashlib
import importlib.util
import json
import subprocess
import sys
import uuid
from collections import Counter
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, AsyncIterator, Callable
from urllib.parse import urlsplit

import httpx
from fastapi import FastAPI

from fake_customers import FakeCustomerSessions
from fake_cron import FakeCron
from fake_hermes import FakeHermes
from hejo_app import runtime as rt_mod
from hejo_app.artifacts import guide as artifact_guide
from hejo_app.format_guide import GUIDE_TEXT, SKILL_LINE
from hejo_app.runtime import Runtime, build_runtime

PLUGIN_ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = PLUGIN_ROOT.parent
MOUNT_PREFIX = "/api/plugins/hejo_app"


def async_test(fn: Callable[..., Any]) -> Callable[..., Any]:
    """`async def` 시험을 새 이벤트 루프 하나에서 돌린다(루프에 묶이는 객체는 모두 그 안에서 만든다)."""

    @functools.wraps(fn)
    def wrapper(*args: Any, **kwargs: Any) -> Any:
        return asyncio.run(fn(*args, **kwargs))

    return wrapper


class TestClock:
    __test__ = False  # pytest가 시험 클래스로 모으지 않게

    def __init__(self, start: str = "2026-01-01T00:00:00+00:00") -> None:
        self.current = datetime.fromisoformat(start)

    def now(self) -> datetime:
        return self.current

    def advance(self, seconds: float) -> None:
        self.current += timedelta(seconds=seconds)


# -- 서식 안내 떼기 ----------------------------------------------------------------------------------------------
def attached(context_block: str | None) -> str | None:
    """`context_block`에서 첫 전달에 붙는 서식 안내(10단계 추가 7)와 그 뒤의 아티팩트 안내(9.8절)를 떼고 맥락 붙이기 부분만 돌려준다(없으면 None)."""
    context_block = without_artifact_guide(context_block)
    for guide in (f"{GUIDE_TEXT}\n{SKILL_LINE}", GUIDE_TEXT):  # 스킬 줄은 플러그인 전체 사본이 있는 직원에게만 붙는다
        if context_block and context_block.startswith(guide):
            context_block = context_block[len(guide):].lstrip("\n")
    return context_block or None


def without_artifact_guide(context_block: str | None) -> str | None:
    """세션 첫 전달에 서식 안내와 별도로 붙는 아티팩트 안내만 뗀다. 그 자리와 횟수는 `test_artifact_integration.py`가 본다."""
    if not context_block:
        return context_block
    for guide in (f"{artifact_guide.GUIDE_TEXT}\n{artifact_guide.FILE_LINE}", artifact_guide.GUIDE_TEXT):
        context_block = context_block.replace(guide + "\n\n", "", 1)
    return context_block


# -- Hermes 대시보드 플러그인 로더 흉내 ------------------------------------------------------------------------------
def load_dashboard_plugin(plugin_dir: Path, app: FastAPI) -> str:
    """`hermes_cli/web_server_dashboard.py::_mount_plugin_api_routes`가 하는 일을 그대로 따라 한다(로더 코드는 import하지 않는다).

    `<plugin_dir>/dashboard/manifest.json` 읽기 → `api` 상대 경로가 dashboard 폴더 안인지 확인 → 그 파일을
    `spec_from_file_location`으로 로드(`sys.modules`에 먼저 등록) → `router` 속성을 `/api/plugins/<name>` 아래에 마운트.
    마운트한 이름을 돌려준다.
    """
    dashboard_dir = plugin_dir / "dashboard"
    data = json.loads((dashboard_dir / "manifest.json").read_text(encoding="utf-8-sig"))
    name = data.get("name", plugin_dir.name)
    api_field = data.get("api")
    assert isinstance(api_field, str) and api_field.strip(), "manifest에 api가 없다"
    assert not Path(api_field).is_absolute(), "api는 상대 경로여야 한다"
    api_path = dashboard_dir / api_field
    api_path.resolve().relative_to(dashboard_dir.resolve())  # dashboard 밖이면 ValueError
    assert api_path.exists(), "api 파일이 없다"
    module_name = f"hermes_dashboard_plugin_{name}"
    spec = importlib.util.spec_from_file_location(module_name, api_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = mod
    try:
        spec.loader.exec_module(mod)
    except Exception:
        sys.modules.pop(module_name, None)
        raise
    router = getattr(mod, "router", None)
    assert router is not None, "api 파일에 router가 없다"
    app.include_router(router, prefix=f"/api/plugins/{name}")
    return name


def mounted_app(plugin_dir: Path = PLUGIN_ROOT) -> FastAPI:
    app = FastAPI()
    load_dashboard_plugin(plugin_dir, app)
    return app


# -- 환경 ---------------------------------------------------------------------------------------------------------
@dataclass
class Env:
    app: FastAPI
    client: httpx.AsyncClient
    runtime: Runtime
    fake: FakeHermes
    clock: TestClock
    home: Path
    customers: FakeCustomerSessions
    cron: FakeCron

    async def request(self, method: str, path: str, *, body: Any = None, query: dict[str, Any] | None = None,
                      headers: dict[str, str] | None = None) -> httpx.Response:
        full = path if path.startswith("/api/") else MOUNT_PREFIX + path
        kwargs: dict[str, Any] = {"params": query, "headers": headers}
        if body is not None:
            kwargs["json"] = body
        return await self.client.request(method, full, **kwargs)

    async def get(self, path: str, **query: Any) -> httpx.Response:
        return await self.request("GET", path, query=query or None)

    async def post(self, path: str, body: Any = None) -> httpx.Response:
        return await self.request("POST", path, body=body)

    async def put(self, path: str, body: Any) -> httpx.Response:
        return await self.request("PUT", path, body=body)

    async def delete(self, path: str) -> httpx.Response:
        return await self.request("DELETE", path)

    async def ok(self, response: httpx.Response, status: int = 200) -> Any:
        assert response.status_code == status, f"{response.status_code} {response.text}"
        return response.json()

    def stream(self, path: str = "/events", **query: Any) -> "SseStream":
        return SseStream(self.app, MOUNT_PREFIX + path, query)

    async def idle(self) -> None:
        await asyncio.wait_for(self.runtime.engine.idle(), timeout=10)


@asynccontextmanager
async def make_env(
    home: Path,
    *,
    fake: FakeHermes | None = None,
    clock: TestClock | None = None,
    retention: int | None = None,
    keepalive_seconds: float = 15,
    install: bool = True,
    customers: FakeCustomerSessions | None = None,
    cron: FakeCron | None = None,
) -> AsyncIterator[Env]:
    fake = fake or FakeHermes.with_team()
    clock = clock or TestClock()
    cron = cron or FakeCron(clock)  # Hermes 예약 대역(점검은 시험이 `runtime.service.schedules.tick()`으로 부른다)
    customers = customers or FakeCustomerSessions()  # 고객 세션 읽기 대역(주기 작업은 켜지 않고 시험이 `runtime.customers.run_once()`를 부른다)
    kwargs: dict[str, Any] = {"clock": clock, "keepalive_seconds": keepalive_seconds, "customers": customers, "cron": cron}
    if retention is not None:
        kwargs["retention"] = retention
    runtime = build_runtime(home, fake, fake, **kwargs)
    if install:
        rt_mod.install(runtime)
    app = mounted_app()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:9119") as client:
        env = Env(app=app, client=client, runtime=runtime, fake=fake, clock=clock, home=home, customers=customers, cron=cron)
        try:
            yield env
        finally:
            await runtime.shutdown()


# -- SSE ---------------------------------------------------------------------------------------------------------
@dataclass
class SseEvent:
    id: str
    event: str
    data_lines: list[str]

    @property
    def data(self) -> Any:
        return json.loads("\n".join(self.data_lines))

    @property
    def seq(self) -> int:
        return int(self.id.rsplit("-", 1)[1])


def parse_sse(text: str) -> tuple[list[SseEvent], list[str], list[str]]:
    """SSE 본문 → (이벤트들, 주석 줄들, `retry:` 줄들). 표준 형식: 빈 줄이 블록을 가르고 `data:`는 여러 줄일 수 있다."""
    events: list[SseEvent] = []
    comments: list[str] = []
    retries: list[str] = []
    for block in text.split("\n\n"):
        if not block.strip("\n"):
            continue
        event_id, name, data_lines = "", "", []
        for line in block.split("\n"):
            if line.startswith(":"):
                comments.append(line)
            elif line.startswith("retry:"):
                retries.append(line)
            elif line.startswith("id:"):
                event_id = line[3:].removeprefix(" ")
            elif line.startswith("event:"):
                name = line[6:].removeprefix(" ")
            elif line.startswith("data:"):
                data_lines.append(line[5:].removeprefix(" "))
        if name:
            events.append(SseEvent(event_id, name, data_lines))
    return events, comments, retries


class SseStream:
    """ASGI 앱을 직접 불러 응답 본문 조각을 끝나기 전에 읽는다(httpx 전송기는 끝나는 응답만 돌려줘 SSE에 못 쓴다)."""

    def __init__(self, app: FastAPI, path: str, query: dict[str, Any] | None = None, headers: dict[str, str] | None = None):
        self.app, self.path = app, path
        self.query = {k: str(v) for k, v in (query or {}).items()}
        self.extra_headers = headers or {}
        self.status: int | None = None
        self.response_headers: dict[str, str] = {}
        self._text = ""
        self._recv: asyncio.Queue = asyncio.Queue()
        self._out: asyncio.Queue = asyncio.Queue()
        self._task: asyncio.Task | None = None
        self.finished = False

    async def __aenter__(self) -> "SseStream":
        await self.start()
        return self

    async def __aexit__(self, *exc: Any) -> None:
        await self.close()

    async def start(self) -> None:
        from urllib.parse import urlencode

        headers = [(b"host", b"127.0.0.1:9119"), (b"accept", b"text/event-stream")]
        headers += [(k.lower().encode(), v.encode()) for k, v in self.extra_headers.items()]
        scope = {
            "type": "http", "asgi": {"version": "3.0", "spec_version": "2.3"}, "http_version": "1.1", "method": "GET",
            "scheme": "http", "path": self.path, "raw_path": self.path.encode(), "root_path": "",
            "query_string": urlencode(self.query).encode(), "headers": headers,
            "client": ("127.0.0.1", 50000), "server": ("127.0.0.1", 9119),
        }
        await self._recv.put({"type": "http.request", "body": b"", "more_body": False})

        async def receive() -> dict:
            return await self._recv.get()

        async def send(message: dict) -> None:
            await self._out.put(message)

        async def run() -> None:
            try:
                await self.app(scope, receive, send)
            finally:
                await self._out.put({"type": "_finished"})

        self._task = asyncio.create_task(run())
        start = await self._next_message()
        assert start["type"] == "http.response.start", start
        self.status = start["status"]
        self.response_headers = {k.decode().lower(): v.decode() for k, v in start["headers"]}

    async def _next_message(self, timeout: float = 5.0) -> dict:
        return await asyncio.wait_for(self._out.get(), timeout)

    async def _pump(self, timeout: float) -> bool:
        """본문 조각 하나를 읽어 `_text`에 보탠다. 응답이 끝났으면 False."""
        if self.finished:
            return False
        message = await self._next_message(timeout)
        if message["type"] == "http.response.body":
            self._text += message.get("body", b"").decode("utf-8")
            if not message.get("more_body", False):
                self.finished = True
        elif message["type"] == "_finished":
            self.finished = True
        return not self.finished

    async def read_all(self) -> str:
        """끝나는 응답(오류 본문 등)을 끝까지 읽는다."""
        while await self._pump(5.0):
            pass
        return self._text

    @property
    def text(self) -> str:
        return self._text

    async def read_until(self, predicate: Callable[[str], bool], timeout: float = 5.0) -> str:
        loop = asyncio.get_running_loop()
        deadline = loop.time() + timeout
        while not predicate(self._text):
            remaining = deadline - loop.time()
            if remaining <= 0:
                raise AssertionError(f"SSE에서 기다린 내용이 오지 않았다. 지금까지: {self._text!r}")
            await self._pump(remaining)
        return self._text

    async def events(self, count: int, timeout: float = 5.0) -> list[SseEvent]:
        """이벤트가 `count`개 모일 때까지 읽어 돌려준다(그 이상 와 있으면 전부)."""
        await self.read_until(lambda t: len(parse_sse(t)[0]) >= count, timeout)
        return parse_sse(self._text)[0]

    async def close(self) -> None:
        if self._task is None:
            return
        if not self._task.done():
            await self._recv.put({"type": "http.disconnect"})
            try:
                await asyncio.wait_for(asyncio.shield(self._task), 3)
            except (asyncio.TimeoutError, asyncio.CancelledError):
                self._task.cancel()
                await asyncio.gather(self._task, return_exceptions=True)
        self._task = None


# -- 값 종류 비교(계약 예시 대조) ------------------------------------------------------------------------------------
def kind_of(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "bool"
    if isinstance(value, (int, float)):
        return "number"
    if isinstance(value, str):
        return "str"
    if isinstance(value, list):
        return "list"
    if isinstance(value, dict):
        return "dict"
    return type(value).__name__


def shape_diff(expected: Any, actual: Any, path: str = "$") -> list[str]:
    """예시(expected)와 실제 응답(actual)의 키 집합·값 종류 차이. 배열은 길이가 같아야 하고 원소마다 비교한다."""
    problems: list[str] = []
    ek, ak = kind_of(expected), kind_of(actual)
    if ek != ak:
        return [f"{path}: 종류 {ek} != {ak}"]
    if ek == "dict":
        for key in sorted(set(expected) | set(actual)):
            if key not in actual:
                problems.append(f"{path}.{key}: 응답에 없음")
            elif key not in expected:
                problems.append(f"{path}.{key}: 예시에 없는 키")
            else:
                problems += shape_diff(expected[key], actual[key], f"{path}.{key}")
    elif ek == "list":
        if len(expected) != len(actual):
            problems.append(f"{path}: 배열 길이 {len(expected)} != {len(actual)}")
        for i, (e, a) in enumerate(zip(expected, actual)):
            problems += shape_diff(e, a, f"{path}[{i}]")
    return problems


# -- 자주 쓰는 준비 ------------------------------------------------------------------------------------------------
async def new_topic(env: Env, members: tuple[str, ...] = ("mira", "atlas"), lead: str | None = None,
                    title: str = "주제", name: str = "프로젝트") -> tuple[str, str]:
    """프로젝트(직원 `members`, 담당 `lead`)와 그 안의 주제 하나를 공개 API로 만든다. (project_id, topic_id)."""
    body: dict[str, Any] = {"name": name, "members": list(members)}
    if lead:
        body["lead"] = lead
    project = await env.ok(await env.post("/projects", body), 201)
    topic = await env.ok(await env.post(f"/projects/{project['id']}/topics", {"title": title}), 201)
    return project["id"], topic["id"]


async def send(env: Env, topic_id: str, text: str, to: list[str] | None = None) -> dict[str, Any]:
    body: dict[str, Any] = {"text": text}
    if to is not None:
        body["to"] = to
    return await env.ok(await env.post(f"/topics/{topic_id}/messages", body), 201)


async def messages(env: Env, topic_id: str, limit: int = 100) -> list[dict[str, Any]]:
    return (await env.ok(await env.get(f"/topics/{topic_id}/messages", limit=limit)))["items"]


def run_counts(env: Env) -> list[int]:
    """글과 직원마다 Hermes가 새로 실행한 횟수(처음 실행한 순서). 번호로 세면 새 번호로 두 번 실행한 것을 놓치므로 글로 묶는다."""
    asked = [env.runtime.store.one("SELECT message_id, recipient_profile FROM deliveries WHERE id = ?", (call["delivery_id"],))
             for call in env.fake.calls_of("run_turn")]
    return list(Counter(tuple(row) for row in asked).values())


async def settle(env: Env, ticks: int = 20) -> None:
    """이벤트 루프를 몇 번 돌려 대기 중인 후속 작업(스레드 호출 결과 반영 등)이 진행되게 한다."""
    for _ in range(ticks):
        await asyncio.sleep(0)
    await asyncio.sleep(0.01)


async def wait_for(predicate: Callable[[], bool], timeout: float = 5.0) -> None:
    loop = asyncio.get_running_loop()
    deadline = loop.time() + timeout
    while not predicate():
        if loop.time() > deadline:
            raise AssertionError("기다린 조건이 충족되지 않았다")
        await asyncio.sleep(0.005)


class DeviceKey:
    """시험용 승인 기기 한 대(P-256, `/usr/bin/openssl`). 실제 보안 칩·키체인·관리자 폴더를 쓰지 않는다."""

    def __init__(self, folder: Path):
        self._pem = Path(folder) / f"device-{uuid.uuid4().hex}.pem"
        self._openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(self._pem))
        self.key = self._openssl("ec", "-in", str(self._pem), "-pubout", "-outform", "DER")[-65:]   # x963(0x04 + x + y)
        self.id = hashlib.sha256(self.key).hexdigest()
        self.content = base64.b64encode(self.key).decode()                                          # 등록부 파일의 내용

    @staticmethod
    def _openssl(*args: str, data: bytes = b"") -> bytes:
        return subprocess.run(["/usr/bin/openssl", *args], input=data, capture_output=True, check=True, timeout=10).stdout

    def sign(self, data: bytes) -> str:
        return base64.b64encode(self._openssl("dgst", "-sha256", "-sign", str(self._pem), data=data)).decode()

    def proof(self, ticket: dict, digest: str, *, device: str | None = None) -> dict:
        """계약 6절 **기기 서명**의 `consent`. 서명 글은 시험이 따로 적는다(서버 코드로 만들지 않는다)."""
        device = device or self.id
        text = f"HEJO-Studio-consent-v1\n{device}\n{digest}\n{ticket['nonce']}\n{ticket['expires']}"
        return {"device": device, "nonce": ticket["nonce"], "expires": ticket["expires"], "signature": self.sign(text.encode())}


def sha(data):
    return hashlib.sha256(data.encode() if isinstance(data, str) else data).digest()


def encoded(raw):
    return base64.b64encode(raw).decode()


def base64url(raw):
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


class PasskeyDevice(DeviceKey):
    """시험용 아이폰의 passkey. 브라우저가 돌려주는 WebAuthn 응답을 서버 코드 없이 표준의 모양대로 만든다."""

    def __init__(self, folder: Path, origin: str = "https://hejo.example.com", credential: bytes = b"cred_example_1"):
        super().__init__(folder)
        self.origin, self.credential_id = origin, base64url(credential)
        self.content = f"HEJO-passkey-v1 {self.content} {self.credential_id} {origin}"

    def proof(self, ticket, digest, *, named="passkey", rp=None, flags=0x1D, rest=bytes(4), edit=lambda client: client, **said):
        """flags의 0x1D는 동기화되는 passkey가 Face ID를 받은 값이다. said로 응답의 칸을 바꾸고 `...`이면 뺀다."""
        text = f"HEJO-Studio-consent-v1\n{named}\n{digest}\n{ticket['nonce']}\n{ticket['expires']}"
        fields = dict(type="webauthn.get", challenge=base64url(sha(text)), origin=self.origin, crossOrigin=False) | said
        fields = {name: value for name, value in fields.items() if value is not ...}
        client = edit(json.dumps(fields, separators=(",", ":")).encode())
        authenticator = sha(rp or urlsplit(self.origin).hostname) + bytes([flags]) + rest
        return dict(device=self.id, nonce=ticket["nonce"], expires=ticket["expires"],
                    signature=self.sign(authenticator + sha(client)), authenticator_data=encoded(authenticator),
                    client_data=encoded(client))
