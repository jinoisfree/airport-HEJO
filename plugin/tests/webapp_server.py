"""웹앱 시험용 대역 서버: 실제 `hejo_app` 라우터·DB·이벤트 버스 + 가짜 직원(`FakeHermes`)을 127.0.0.1 소켓으로 내보낸다.

손으로 쓴 것은 Hermes 쪽 세 가지뿐이다: 로그인 게이트, `/dashboard-plugins/` 파일 제공, HTTP 소켓과 ASGI의 연결.
HEJO API는 흉내 내지 않는다. 장애 주입은 모두 라우터 바깥에서 한다(라우터는 장애를 모른다).

손으로 확인할 때(임시 폴더에서 돌고 끝나면 지운다): `cd plugin && uv run python tests/webapp_server.py --demo`
"""

from __future__ import annotations

import sys
from pathlib import Path

if __name__ == "__main__":  # pytest 밖에서는 conftest가 하는 준비(경로, 실제 홈 방어)를 직접 한다
    sys.path[:0] = [str(Path(__file__).resolve().parents[1]), str(Path(__file__).resolve().parent)]
    import home_guard

    home_guard.install()

import argparse
import asyncio
import contextlib
import json
import os
import re
import secrets
import signal
import tempfile
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from http.cookies import SimpleCookie
from typing import Any, AsyncIterator, Awaitable, Callable
from urllib.parse import quote, unquote

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, ToolEnd, ToolStart, Wait, example
from harness import MOUNT_PREFIX, PLUGIN_ROOT, Env, make_env, new_topic, send
from hejo_app.clock import SystemClock

APP_PATH = "/dashboard-plugins/hejo_app/webapp/index.html"
FORBIDDEN_PORTS = {9119, 9333, 9334}
HEAD = "default"
MAX_BODY = 8 * 1024 * 1024

# Hermes `dashboard_auth/middleware.py`·`public_paths.py`의 로그인 없이 열리는 경로.
PUBLIC_PREFIXES = (
    "/auth/login", "/auth/callback", "/auth/native/authorize", "/auth/native/token", "/auth/native/refresh",
    "/auth/password-login", "/auth/logout", "/login", "/api/auth/providers", "/api/mcp/oauth/callback/",
    "/assets/", "/dashboard-plugins/", "/favicon.ico", "/ds-assets/", "/fonts/", "/fonts-terminal/",
)
PUBLIC_PATHS = {
    "/api/health", "/api/status", "/api/config/defaults", "/api/config/schema", "/api/model/info",
    "/api/dashboard/themes", "/api/dashboard/plugins", "/api/cron/fire", "/apple-touch-icon.png", "/notification-worker.js",
}
SAFE_METHODS = {"GET", "HEAD", "OPTIONS", "TRACE"}
# Hermes `web_routers/dashboard_ui.py`의 허용 확장자. 그 밖은 404다.
ASSET_TYPES = {
    ".js": "application/javascript", ".mjs": "application/javascript", ".css": "text/css", ".json": "application/json",
    ".html": "text/html", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".gif": "image/gif", ".webp": "image/webp", ".ico": "image/x-icon", ".woff2": "font/woff2", ".woff": "font/woff",
    ".ttf": "font/ttf", ".otf": "font/otf", ".map": "application/json",
}
COOKIE = "hermes_session_at"
PROVIDER_COOKIE = "hermes_session_provider"
COOKIE_ATTRS = "Path=/; HttpOnly; SameSite=Lax"
PROVIDER = "example-password"

Message = dict[str, Any]
Send = Callable[[Message], Awaitable[None]]


@dataclass(frozen=True)
class User:
    username: str
    password: str
    user_id: str
    display_name: str


OWNER = User("user@example.com", "pw_example_1", "user_example_1", "Example User")
OTHER = User("other@example.com", "pw_example_2", "user_example_2", "Other User")


@dataclass
class Request:
    method: str
    path: str
    query: str
    status: int | None = None  # None이면 응답을 보내지 못했다


@dataclass
class Hold:
    """맞는 요청을 라우터가 처리한 **뒤** 응답만 붙잡는다."""

    method: str
    pattern: str
    reached: asyncio.Event = field(default_factory=asyncio.Event)
    released: asyncio.Event = field(default_factory=asyncio.Event)

    def release(self) -> None:
        self.released.set()


class _Dropped(Exception):
    """응답 없이 연결을 끊는다."""


class _Connection:
    """ASGI `send`를 HTTP/1.1 응답으로 쓴다. 길이를 모르는 본문은 chunked로 보낸다."""

    def __init__(self, writer: asyncio.StreamWriter, method: str) -> None:
        self.writer, self.method = writer, method
        self._start: Message | None = None
        self._chunked = False

    async def send(self, message: Message) -> None:
        if message["type"] == "http.response.start":
            self._start = message
            return
        if self._start is not None:
            self._write_head(self._start)
            self._start = None
        body = message.get("body", b"")
        if body and self.method != "HEAD":
            self.writer.write(b"%x\r\n%s\r\n" % (len(body), body) if self._chunked else body)
        if not message.get("more_body", False) and self._chunked:
            self.writer.write(b"0\r\n\r\n")
        await self.writer.drain()

    def _write_head(self, start: Message) -> None:
        status = start["status"]
        headers = [(k.decode("latin-1"), v.decode("latin-1")) for k, v in start.get("headers", [])]
        sized = any(k.lower() == "content-length" for k, _ in headers)
        self._chunked = not sized and status not in (204, 304)
        if self._chunked:
            headers.append(("Transfer-Encoding", "chunked"))
        # 연결을 다시 쓰면 끊긴 요청을 브라우저가 스스로 한 번 더 보내 장애 시험의 뜻이 흐려진다.
        headers.append(("Connection", "close"))
        lines = [f"HTTP/1.1 {status} {status}", *(f"{k}: {v}" for k, v in headers)]
        self.writer.write(("\r\n".join(lines) + "\r\n\r\n").encode("latin-1"))

    def abort(self) -> None:
        self.writer.transport.abort()


@dataclass(eq=False)
class _Stream:
    connection: _Connection
    stalled: bool = False


async def _respond(send_: Send, status: int, body: bytes, content_type: str, headers: list[tuple[str, str]] = ()) -> None:
    raw = [("Content-Type", content_type), ("Content-Length", str(len(body))), *headers]
    await send_({"type": "http.response.start", "status": status, "headers": [(k.encode(), v.encode()) for k, v in raw]})
    await send_({"type": "http.response.body", "body": body})


async def _json(send_: Send, status: int, value: Any, headers: list[tuple[str, str]] = ()) -> None:
    await _respond(send_, status, json.dumps(value, ensure_ascii=False).encode(), "application/json", headers)


class WebappHermes(FakeHermes):
    """여러 문항 질문을 낼 수 있는 가짜 직원. 공유 게이트웨이는 한 번에 한 문항만 보내지만 계약의 `questions`는 배열이다."""

    def __init__(self) -> None:
        super().__init__()
        self.question_sets: dict[str, list[dict[str, Any]]] = {}  # request_id -> 문항들

    async def _run_turn(self, request: Any) -> AsyncIterator[Any]:
        async for event in super()._run_turn(request):
            if event["type"] == "question" and event["request_id"] in self.question_sets:
                event = {**event, "questions": self.question_sets[event["request_id"]]}
            yield event


class WebappServer:
    def __init__(self, env: Env) -> None:
        self.env = env
        self.port = 0
        self.sessions: dict[str, User] = {}
        self.requests: list[Request] = []
        self._server: asyncio.Server | None = None
        self._tasks: set[asyncio.Task] = set()
        self._streams: set[_Stream] = set()
        self._connections: set[_Connection] = set()
        self._holds: list[Hold] = []
        # 장애 주입 스위치
        self.offline = False           # 새 연결도 모두 끊는다(`go_offline`)
        self.drop_sends = 0            # 남은 횟수만큼 메시지를 저장한 뒤 응답을 끊는다
        self.head_unavailable = False  # GET /head가 503

    @property
    def fake(self) -> WebappHermes:
        return self.env.fake

    @property
    def store(self) -> Any:
        return self.env.runtime.store

    @property
    def origin(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    @property
    def url(self) -> str:
        return self.origin + APP_PATH

    # -- 장애 주입 ------------------------------------------------------------------------------------------------
    def cut_streams(self) -> None:
        for stream in list(self._streams):
            stream.connection.abort()

    def stall_streams(self) -> None:
        """지금 열린 스트림은 연결만 남고 바이트가 오지 않는다. 새로 여는 스트림은 정상이다."""
        for stream in self._streams:
            stream.stalled = True

    def go_offline(self) -> None:
        self.offline = True
        for connection in list(self._connections):
            connection.abort()

    def go_online(self) -> None:
        self.offline = False

    def expire_sessions(self) -> None:
        """모든 로그인을 무효로 한다. 열린 스트림은 Hermes처럼 그대로 둔다(게이트는 요청이 들어올 때만 본다)."""
        self.sessions.clear()

    def hold(self, method: str, pattern: str) -> Hold:
        hold = Hold(method, pattern)
        self._holds.append(hold)
        return hold

    @property
    def stream_count(self) -> int:
        return sum(not s.stalled for s in self._streams)

    def count(self, method: str, pattern: str) -> int:
        return sum(r.method == method and re.fullmatch(pattern, r.path) is not None for r in self.requests)

    # -- 소켓 ----------------------------------------------------------------------------------------------------
    async def start(self, port: int = 0) -> None:
        while True:
            self._server = await asyncio.start_server(self._accept, "127.0.0.1", port, limit=64 * 1024)
            self.port = self._server.sockets[0].getsockname()[1]
            if self.port not in FORBIDDEN_PORTS:
                return
            self._server.close()
            if port:
                raise ValueError(f"쓰지 않는 포트입니다: {port}")

    async def close(self) -> None:
        self._server.close()
        for connection in list(self._connections):
            connection.abort()
        for task in list(self._tasks):
            task.cancel()
        await asyncio.gather(*self._tasks, return_exceptions=True)

    async def _accept(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        task = asyncio.current_task()
        self._tasks.add(task)
        connection: _Connection | None = None
        watcher: asyncio.Task | None = None
        try:
            if self.offline:
                raise _Dropped
            scope, body = await self._read_request(reader, writer)
            connection = _Connection(writer, scope["method"])
            self._connections.add(connection)
            gone = asyncio.Event()
            watcher = asyncio.create_task(self._watch(reader, gone))
            pending = [{"type": "http.request", "body": body, "more_body": False}]

            async def receive() -> Message:
                if pending:
                    return pending.pop()
                await gone.wait()
                return {"type": "http.disconnect"}

            await self._handle(scope, body, receive, connection, gone)
        except _Dropped:
            writer.transport.abort()
        except (ConnectionError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, ValueError):
            pass  # 브라우저가 먼저 끊었거나 HTTP가 아닌 연결이다
        finally:
            if watcher is not None:
                watcher.cancel()
            self._connections.discard(connection)
            self._tasks.discard(task)
            writer.close()

    @staticmethod
    async def _watch(reader: asyncio.StreamReader, gone: asyncio.Event) -> None:
        with contextlib.suppress(ConnectionError):
            while await reader.read(4096):
                pass
        gone.set()

    async def _read_request(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> tuple[Message, bytes]:
        head = (await reader.readuntil(b"\r\n\r\n")).decode("latin-1")
        first, *lines = head.rstrip("\r\n").split("\r\n")
        method, target, _version = first.split(" ")
        headers = []
        for line in lines:
            name, _, value = line.partition(":")
            headers.append((name.strip().lower().encode("latin-1"), value.strip().encode("latin-1")))
        length = int(dict(headers).get(b"content-length", b"0"))
        if not 0 <= length <= MAX_BODY:
            raise ValueError("본문 길이")
        body = await reader.readexactly(length)
        raw_path, _, query = target.partition("?")
        return {
            "type": "http", "asgi": {"version": "3.0", "spec_version": "2.3"}, "http_version": "1.1", "method": method,
            "scheme": "http", "path": unquote(raw_path), "raw_path": raw_path.encode("latin-1"), "root_path": "",
            "query_string": query.encode("latin-1"), "headers": headers,
            "client": writer.get_extra_info("peername")[:2], "server": ("127.0.0.1", self.port),
        }, body

    # -- 장애 층 --------------------------------------------------------------------------------------------------
    async def _handle(self, scope: Message, body: bytes, receive: Callable, connection: _Connection, gone: asyncio.Event) -> None:
        method, path = scope["method"], scope["path"]
        record = Request(method, path, scope["query_string"].decode("latin-1"))
        self.requests.append(record)

        if path == MOUNT_PREFIX + "/events":
            stream = _Stream(connection)

            async def stream_send(message: Message) -> None:
                if message["type"] == "http.response.start":
                    record.status = message["status"]
                if not stream.stalled:
                    await connection.send(message)

            self._streams.add(stream)
            try:
                await self._gate(scope, body, receive, stream_send)
            finally:
                self._streams.discard(stream)
            return

        parts: list[Message] = []

        async def buffer(message: Message) -> None:
            parts.append(message)

        await self._gate(scope, body, receive, buffer)
        status = parts[0]["status"]
        if (self.drop_sends > 0 and status == 201 and method == "POST"
                and re.fullmatch(re.escape(MOUNT_PREFIX) + r"/topics/[^/]+/messages", path)):
            self.drop_sends -= 1
            raise _Dropped
        for hold in self._holds:
            if hold.method == method and re.fullmatch(hold.pattern, path) and not hold.released.is_set():
                hold.reached.set()
                waits = [asyncio.create_task(hold.released.wait()), asyncio.create_task(gone.wait())]
                try:
                    await asyncio.wait(waits, return_when=asyncio.FIRST_COMPLETED)
                finally:
                    for wait in waits:
                        wait.cancel()
        if self.offline:
            raise _Dropped
        record.status = status
        for part in parts:
            await connection.send(part)

    # -- Hermes 로그인 게이트 ---------------------------------------------------------------------------------------
    async def _gate(self, scope: Message, body: bytes, receive: Callable, send_: Send) -> None:
        method, path = scope["method"], scope["path"]
        cookies = SimpleCookie()
        for name, value in scope["headers"]:
            if name == b"cookie":
                cookies.load(value.decode("latin-1"))
        token = cookies[COOKIE].value if COOKIE in cookies else ""
        other_page = any(name == b"sec-fetch-site" and value.strip().lower() in (b"same-site", b"cross-site")
                         for name, value in scope["headers"])
        public = path in PUBLIC_PATHS or path.startswith(PUBLIC_PREFIXES)
        if not public or (other_page and path == "/auth/logout"):
            if token and other_page and method not in SAFE_METHODS:
                return await _json(send_, 403, {"detail": "Cookie-authenticated writes must come from this dashboard's own page."})
            if path != "/auth/logout" and token not in self.sessions:
                return await self._unauthorized(path, scope["query_string"].decode("latin-1"), bool(token), send_)
        await self._route(method, path, body, token, scope, receive, send_)

    async def _unauthorized(self, path: str, query: str, had_cookie: bool, send_: Send) -> None:
        # `next`로 돌아올 수 없는 경로: `/login`, `/auth/`, `/api`
        following = path + (f"?{query}" if query else "")
        login_url = "/login" if path.startswith(("/login", "/auth/", "/api")) else f"/login?next={quote(following, safe='')}"
        clear = self._clear_cookies() if had_cookie else []
        if not path.startswith("/api/"):
            return await _respond(send_, 302, b"", "text/plain", [("Location", login_url), *clear])
        await _json(send_, 401, {
            "error": "session_expired" if had_cookie else "unauthenticated", "detail": "Unauthorized",
            "reason": "invalid_or_expired_session" if had_cookie else "no_cookie", "login_url": login_url,
        }, clear)

    @staticmethod
    def _clear_cookies() -> list[tuple[str, str]]:
        return [("Set-Cookie", f'{name}=""; Max-Age=0; {COOKIE_ATTRS}') for name in (COOKIE, PROVIDER_COOKIE)]

    async def _route(self, method: str, path: str, body: bytes, token: str, scope: Message, receive: Callable, send_: Send) -> None:
        if path.startswith(MOUNT_PREFIX + "/"):
            if self.head_unavailable and method == "GET" and path == MOUNT_PREFIX + "/head":
                return await _json(send_, 503, {"error": {"code": "hermes_unavailable", "message": "시험용 장애"}})
            return await self.env.app(scope, receive, send_)
        if path.startswith("/dashboard-plugins/") and method in ("GET", "HEAD"):
            return await self._asset(path, send_)
        if (method, path) == ("GET", "/api/status"):
            return await _json(send_, 200, example("hermes/status-gated.json")["response"])
        if (method, path) == ("GET", "/api/auth/providers"):
            return await _json(send_, 200, example("hermes/auth-providers-ok.json")["response"])
        if (method, path) == ("GET", "/api/auth/me"):
            user = self.sessions[token]
            return await _json(send_, 200, {**example("hermes/auth-me-ok.json")["response"], "user_id": user.user_id,
                                            "email": user.username, "display_name": user.display_name})
        if (method, path) == ("POST", "/auth/password-login"):
            return await self._login(body, send_)
        if (method, path) == ("POST", "/auth/logout"):
            self.sessions.pop(token, None)
            return await _respond(send_, 302, b"", "text/plain", [("Location", "/login"), *self._clear_cookies()])
        if (method, path) == ("GET", "/login"):
            return await _respond(send_, 200, "<!doctype html><title>로그인</title>Hermes 로그인 화면 대역".encode(), "text/html; charset=utf-8")
        await _json(send_, 404, {"detail": "Not Found"})

    async def _login(self, body: bytes, send_: Send) -> None:
        try:
            form = json.loads(body)
            provider, username, password = form["provider"], form["username"], form["password"]
        except (ValueError, KeyError, TypeError):
            return await _json(send_, 422, {"detail": "Invalid body"})
        if provider != PROVIDER:
            return await _json(send_, 404, {"detail": "Unknown provider"})
        user = next((u for u in (OWNER, OTHER) if (u.username, u.password) == (username, password)), None)
        if user is None:
            return await _json(send_, 401, {"detail": "Invalid credentials"})
        token = "tok_" + secrets.token_hex(8)
        self.sessions[token] = user
        await _json(send_, 200, {"ok": True, "next": form.get("next") or "/"}, [
            ("Set-Cookie", f"{COOKIE}={token}; {COOKIE_ATTRS}"), ("Set-Cookie", f"{PROVIDER_COOKIE}={PROVIDER}; {COOKIE_ATTRS}"),
        ])

    @staticmethod
    async def _asset(path: str, send_: Send) -> None:
        name, _, file_path = path.removeprefix("/dashboard-plugins/").partition("/")
        if name != "hejo_app":
            return await _json(send_, 404, {"detail": "Plugin not found"})
        base = (PLUGIN_ROOT / "dashboard").resolve()
        target = (base / file_path).resolve()
        if not target.is_relative_to(base):
            return await _json(send_, 403, {"detail": "Path traversal blocked"})
        media_type = ASSET_TYPES.get(target.suffix.lower())
        if not target.is_file() or media_type is None:
            return await _json(send_, 404, {"detail": "File not found"})
        if media_type.startswith("text/"):
            media_type += "; charset=utf-8"
        await _respond(send_, 200, target.read_bytes(), media_type, [("Cache-Control", "no-store, no-cache, must-revalidate")])


@asynccontextmanager
async def webapp_server(home: Path, *, fake: WebappHermes | None = None, retention: int | None = None,
                        port: int = 0) -> AsyncIterator[WebappServer]:
    if fake is None:
        fake = WebappHermes()
    for name, display, role in (("mira", "Mira", "writer"), ("nova", "Nova", "researcher"), ("atlas", "Atlas", "developer")):
        fake.add_profile(name, display, role)
    fake.add_profile(HEAD, "Hermes")
    async with make_env(home, fake=fake, clock=SystemClock(), retention=retention) as env:
        server = WebappServer(env)
        await server.start(port)
        try:
            yield server
        finally:
            await server.close()


# -- 앞 상태 ------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class World:
    project_id: str
    topic_id: str
    other_topic_id: str


async def build_world(env: Env) -> World:
    """직원 둘이 있는 프로젝트, 주고받은 글이 있는 주제 하나와 빈 주제 하나. 모두 공개 API로 만든다."""
    project_id, topic_id = await new_topic(env, members=("mira", "atlas"), lead="mira", title="주간 계획", name="랜딩 페이지")
    other = await env.ok(await env.post(f"/projects/{project_id}/topics", {"title": "헤드라인 후보"}), 201)
    env.fake.script("mira", Complete(text="이번 주 할 일을 정리했어요."))
    await send(env, topic_id, "이번 주 계획을 알려 줘")
    await env.idle()
    return World(project_id, topic_id, other["id"])


async def assign_head(env: Env, title: str = "오늘 할 일") -> tuple[str, str]:
    """헤드를 지정하고 관제실에 주제 하나를 만든다. (관제실 project_id, topic_id)."""
    env.fake.toolset_configured["hejo_head"] = True
    revision = (await env.ok(await env.get("/head")))["revision"]
    head = await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
    topic = await env.ok(await env.post(f"/projects/{head['project_id']}/topics", {"title": title}), 201)
    return head["project_id"], topic["id"]


# -- 손으로 확인할 때 -----------------------------------------------------------------------------------------------
SCRIPT_TEXT = (
    "<script>window.__pwned = 1</script>\n\n<img src=x onerror=\"window.__pwned = 2\">\n\n"
    "<svg onload=\"window.__pwned = 3\"></svg>\n\n[눌러 보세요](javascript:window.__pwned=4)"
)


class DemoHermes(WebappHermes):
    """보낸 글의 낱말에 따라 반응한다: 허락, 결제, 질문, 스크립트. 그 밖에는 조금씩 답한다."""

    def __init__(self) -> None:
        super().__init__()
        self._demo_ids = iter(range(1, 1_000_000))

    @staticmethod
    def _pause(seconds: float) -> Wait:
        gate = Gate()
        asyncio.get_running_loop().call_later(seconds, gate.open)
        return Wait(gate)

    async def _run_turn(self, request: Any) -> AsyncIterator[Any]:
        if self._scripts.get(request.session.profile):  # 앞 상태를 만들 때 정해 둔 답
            async for event in super()._run_turn(request):
                yield event
            return
        text, number = request.text, next(self._demo_ids)
        request_id = f"req_demo_{number}"
        if "결제" in text:
            steps = [Approval(request_id=request_id, tool_name="browser_vault", pattern_key="vault-payment"), Complete(text="결제를 멈췄어요.")]
        elif "허락" in text:
            steps = [ToolStart(f"tool_{number}", "terminal", "rm -rf ./build"),
                     Approval(request_id=request_id, pattern_key=f"terminal:{number}"), ToolEnd(f"tool_{number}", "terminal"),
                     Complete(text="허락을 받아 처리했어요.")]
        elif "질문" in text:
            self.question_sets[request_id] = [
                {"qid": "q1", "question": "언제까지 할까요?", "choices": ["오늘", "이번 주"], "multi_select": False},
                {"qid": "q2", "question": "어떤 화면을 볼까요?", "choices": ["로그인", "대화", "목록"], "multi_select": True},
                {"qid": "q3", "question": "더 알려 줄 것이 있나요?", "choices": None, "multi_select": False},
            ]
            steps = [Question(request_id=request_id), Complete(text="알려 준 대로 할게요.")]
        elif "스크립트" in text:
            steps = [Complete(text=SCRIPT_TEXT + "\n\n스크립트 글 끝")]
        else:
            words = ["요청을 ", "읽었어요. ", "**하나씩** ", "답하는 ", "중이에요. ", "다 ", "됐어요."]
            steps = []
            for index, word in enumerate(words):
                steps += [self._pause(0.6 * (index + 1)), Delta(word)]
            steps.append(Complete())
        self.script(request.session.profile, *steps)
        async for event in super()._run_turn(request):
            yield event


async def _demo(home: Path, port: int) -> None:
    stop = asyncio.Event()
    for signum in (signal.SIGINT, signal.SIGTERM):
        asyncio.get_running_loop().add_signal_handler(signum, stop.set)
    async with webapp_server(home, fake=DemoHermes(), port=port) as server:
        await build_world(server.env)
        await assign_head(server.env)
        print(f"주소: {server.url}\n아이디: {OWNER.username}\n비밀번호: {OWNER.password}\n"
              "보낸 글에 허락, 결제, 질문, 스크립트가 있으면 그 화면을 볼 수 있어요. 끝내기: Ctrl-C", flush=True)
        await stop.wait()


def main() -> None:
    parser = argparse.ArgumentParser(description="웹앱 대역 서버")
    parser.add_argument("--demo", action="store_true", required=True, help="보기 자료로 서버를 띄운다")
    parser.add_argument("--port", type=int, default=0, help="기본은 임의 포트")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="hejo-webapp-") as folder:
        for name in ("HOME", "HERMES_HOME"):
            path = Path(folder) / name.lower()
            path.mkdir()
            os.environ[name] = str(path)
        asyncio.run(_demo(Path(os.environ["HERMES_HOME"]), options.port))


if __name__ == "__main__":
    main()
