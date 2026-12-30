"""웹앱 시험용 대역 서버: 실제 `hejo_app` 라우터·DB·이벤트 버스 + 가짜 직원(`FakeHermes`)을 127.0.0.1 소켓으로 내보낸다.

손으로 쓴 것은 Hermes 쪽 세 가지(로그인 게이트, `/dashboard-plugins/` 파일 제공, HTTP 소켓과 ASGI의 연결)와 바깥 상대 셋이다:
Apple 알림 서버(`FakeApple`), 헤드의 브라우저가 있어야 하는 보안 입력(`FakeSecure`), Hermes 음성 경로(`FakeVoice`).
그 밖의 HEJO API는 흉내 내지 않는다. 장애 주입은 모두 라우터 바깥에서 한다(라우터는 장애를 모른다).

손으로 확인할 때(임시 폴더에서 돌고 끝나면 지운다): `cd plugin && uv run python tests/webapp_server.py --demo`
이 도구 자체의 시험(브라우저 없이): `cd plugin/tests && uv run python -m webapp_server --self-test`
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
import base64
import contextlib
import json
import os
import random
import re
import secrets
import signal
import ssl
import struct
import subprocess
import tempfile
import time
import zlib
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from datetime import timedelta
from http.cookies import SimpleCookie
from types import SimpleNamespace
from typing import Any, AsyncIterator, Awaitable, Callable
from urllib.parse import parse_qs, quote, unquote, urlsplit

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from starlette.requests import Request as HttpRequest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, ToolEnd, ToolStart, Wait, example
from harness import MOUNT_PREFIX, PLUGIN_ROOT, Env, make_env, new_topic, send, shape_diff, wait_for
from hejo_app import api as plugin_api, errors
from hejo_app.clock import SystemClock, format_ts
from hejo_app.ids import new_id
from hejo_app.push import create_push
from hejo_app.routing import default_recipient

APP_PATH = "/dashboard-plugins/hejo_app/webapp/index.html"
FORBIDDEN_PORTS = {9119, 9333, 9334}
HEAD = "default"
MAX_BODY = 24 * 1024 * 1024  # 16MiB 첨부는 base64로 약 21.4MiB다
HERMES_VERSION = "1.0.4"     # 음성 통화가 되는 가장 낮은 버전(계약 1.7절)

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
    body: Any = None           # JSON을 푼 값. 없거나 JSON이 아니면 None. 로그인 본문은 적지 않는다


@dataclass
class Hold:
    """맞는 요청을 라우터가 처리한 **뒤** 응답만 붙잡는다.

    `before`면 서버에 늦게 닿은 요청이 된다. 로그인 확인도 하기 전에 붙잡고, 브라우저가 연결을 끊어도 release 뒤에 처리한다.
    """

    method: str
    pattern: str
    before: bool = False
    reached: asyncio.Event = field(default_factory=asyncio.Event)
    released: asyncio.Event = field(default_factory=asyncio.Event)
    left: int | None = None  # 더 붙잡을 요청의 수. None이면 release까지 맞는 요청을 모두 붙잡는다

    def release(self) -> None:
        self.released.set()


@dataclass
class _Failure:
    method: str
    pattern: str
    status: int
    body: Any
    left: int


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


def _png(cells: list[list[tuple[int, int, int]]], size: int) -> bytes:
    """색칠한 칸들(칸 하나가 `size`픽셀)을 PNG로 만든다."""
    def chunk(name: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    rows = b"".join((b"\0" + b"".join(bytes(color) * size for color in row)) * size for row in cells)
    head = struct.pack(">IIBBBBB", len(cells[0]) * size, len(cells) * size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(rows, 1)) + chunk(b"IEND", b"")


# -- Apple 알림 서버 -----------------------------------------------------------------------------------------------
def _b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def _unb64url(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def open_push(body: bytes, private: ec.EllipticCurvePrivateKey, auth: bytes) -> bytes:
    """아이폰이 하는 일: `aes128gcm` 본문 하나를 푼다(RFC 8188·8291). 제품의 암호화 코드를 쓰지 않는다."""
    salt, record_size, id_size = body[:16], int.from_bytes(body[16:20], "big"), body[20]
    sender, sealed = body[21:21 + id_size], body[21 + id_size:]
    if len(body) > 4096 or len(sealed) > record_size:
        raise ValueError("본문이 너무 길다")

    def derive(salt: bytes, secret: bytes, info: bytes, length: int) -> bytes:
        return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(secret)

    receiver = private.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    shared = private.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), sender))
    secret = derive(auth, shared, b"WebPush: info\0" + receiver + sender, 32)
    key = derive(salt, secret, b"Content-Encoding: aes128gcm\0", 16)
    nonce = derive(salt, secret, b"Content-Encoding: nonce\0", 12)
    text = AESGCM(key).decrypt(nonce, sealed, None).rstrip(b"\0")
    if text[-1:] != b"\x02":
        raise ValueError("마지막 조각 표시가 없다")
    return text[:-1]


def _check_vapid(url: str, authorization: str, now: float) -> None:
    """Apple이 거절할 서명이면 ValueError(RFC 8292)."""
    scheme, _, rest = authorization.partition(" ")
    parts = dict(part.strip().split("=", 1) for part in rest.split(","))
    if scheme.lower() != "vapid" or set(parts) != {"t", "k"}:
        raise ValueError("vapid 헤더 모양")
    head, claims, signature = parts["t"].split(".")
    raw = _unb64url(signature)
    public = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), _unb64url(parts["k"]))
    public.verify(encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big")),
                  f"{head}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))
    values, address = json.loads(_unb64url(claims)), urlsplit(url)
    if json.loads(_unb64url(head)).get("alg") != "ES256" or values["aud"] != f"{address.scheme}://{address.netloc}":
        raise ValueError("서명한 곳이 다르다")
    if not now < values["exp"] <= now + 24 * 3600 or not values["sub"].startswith(("mailto:", "https://")):
        raise ValueError("서명의 유효 시간이나 sub")


@dataclass(frozen=True)
class Sent:
    endpoint: str
    headers: dict[str, str]
    payload: dict[str, Any]  # 아이폰이 푼 본문. 풀지 못했으면 {}
    status: int = 201        # 이 요청에 준 답. 0은 연결 실패다


class FakeApple:
    """Apple 알림 서버와 그 뒤의 아이폰들. 외부로 보내지 않는다. 받은 요청은 거절하거나 연결을 실패시킨 것까지 모두 `sent`에 남는다."""

    def __init__(self, now: Callable[[], float] = time.time) -> None:
        self.sent: list[Sent] = []
        self.problems: list[str] = []  # 아이폰이 풀지 못한 본문과 틀린 서명. 남아 있으면 `webapp_server`가 끝날 때 실패한다
        self._now = now
        self._devices: dict[str, tuple[ec.EllipticCurvePrivateKey, bytes]] = {}
        self._replies: list[tuple[int, str | None]] = []

    def subscription(self) -> dict[str, str]:
        """새 아이폰 하나의 등록 값."""
        private, auth = ec.generate_private_key(ec.SECP256R1()), secrets.token_bytes(16)
        endpoint = f"https://web.push.apple.com/example-{secrets.token_hex(8)}"
        self._devices[endpoint] = (private, auth)
        point = private.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        return {"endpoint": endpoint, "p256dh": _b64url(point), "auth": _b64url(auth)}

    def reply(self, status: int, times: int = 1, retry_after: int | str | None = None) -> None:
        """다음 요청들에 줄 답. 정하지 않으면 201이다. 0은 연결 실패다."""
        self._replies += [(status, None if retry_after is None else str(retry_after))] * times

    async def wait(self, count: int, timeout: float = 5) -> list[Sent]:
        """지금까지 받은 것이 `count`건이 될 때까지 기다린다."""
        try:
            await wait_for(lambda: len(self.sent) >= count, timeout)
        except AssertionError:
            raise AssertionError(f"{timeout}초 안에 알림이 {count}건 오지 않았다(지금 {len(self.sent)}건)") from None
        return list(self.sent)

    async def post(self, url: str, headers: dict[str, str], body: bytes) -> tuple[int, str | None]:
        status, retry_after = self._replies.pop(0) if self._replies else (201, None)
        payload: dict[str, Any] = {}
        device = self._devices.get(url)
        if device is None:
            status, retry_after = 410, None
        else:
            names = {name.lower(): value for name, value in headers.items()}
            try:
                if names["content-encoding"] != "aes128gcm" or int(names["ttl"]) < 0:
                    raise ValueError("헤더")
                _check_vapid(url, names["authorization"], self._now())
                payload = json.loads(open_push(body, *device))
            except Exception as error:  # noqa: BLE001 - 어떤 모양으로 틀려도 아이폰에는 보이지 않는 알림이다
                self.problems.append(f"{type(error).__name__}: {error}")
                status, retry_after = 403, None
        self.sent.append(Sent(url, dict(headers), payload, status))
        return (status, retry_after) if status else (0, None)


# -- 보안 입력 -----------------------------------------------------------------------------------------------------
_SECURE_PATH = re.compile(r"/topics/(?P<topic>[^/]+)/secure-inputs|/secure-inputs/(?P<id>[^/]+)(?:/(?P<name>screen|picture|cancel))?")
_SECURE_ERRORS = {
    "secure_input_stale": (409, "입력 대상이 바뀌어 보내지 않았습니다."),
    "secure_input_rejected": (409, "입력칸의 제한 때문에 보내지 않았습니다."),
    "keypad_not_found": (409, "숫자 버튼을 확인할 수 없어 누르지 않았습니다."),
    "secure_input_unconfirmed": (409, "입력됐는지 확인할 수 없습니다. 다시 보내지 마세요."),
    "secure_input_not_found": (404, "보안 입력 요청이 없거나 이미 끝났습니다."),
}
SECURE_MODES = ("text", "keypad", "picture", "wait", "screen")
SCREEN_IDLE_SECONDS = 15
_DIGITS = ("111101101101111", "010110010010111", "111001111100111", "111001111001111", "101101111001001",
           "111100111001111", "111100111101111", "111001001001001", "111101111101111", "111101111001111")


def _secure_error(code: str) -> errors.ApiError:
    status, message = _SECURE_ERRORS[code]
    return errors.ApiError(status, code, message, {})


def _keypad_pictures() -> list[dict[str, Any]]:
    """섞인 숫자 그림 열 개. 세 칸씩 세 줄과 마지막 줄 가운데."""
    def picture(digit: int) -> str:
        cells = [[(255, 255, 255)] * 5 for _ in range(7)]
        for index, on in enumerate(_DIGITS[digit]):
            if on == "1":
                cells[1 + index // 3][1 + index % 3] = (20, 24, 32)
        return base64.b64encode(_png(cells, 8)).decode()

    places = [(index // 3, index % 3) for index in range(9)] + [(3, 1)]
    return [{"id": secrets.token_hex(16), "row": row, "column": column, "png": picture(digit)}
            for digit, (row, column) in zip(random.sample(range(10), 10), places, strict=True)]


@dataclass(eq=False)
class _Card:
    id: str
    topic_id: str
    mode: str
    label: str
    origin: str
    image: bool
    expires: int
    keys: list[dict[str, Any]] | None = None
    control: str | None = None  # 화면을 먼저 연 기기의 값
    seen: float = 0.0
    document: str = field(default_factory=lambda: secrets.token_hex(8))  # 서버의 화면 번호 48자리 중 앞 16자리
    frame: str | None = None    # 입력을 한 번 받을 수 있는 화면 번호
    allowed: str | None = None  # 마지막 조회가 허용한 조작(`frame_id` 또는 `confirmation_id`)
    question: tuple[str, str] | None = None  # 승인을 기다리는 (confirmation_id, 새 출처)

    def key_ids(self) -> set[str]:
        return {key["id"] for key in self.keys or ()}

    def verify(self, control: str | None, *, first_get: bool = False) -> None:
        if control is None or not re.fullmatch("[0-9a-f]{64}", control):
            raise _secure_error("secure_input_stale")
        if self.control is None and first_get:
            self.control = control
        if self.control != control:
            raise _secure_error("secure_input_stale")

    def allow(self, name: str) -> None:
        if self.allowed != name:
            raise _secure_error("secure_input_stale")


class FakeSecure:
    """헤드의 브라우저가 있어야 하는 보안 입력을 계약 6절 모양으로 대신 답한다. 요청 본문의 검사는 제품의 것을 그대로 쓴다."""

    def __init__(self) -> None:
        self.submitted: list[dict[str, Any]] = []      # 서버가 선점한 제출의 본문(결과가 오류이거나 응답을 끊은 것도)
        self.cancelled: list[str] = []
        self.screen_inputs: list[dict[str, Any]] = []  # 받아들인 화면 입력과 출처 승인의 본문
        self.controls: list[str] = []                  # 화면 GET·POST와 완료가 실은 X-Hejo-Control. 없으면 ""
        self._cards: dict[str, _Card] = {}
        self._next: str | None = None
        self._frames = 0

    def add(self, topic_id: str, mode: str, *, label: str = "인증번호", origin: str = "https://example.com",
            image: bool = False) -> str:
        assert mode in SECURE_MODES and (mode == "wait" or not image), "계약에 없는 카드"
        expires = 0 if mode == "screen" else int(time.time()) + 300
        card = _Card("sin_" + secrets.token_hex(6), topic_id, mode, label, origin, image, expires,
                     _keypad_pictures() if mode == "picture" else None)
        self._cards[card.id] = card
        return card.id

    def close(self, id: str) -> None:
        """서버가 스스로 닫는다(만료, 헤드의 취소, 페이지 변화)."""
        self._cards.pop(id, None)

    def confirm(self, id: str, origin: str) -> str:
        """조작하던 탭이 다른 출처로 옮겨 갔다. 다음 화면 조회부터 승인을 묻는다."""
        card = self._cards[id]
        assert card.mode == "screen", "화면 카드가 아니다"
        card.question, card.frame = ("confirm_" + secrets.token_hex(8), origin), None
        return card.question[0]

    def next_result(self, code: str) -> None:
        """다음 제출의 결과: 오류 코드 또는 `drop`(처리한 뒤 응답을 끊는다)."""
        assert code == "drop" or code in _SECURE_ERRORS, code
        self._next = code

    def _find(self, id: str) -> _Card:
        card = self._cards.get(id)
        if card is not None and card.control is not None and time.monotonic() - card.seen >= SCREEN_IDLE_SECONDS:
            self.close(id)
            card = None
        if card is None:
            raise _secure_error("secure_input_not_found")
        return card

    async def answer(self, scope: Message, body: bytes, send_: Send) -> bool:
        """맡은 경로면 답하고 True."""
        match = _SECURE_PATH.fullmatch(scope["path"].removeprefix(MOUNT_PREFIX))
        method = scope["method"]
        if match is None or method not in {None: ("GET",) if match["topic"] else ("POST",), "screen": ("GET", "POST"),
                                           "picture": ("GET",), "cancel": ("POST",)}[match["name"]]:
            return False

        async def receive() -> Message:
            return {"type": "http.request", "body": body, "more_body": False}

        request = HttpRequest(scope, receive)
        try:
            if request.query_params:
                raise errors.invalid_request(
                    "보안 입력 목록은 쿼리를 받지 않습니다." if match["topic"] else "보안 입력은 쿼리를 받지 않습니다.", "query")
            if match["topic"]:
                value = {"items": [self._item(card) for card in self._cards.values() if card.topic_id == match["topic"]]}
            elif match["name"] == "screen":
                value = await self._screen(match["id"], request)
            elif match["name"] == "picture":
                value = self._picture(self._find(match["id"]))
            elif match["name"] == "cancel":
                value = await self._cancel(match["id"], request)
            else:
                value = await self._submit(match["id"], request)
        except errors.ApiError as error:
            await _json(send_, error.status, error.body(), [("Cache-Control", "no-store")])
        else:
            await _json(send_, 200, value, [("Cache-Control", "no-store")])
        return True

    @staticmethod
    def _item(card: _Card) -> dict[str, Any]:
        origin = "현재 탭" if card.mode == "screen" else card.origin
        item = {"id": card.id, "mode": card.mode, "label": card.label, "origin": origin, "expires": card.expires}
        return {**item, "image": True} if card.image else item

    @staticmethod
    def _picture(card: _Card) -> dict[str, Any]:
        if card.mode == "picture":
            return {"keys": card.keys}
        if not card.image:
            raise _secure_error("secure_input_not_found")
        dots = [[(0, 0, 0) if (x * 7 + y * 5) % 3 == 0 else (255, 255, 255) for x in range(20)] for y in range(20)]
        return {"image": base64.b64encode(_png(dots, 10)).decode()}

    async def _cancel(self, id: str, request: HttpRequest) -> dict[str, Any]:
        if await plugin_api._optional_body(request) not in (None, {}):
            raise errors.invalid_request("보안 입력 취소는 본문 항목을 받지 않습니다.", "body")
        self.close(self._find(id).id)
        self.cancelled.append(id)
        return {"state": "cancelled"}

    async def _submit(self, id: str, request: HttpRequest) -> dict[str, Any]:
        body = await plugin_api._body(request)
        if not isinstance(body, dict) or set(body) not in plugin_api._SECURE_BODY_FIELDS:
            raise errors.invalid_request("요청 본문의 항목을 확인하세요.", "body")
        card = self._find(id)
        plugin_api._secure_body(card, body)
        if card.mode == "screen":
            control = plugin_api._screen_control(request)
            self.controls.append(control or "")
            card.verify(control)
            card.allow("frame_id")
        self.submitted.append(body)
        result, self._next = self._next, None
        if not (card.mode == "screen" and result == "secure_input_stale"):  # 이때만 선점하지 않은 거절이라 카드가 남는다
            self.close(id)
        if result == "drop":
            raise _Dropped
        if result is not None:
            raise _secure_error(result)
        return {"state": "done" if card.mode in ("wait", "screen") else "entered"}

    async def _screen(self, id: str, request: HttpRequest) -> dict[str, Any]:
        control = plugin_api._screen_control(request)
        self.controls.append(control or "")
        body = await plugin_api._screen_body(request) if request.method == "POST" else None
        card = self._find(id)
        if card.mode != "screen":
            raise _secure_error("secure_input_not_found")
        card.verify(control, first_get=body is None)
        if body is None:
            card.seen = time.monotonic()
            return self._frame(card)
        card.allow("confirmation_id" if "confirmation_id" in body else "frame_id")
        if "confirmation_id" in body:
            if card.question is None or body["confirmation_id"] != card.question[0]:
                raise _secure_error("secure_input_stale")
            card.origin, card.question, card.document = card.question[1], None, secrets.token_hex(8)
        elif card.frame is None or body.get("frame_id") != card.frame:  # 연속 스크롤은 시작한 적이 없으므로 언제나 낡은 화면이다
            raise _secure_error("secure_input_stale")
        card.frame, card.seen = None, time.monotonic()  # 화면 한 장은 입력 하나에만 쓴다
        self.screen_inputs.append(body)
        return {"applied": True}

    def _frame(self, card: _Card) -> dict[str, Any]:
        if card.question is not None:
            card.frame, card.allowed = None, "confirmation_id"
            return {"state": "confirm", "origin": card.question[1], "confirmation_id": card.question[0]}
        card.frame, card.allowed = card.document + secrets.token_hex(16), "frame_id"
        self._frames += 1
        cells = [[(40 + 12 * x, 60 + 14 * y, 150) for x in range(16)] for y in range(10)]
        cells[self._frames // 16 % 10][self._frames % 16] = (255, 220, 60)  # 조회마다 한 칸씩 움직여 새 그림인 것이 보인다
        return {"frame_id": card.frame, "png": base64.b64encode(_png(cells, 40)).decode(), "width": 640, "height": 400,
                "origin": card.origin}


# -- Hermes 음성 ---------------------------------------------------------------------------------------------------
class FakeVoice:
    """`/api/audio/voice-live/status`와 `/session`. 기본값은 계약 6절의 요금 관문을 통과한다."""

    def __init__(self) -> None:
        self.status: dict[str, Any] = example("hermes/voice-live-status-ok.json")["response"]
        self.session: dict[str, Any] = example("hermes/voice-live-session-ok.json")["response"]
        self.session_status = 200
        self.session_detail: str | None = None        # 200이 아닐 때의 `detail`. None이면 상태에 맞는 보기 글
        self.sessions: list[dict[str, Any]] = []      # 통화를 열어 달라는 요청의 본문과 `profile`(실패로 답한 것도)

    async def answer(self, scope: Message, body: bytes, send_: Send) -> bool:
        """맡은 경로면 답하고 True."""
        wanted = (scope["method"], scope["path"])
        if wanted not in (("GET", "/api/audio/voice-live/status"), ("POST", "/api/audio/voice-live/session")):
            return False
        profile = parse_qs(scope["query_string"].decode("latin-1")).get("profile", [""])[0]
        if not profile:  # 진짜 Hermes는 시작 프로필로 답한다. 계약은 빠뜨리지 말라고 하므로 여기서는 드러낸다
            await _json(send_, 422, {"detail": "profile"})
        elif wanted[0] == "GET":
            await _json(send_, 200, self.status)
        else:
            self.sessions.append({**json.loads(body), "profile": profile})
            await self._open(send_)
        return True

    async def _open(self, send_: Send) -> None:
        if self.session_status == 200:
            return await _json(send_, 200, {**self.session, "session": {"id": f"rtc_example_{len(self.sessions)}"}})
        detail = self.session_detail or {
            502: example("hermes/voice-live-session-quota-502.json")["response"]["detail"],
            503: "GPT-Live: sign in to ChatGPT first.",
        }.get(self.session_status, "시험용 장애")
        await _json(send_, self.session_status, {"detail": detail})


class WebappHermes(FakeHermes):
    """여러 문항 질문을 낼 수 있는 가짜 직원. 공유 게이트웨이는 한 번에 한 문항만 보내지만 계약의 `questions`는 배열이다."""

    def __init__(self) -> None:
        super().__init__()
        self.question_sets: dict[str, list[dict[str, Any]]] = {}  # request_id -> 문항들

    def compat_report(self) -> dict[str, Any]:
        return {**super().compat_report(), "version": HERMES_VERSION}

    async def _run_turn(self, request: Any) -> AsyncIterator[Any]:
        async for event in super()._run_turn(request):
            if event["type"] == "question" and event["request_id"] in self.question_sets:
                event = {**event, "questions": self.question_sets[event["request_id"]]}
            yield event


FILL_TEXTS = (
    "짧은 글이에요.",
    "이번 주에 할 일을 정리했어요. 랜딩 페이지의 첫 문장을 다듬고, 사진을 새로 고르고, 문의 양식의 글자를 확인해요. 끝나면 바로 알려 드릴게요.",
    "## 정리\n\n- **첫째** 자료를 모아요\n- 둘째 초안을 써요\n- 셋째 `확인`을 받아요\n\n모두 끝나면 다음 단계로 가요.",
    "순서는 이래요.\n\n1. 목록을 만들어요\n2. 하나씩 지워요\n\n```\nls -la\necho done\n```",
    "네, 그렇게 할게요. 바뀐 것이 있으면 여기에 남겨 주세요.",
    "| 날짜 | 할 일 |\n| --- | --- |\n| 월요일 | 회의 |\n| 화요일 | 초안 |\n\n표로 보면 이렇습니다.",
)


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
        self._failures: list[_Failure] = []
        self.apple = FakeApple(lambda: env.clock.now().timestamp())
        self.secure = FakeSecure()
        self.voice = FakeVoice()
        self.hermes_version = HERMES_VERSION  # GET /api/status가 알리는 버전
        env.runtime.push.post = self.apple.post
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

    def hold(self, method: str, pattern: str, *, before: bool = False, times: int | None = None) -> Hold:
        """`times`를 주면 맞는 요청을 그만큼만 붙잡고 그 뒤의 것은 보낸다(먼저 보낸 요청의 답이 나중에 오게 할 때)."""
        hold = Hold(method, pattern, before, left=times)
        self._holds.append(hold)
        return hold

    def fail(self, method: str, pattern: str, status: int, body: Any, times: int = 1) -> None:
        """맞는 요청 `times`개에 라우터 대신 이 응답(JSON)을 준다. 로그인 확인보다 먼저다."""
        self._failures.append(_Failure(method, pattern, status, body, times))

    @property
    def stream_count(self) -> int:
        return sum(not s.stalled for s in self._streams)

    def _matching(self, method: str, pattern: str) -> list[Request]:
        return [r for r in self.requests if r.method == method and re.fullmatch(pattern, r.path) is not None]

    def count(self, method: str, pattern: str) -> int:
        return len(self._matching(method, pattern))

    def sent(self, method: str, pattern: str) -> list[Any]:
        """맞는 요청의 본문을 온 순서대로. 본문이 없으면 None이라 개수는 `count`와 같다."""
        return [r.body for r in self._matching(method, pattern)]

    # -- 자료 ----------------------------------------------------------------------------------------------------
    def set_photo(self, profile: str, png: bytes) -> None:
        self.fake.avatars[profile] = png

    def _recipient(self, topic_id: str) -> str:
        row = self.store.one("SELECT t.project_id, p.lead_profile FROM topics t JOIN projects p ON p.id = t.project_id WHERE t.id = ?",
                             (topic_id,))
        chosen = default_recipient(self.store, topic_id, row["project_id"], row["lead_profile"])
        assert chosen is not None, "받을 직원이 없는 주제"
        return chosen["profile"]

    async def write_answer(self, topic_id: str, *, chunks: int = 150, per_second: float = 30) -> str:
        """글 하나를 보내고 그 답을 정한 빠르기로 흘린다. **답이 끝난 뒤** 답 메시지의 id를 돌려준다."""
        gates = [Gate() for _ in range(chunks)]
        steps: list[Any] = []
        for number, gate in enumerate(gates, 1):
            text = f"**{number}번째** 조각이에요. " if number % 7 == 0 else f"{number}번째 조각이에요. "
            steps += [Wait(gate), Delta(text + ("\n\n- 다음 묶음: " if number % 15 == 0 else ""))]
        profile = self._recipient(topic_id)
        self.fake.script(profile, *steps, Complete())
        loop = asyncio.get_running_loop()
        try:
            sent = await send(self.env, topic_id, "긴 글을 써 줘", to=[profile])
            start = loop.time()
            for index, gate in enumerate(gates):  # 늦어져도 빠르기가 밀리지 않게 시작 시각에서 잰다
                await asyncio.sleep(max(0, start + index / per_second - loop.time()))
                gate.open()
        finally:
            for gate in gates:
                gate.open()
        delivery = (sent["deliveries"][0]["id"],)
        await wait_for(lambda: self.store.scalar("SELECT finished_at FROM deliveries WHERE id = ?", delivery) is not None, 10)
        return self.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", delivery)

    async def fill(self, project_id: str, *, topics: int = 12, messages: int = 200) -> list[str]:
        """주제 `topics`개를 만들고 **주제마다** 글 `messages`개를 넣는다. 만든 순서의 주제 id들. 화면을 열기 전에 부른다.

        글은 엔진을 거치지 않고 DB에 바로 넣는다(2400개를 주고받으면 시험 시간이 다 간다). 이벤트는 나가지 않는다.
        """
        ids = []
        for number in range(1, topics + 1):
            topic = await self.env.ok(await self.env.post(f"/projects/{project_id}/topics", {"title": f"긴 주제 {number}"}), 201)
            ids.append(topic["id"])
        now = self.env.clock.now()
        for order, topic_id in enumerate(ids):
            profile = self._recipient(topic_id)
            with self.store.txn():
                for seq in range(1, messages + 1):
                    at = format_ts(now - timedelta(minutes=(topics - order) * 3 + messages - seq))
                    is_user = seq % 2 == 1
                    self.store.run(
                        "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, recipients, created_at, "
                        "completed_at, completed_ord) VALUES (?, ?, ?, ?, ?, ?, 'completed', ?, ?, ?, ?)",
                        (new_id("message"), topic_id, seq, "user" if is_user else "agent", None if is_user else profile,
                         f"{seq}번 글. " + FILL_TEXTS[seq % len(FILL_TEXTS)], json.dumps([profile]) if is_user else None, at, at,
                         None if is_user else self.store.next_ord()))
                self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (at, topic_id))
        return ids

    async def restart_push(self, *, new_key: bool = False) -> None:
        """서버를 껐다 켠 것처럼 알림 모듈만 새로 만든다. `new_key`면 서명 열쇠 파일을 잃은 것이다."""
        runtime = self.env.runtime
        await runtime.push.close()
        if new_key:
            (runtime.store.path.parent / "push_vapid.pem").unlink(missing_ok=True)
        runtime.push = create_push(runtime.store, runtime.bus, runtime.views, runtime.clock, post=self.apple.post)
        runtime.push.start()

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
    def _held(self, method: str, path: str, *, before: bool) -> list[Hold]:
        held = [hold for hold in self._holds if hold.before == before and hold.method == method
                and hold.left != 0 and not hold.released.is_set() and re.fullmatch(hold.pattern, path)]
        for hold in held:
            if hold.left is not None:
                hold.left -= 1
        return held

    async def _handle(self, scope: Message, body: bytes, receive: Callable, connection: _Connection, gone: asyncio.Event) -> None:
        method, path = scope["method"], scope["path"]
        record = Request(method, path, scope["query_string"].decode("latin-1"))
        if body and path != "/auth/password-login":
            with contextlib.suppress(ValueError):
                record.body = json.loads(body)
        self.requests.append(record)

        for hold in self._held(method, path, before=True):
            hold.reached.set()
            await hold.released.wait()
        for failure in self._failures:
            if failure.left > 0 and failure.method == method and re.fullmatch(failure.pattern, path):
                failure.left -= 1
                record.status = failure.status
                return await _json(connection.send, failure.status, failure.body)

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
        for hold in self._held(method, path, before=False):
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
            if await self.secure.answer(scope, body, send_):
                return
            if user := self.sessions.get(token):  # Hermes의 로그인 미들웨어가 붙이는 값
                scope = {**scope, "state": {"session": SimpleNamespace(
                    provider="basic", user_id=user.user_id, expires_at=int(time.time()) + 3600)}}
            return await self.env.app(scope, receive, send_)
        if await self.voice.answer(scope, body, send_):
            return
        if path.startswith("/dashboard-plugins/") and method in ("GET", "HEAD"):
            return await self._asset(path, send_)
        if (method, path) == ("GET", "/api/status"):
            return await _json(send_, 200, {**example("hermes/status-gated.json")["response"], "version": self.hermes_version})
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
            assert server.apple.problems == [], "아이폰이 받을 수 없는 알림을 보냈다"
        finally:
            await server.close()


@asynccontextmanager
async def over_https(server: WebappServer) -> AsyncIterator[str]:
    """`server`를 `https://localhost:<임의 포트>`로도 열고 그 출처를 준다. passkey는 https로 연 이름에서만 된다.

    TLS만 풀어 그대로 넘기므로 장애 주입과 요청 기록은 `server`의 것을 쓴다. 인증서는 부를 때마다 임시 폴더에 만들고 읽은 뒤 지운다.
    브라우저에서는 `Page.face_id`를 불러야 이 인증서를 받아들인다.
    """
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    with tempfile.TemporaryDirectory(prefix="hejo-webapp-tls-") as folder:
        cert, key = f"{folder}/cert.pem", f"{folder}/key.pem"
        # ec_param_enc가 없으면 macOS의 openssl은 곡선을 이름 대신 값으로 적고, Chromium은 그런 인증서를 거절한다
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                        "-pkeyopt", "ec_param_enc:named_curve", "-nodes", "-days", "1", "-subj", "/CN=localhost",
                        "-keyout", key, "-out", cert], capture_output=True, check=True, timeout=10)
        context.load_cert_chain(cert, key)
    tasks: set[asyncio.Task] = set()

    async def copy(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            with contextlib.suppress(OSError):  # 어느 쪽이든 먼저 끊을 수 있다. 그러면 다른 쪽도 닫는다
                while data := await reader.read(64 * 1024):
                    writer.write(data)
                    await writer.drain()
        finally:
            writer.close()

    async def relay(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        task = asyncio.current_task()
        tasks.add(task)
        try:
            inner_reader, inner_writer = await asyncio.open_connection("127.0.0.1", server.port)
            await asyncio.gather(copy(reader, inner_writer), copy(inner_reader, writer))
        finally:
            tasks.discard(task)
            writer.close()

    listener = await asyncio.start_server(relay, "127.0.0.1", 0, ssl=context)
    try:
        yield f"https://localhost:{listener.sockets[0].getsockname()[1]}"
    finally:
        listener.close()
        for task in list(tasks):
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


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


# -- 이 도구 자체의 시험 -------------------------------------------------------------------------------------------
# RFC 8291 5절의 예. 제품과 이 도구가 같은 실수를 하면 왕복 시험은 통과하므로 바깥의 답으로 먼저 확인한다.
RFC_8291 = {
    "private": "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94", "auth": "BTBZMqHH6r4Tts7J_aSIgg",
    "body": "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_"
            "yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN",
    "text": b"When I grow up, I want to be a watermelon",
}


async def _check_push(server: WebappServer, client: httpx.AsyncClient) -> None:
    private = ec.derive_private_key(int.from_bytes(_unb64url(RFC_8291["private"]), "big"), ec.SECP256R1())
    body = _unb64url(RFC_8291["body"])
    assert open_push(body, private, _unb64url(RFC_8291["auth"])) == RFC_8291["text"]

    async def enable(device: dict[str, str]) -> dict[str, Any]:
        gate = (await client.get("/push")).json()["gate"]
        return (await client.put("/push/subscription", json={"gate": gate, **device, "kinds": ["completed"]})).json()

    async def ring(row: dict[str, Any]) -> dict[str, Any]:
        return (await client.post("/push/test", json={"id": row["id"]})).json()

    apple = server.apple
    device = apple.subscription()
    row = await enable(device)
    assert await ring(row) == {"sent": True, "reason": None}
    [sent] = await apple.wait(1)
    assert sent.endpoint == device["endpoint"] and {"id", "title", "body", "topic_id"} <= set(sent.payload) and sent.status == 201
    apple.reply(0, times=9)
    assert (await ring(row))["sent"] is False and apple.sent[-1].status == 0
    apple._replies.clear()
    lost = {**apple.subscription(), "endpoint": "https://web.push.apple.com/example-unknown"}
    assert (await ring(await enable(lost)))["reason"] == "unknown" and apple.sent[-1].status == 410

    other = FakeApple()  # 틀린 본문과 틀린 서명은 문제로 남아야 한다
    mine = other.subscription()
    assert (await other.post(mine["endpoint"], sent.headers, body))[0] == 403 and len(other.problems) == 1

    key = (await client.get("/push")).json()["public_key"]
    await server.restart_push()
    assert (await client.get("/push")).json()["public_key"] == key
    await server.restart_push(new_key=True)
    assert (await client.get("/push")).json()["public_key"] not in (key, None)
    assert (await ring(await enable(apple.subscription())))["sent"] and apple.problems == []


async def _check_faults(server: WebappServer, client: httpx.AsyncClient, world: World) -> None:
    path = f"{MOUNT_PREFIX}/topics/{world.other_topic_id}/messages"
    stored = lambda: server.store.scalar("SELECT count(*) FROM messages WHERE topic_id = ?", (world.other_topic_id,))  # noqa: E731
    hold = server.hold("POST", re.escape(path), before=True)
    with contextlib.suppress(httpx.ReadTimeout):
        await client.post(path.removeprefix(MOUNT_PREFIX), json={"text": "늦은 글"}, timeout=0.3)
        raise AssertionError("붙잡은 요청에 답이 왔다")
    await asyncio.sleep(0.2)  # 서버가 연결이 끊긴 것을 안 뒤에도 기다려야 한다
    assert hold.reached.is_set() and stored() == 0 and server.count("POST", re.escape(path)) == 1
    hold.release()
    await wait_for(lambda: stored() > 0)
    await server.env.idle()

    after = server.hold("GET", re.escape(MOUNT_PREFIX) + "/projects")
    waiting = asyncio.create_task(client.get("/projects"))
    await after.reached.wait()
    assert not waiting.done()
    after.release()
    assert (await waiting).status_code == 200

    body = {"error": {"code": "internal", "message": "시험용 장애", "details": {}}}
    server.fail("PATCH", f"{MOUNT_PREFIX}/topics/.*", 500, body, times=2)
    answers = [await client.patch(f"/topics/{world.topic_id}", json={"title": f"제목 {n}"}) for n in range(3)]
    assert [a.status_code for a in answers] == [500, 500, 200] and answers[0].json() == body
    assert server.sent("PATCH", f"{MOUNT_PREFIX}/topics/.*") == [{"title": f"제목 {n}"} for n in range(3)]
    assert all(r.body is None for r in server.requests if r.path == "/auth/password-login")


async def _check_secure(server: WebappServer, client: httpx.AsyncClient, topic_id: str) -> None:
    def same(response: httpx.Response, name: str) -> Any:
        wanted = example(f"plugin/{name}.json")
        assert response.status_code == wanted["status"] and shape_diff(wanted["response"], response.json()) == [], response.text
        if response.status_code >= 400:
            assert response.json() == wanted["response"]
        return response.json()

    secure, mine, other = server.secure, {"X-Hejo-Control": "a1" * 32}, {"X-Hejo-Control": "b2" * 32}
    cards = [secure.add(topic_id, "picture"), secure.add(topic_id, "wait"), secure.add(topic_id, "wait", image=True)]
    same(await client.get(f"/topics/{topic_id}/secure-inputs"), "secure-inputs-list-auth")
    keys = same(await client.get(f"/secure-inputs/{cards[0]}/picture"), "secure-input-picture")["keys"]
    same(await client.post(f"/secure-inputs/{cards[0]}", json={"keys": [k["id"] for k in keys[:6]]}), "secure-input-submit-picture")
    same(await client.post(f"/secure-inputs/{cards[1]}", json={"value": "000000"}), "secure-input-mode-mismatch")
    same(await client.post(f"/secure-inputs/{cards[1]}", json={"action": "done"}), "secure-input-done")
    same(await client.get(f"/secure-inputs/{cards[2]}/picture"), "secure-input-picture-image")
    same(await client.post(f"/secure-inputs/{cards[2]}/cancel", json={}), "secure-input-cancel")
    same(await client.post(f"/secure-inputs/{cards[2]}/cancel", json={}), "secure-input-cancel-not-found")
    for code in ("rejected", "unconfirmed", "stale"):
        card = secure.add(topic_id, "text")
        secure.next_result(f"secure_input_{code}")
        same(await client.post(f"/secure-inputs/{card}", json={"value": "000000"}), f"secure-input-{code}")
        same(await client.post(f"/secure-inputs/{card}", json={"value": "000000"}), "secure-input-not-found")
    secure.next_result("drop")
    with contextlib.suppress(httpx.RemoteProtocolError, httpx.ReadError):
        await client.post(f"/secure-inputs/{secure.add(topic_id, 'keypad')}", json={"value": "000000"})
        raise AssertionError("끊어야 할 응답이 왔다")
    assert len(secure.submitted) == 6 and secure.cancelled == [cards[2]]

    path = f"/secure-inputs/{secure.add(topic_id, 'screen')}"
    screen = path + "/screen"
    same(await client.get(f"/topics/{topic_id}/secure-inputs"), "secure-inputs-list")
    # 409 네 가지: 헤더 없음, 첫 GET 전의 입력, 다른 기기의 값, 이미 쓴 화면
    same(await client.get(screen), "secure-screen-stale")
    same(await client.post(screen, json={"frame_id": "0" * 48, "x": 0.5, "y": 0.5}, headers=mine), "secure-screen-stale")
    click = {"frame_id": same(await client.get(screen, headers=mine), "secure-screen")["frame_id"], "x": 0.5, "y": 0.5}
    for headers in ({}, other):
        same(await client.get(screen, headers=headers), "secure-screen-stale")
        same(await client.post(screen, json=click, headers=headers), "secure-screen-stale")
        same(await client.post(path, json={"action": "done"}, headers=headers), "secure-screen-stale")
    same(await client.post(screen, json=click, headers=mine), "secure-screen-click")
    same(await client.post(screen, json=click, headers=mine), "secure-screen-stale")
    question = secure.confirm(path.rsplit("/", 1)[1], "https://pay.example.com")
    asked = same(await client.get(screen, headers=mine), "secure-screen-confirm")
    assert asked == {"state": "confirm", "origin": "https://pay.example.com", "confirmation_id": question}
    same(await client.post(path, json={"action": "done"}, headers=mine), "secure-screen-stale")  # 승인하기 전에는 끝낼 수 없다
    same(await client.post(screen, json={"confirmation_id": question}, headers=mine), "secure-screen-approve")
    assert same(await client.get(screen, headers=mine), "secure-screen")["origin"] == "https://pay.example.com"
    same(await client.post(path, json={"action": "done"}, headers=mine), "secure-input-done")
    same(await client.get(screen, headers=mine), "secure-screen-missing")
    assert secure.screen_inputs == [click, {"confirmation_id": question}] and set(secure.controls) == {"", "a1" * 32, "b2" * 32}


async def _check_voice(server: WebappServer, client: httpx.AsyncClient) -> None:
    status, session = (f"{server.origin}/api/audio/voice-live/{name}" for name in ("status", "session"))
    assert (await client.get(status)).status_code == 422  # 어느 직원인지 빠뜨렸다
    engine = (await client.get(status, params={"profile": HEAD})).json()["engines"]["gpt-live"]
    assert engine["auth"] == "subscription" and engine["available"] is True
    assert (await client.get(f"{server.origin}/api/status")).json()["version"] == HERMES_VERSION
    body = {"engine": "gpt-live", "sdp": "v=0"}
    opened = (await client.post(session, params={"profile": HEAD}, json=body)).json()
    assert opened["protocol"] == "frameless_bidi" and server.voice.sessions == [{**body, "profile": HEAD}]
    server.voice.session_status = 502
    refused = await client.post(session, params={"profile": HEAD}, json=body)
    assert refused.status_code == 502 and refused.json()["detail"]


async def _check_data(server: WebappServer, client: httpx.AsyncClient, world: World) -> None:
    photo = _png([[(200, 120, 60)]], 8)
    server.set_photo("mira", photo)
    agents = (await client.get("/agents")).json()["items"]
    assert [a["profile"] for a in agents if a["avatar_version"]] == ["mira"]
    assert (await client.get("/agents/mira/avatar")).content == photo
    topics = await server.fill(world.project_id, topics=3, messages=120)
    page = (await client.get(f"/topics/{topics[0]}/messages", params={"limit": 50})).json()
    assert len(topics) == 3 and len(page["items"]) == 50 and server.store.scalar("SELECT count(*) FROM messages") >= 360
    start = time.monotonic()
    message_id = await server.write_answer(topics[0], chunks=30, per_second=30)
    seconds = time.monotonic() - start
    text = server.store.scalar("SELECT text FROM messages WHERE id = ?", (message_id,))
    assert text.startswith("1번째") and "30번째" in text and 0.9 < seconds < 3, seconds


async def _check_https(server: WebappServer, client: httpx.AsyncClient) -> None:
    async with over_https(server) as origin, httpx.AsyncClient(base_url=origin + MOUNT_PREFIX, verify=False) as secure:
        login = {"provider": PROVIDER, "username": OWNER.username, "password": OWNER.password}
        assert (await secure.post(origin + "/auth/password-login", json=login)).status_code == 200
        assert (await secure.get("/projects")).json() == (await client.get("/projects")).json()
        server.go_offline()
        with contextlib.suppress(httpx.TransportError):
            await secure.get("/projects")
            raise AssertionError("끊긴 서버에서 답이 왔다")
        server.go_online()
        async with secure.stream("GET", "/events") as events:  # 서버가 끊은 스트림은 이쪽에서도 끝난다
            assert events.status_code == 200 and server.stream_count == 1
            server.cut_streams()
            with contextlib.suppress(httpx.TransportError):
                await asyncio.wait_for(events.aread(), 5)
        assert (await secure.get("/projects")).status_code == 200


async def _self_test(home: Path) -> None:
    async with webapp_server(home) as server, httpx.AsyncClient(base_url=server.origin + MOUNT_PREFIX) as client:
        world = await build_world(server.env)
        login = {"provider": PROVIDER, "username": OWNER.username, "password": OWNER.password}
        assert (await client.post(server.origin + "/auth/password-login", json=login)).status_code == 200
        for name, check, *more in (("알림 복호화와 서명", _check_push), ("https", _check_https), ("붙잡기와 장애", _check_faults, world),
                                   ("보안 입력", _check_secure, world.topic_id), ("음성 경로", _check_voice),
                                   ("사진·긴 목록·답 쓰기", _check_data, world)):
            start = time.monotonic()
            await check(server, client, *more)
            print(f"통과 {name} ({time.monotonic() - start:.2f}초)", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="웹앱 대역 서버")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--demo", action="store_true", help="보기 자료로 서버를 띄운다")
    mode.add_argument("--self-test", action="store_true", help="이 도구 자체를 확인한다")
    parser.add_argument("--port", type=int, default=0, help="기본은 임의 포트")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="hejo-webapp-") as folder:
        for name in ("HOME", "HERMES_HOME"):
            path = Path(folder) / name.lower()
            path.mkdir()
            os.environ[name] = str(path)
        home = Path(os.environ["HERMES_HOME"])
        asyncio.run(_self_test(home) if options.self_test else _demo(home, options.port))


if __name__ == "__main__":
    main()
