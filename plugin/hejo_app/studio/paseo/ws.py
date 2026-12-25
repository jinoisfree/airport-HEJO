"""루프백·유닉스 소켓 전용 최소 RFC 6455 클라이언트(표준 라이브러리만).

확장(permessage-deflate)·하위 프로토콜은 제안하지 않고, 서버가 응답에 넣으면 거절한다.
"""

from __future__ import annotations

import base64
import hashlib
import ipaddress
import os
import socket
import struct
import time
from dataclasses import dataclass
from urllib.parse import urlsplit

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

OP_CONT = 0x0
OP_TEXT = 0x1
OP_BINARY = 0x2
OP_CLOSE = 0x8
OP_PING = 0x9
OP_PONG = 0xA

DEFAULT_MAX_MESSAGE = 32 * 1024 * 1024
MAX_HANDSHAKE = 16 * 1024


class WebSocketError(Exception):
    """연결·프레임 오류. 메시지에는 주고받은 본문을 넣지 않는다."""


class WebSocketTimeout(WebSocketError):
    """연결이나 핸드셰이크가 제한 시간 안에 끝나지 않았다."""


class WebSocketClosed(WebSocketError):
    def __init__(self, code: int | None, reason: str = ""):
        super().__init__(f"connection closed ({code})")
        self.code = code
        self.reason = reason


@dataclass(frozen=True)
class Endpoint:
    kind: str  # "tcp" | "unix"
    host: str = ""
    port: int = 0
    path: str = ""

    @property
    def host_header(self) -> str:
        if self.kind == "unix":
            return "localhost"
        return f"[{self.host}]:{self.port}" if ":" in self.host else f"{self.host}:{self.port}"


def _loopback_host(host: str) -> str:
    h = host.strip().strip("[]").lower()
    if h == "localhost":
        return "127.0.0.1"
    try:
        addr = ipaddress.ip_address(h)
    except ValueError:
        raise WebSocketError("endpoint host must be a loopback address") from None
    if not addr.is_loopback:
        raise WebSocketError("endpoint host must be a loopback address")
    return str(addr)


def _port(text: str | None) -> int:
    try:
        port = int(text or "")
    except ValueError:
        raise WebSocketError("endpoint port is invalid") from None
    if not 0 < port < 65536:
        raise WebSocketError("endpoint port is invalid")
    return port


def parse_endpoint(value: str) -> Endpoint:
    """`127.0.0.1:6767`, `[::1]:6767`, `localhost:6767`, `ws://127.0.0.1:6767[/ws]`, `tcp://…`,
    `unix:///path`, `/abs/path` 만 받는다. 루프백이 아닌 주소와 TLS(wss)는 거절한다."""
    if not isinstance(value, str) or not value.strip():
        raise WebSocketError("endpoint is empty")
    text = value.strip()
    if text.startswith("unix://"):
        path = text[len("unix://"):]
        if not path.startswith("/"):
            raise WebSocketError("unix endpoint must be an absolute path")
        return Endpoint("unix", path=path)
    if text.startswith("/"):
        return Endpoint("unix", path=text)
    if "://" in text:
        parts = urlsplit(text)
        if parts.scheme not in ("ws", "tcp", "http"):
            raise WebSocketError("endpoint scheme is not supported")
        if parts.username or parts.password or parts.query or parts.fragment:
            raise WebSocketError("endpoint must not carry credentials or parameters")
        if parts.path not in ("", "/", "/ws"):
            raise WebSocketError("endpoint path is not supported")
        host = parts.hostname or ""
        try:
            raw_port = parts.port
        except ValueError:
            raise WebSocketError("endpoint port is invalid") from None
        return Endpoint("tcp", _loopback_host(host), _port(str(raw_port) if raw_port else None))
    if text.startswith("["):
        host, _, rest = text[1:].partition("]")
        if not rest.startswith(":"):
            raise WebSocketError("endpoint port is missing")
        return Endpoint("tcp", _loopback_host(host), _port(rest[1:]))
    host, sep, port = text.rpartition(":")
    if not sep:
        raise WebSocketError("endpoint port is missing")
    return Endpoint("tcp", _loopback_host(host), _port(port))


def mask_payload(key: bytes, data: bytes) -> bytes:
    if not data:
        return b""
    n = len(data)
    stream = (key * (n // 4 + 1))[:n]
    return (int.from_bytes(data, "big") ^ int.from_bytes(stream, "big")).to_bytes(n, "big")


def encode_frame(opcode: int, payload: bytes, *, fin: bool = True, mask: bool = True,
                 key: bytes | None = None) -> bytes:
    head = bytearray([(0x80 if fin else 0) | opcode])
    n = len(payload)
    bit = 0x80 if mask else 0
    if n < 126:
        head.append(bit | n)
    elif n < 1 << 16:
        head.append(bit | 126)
        head += struct.pack("!H", n)
    else:
        head.append(bit | 127)
        head += struct.pack("!Q", n)
    if not mask:
        return bytes(head) + payload
    key = key if key is not None else os.urandom(4)
    return bytes(head) + key + mask_payload(key, payload)


class WebSocket:
    """한 연결. 스레드 안전하지 않다. 받은 ping에는 pong으로 답한다."""

    def __init__(self, sock: socket.socket, *, buffered: bytes = b"", max_message: int = DEFAULT_MAX_MESSAGE,
                 timeout: float = 15.0):
        self._sock = sock
        self._buf = bytearray(buffered)
        self._max = max_message
        self._timeout = timeout
        self._closed = False

    # ---- 연결 ----
    @classmethod
    def connect(cls, endpoint: Endpoint | str, *, path: str = "/ws", timeout: float = 15.0,
                max_message: int = DEFAULT_MAX_MESSAGE) -> "WebSocket":
        ep = parse_endpoint(endpoint) if isinstance(endpoint, str) else endpoint
        if ep.kind == "tcp":
            _loopback_host(ep.host)  # 다시 확인한다
        deadline = time.monotonic() + timeout
        try:
            if ep.kind == "unix":
                sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                target: object = ep.path
            else:
                family = socket.AF_INET6 if ":" in ep.host else socket.AF_INET
                sock = socket.socket(family, socket.SOCK_STREAM)
                target = (ep.host, ep.port)
        except OSError:
            raise WebSocketError("socket unavailable") from None
        try:
            sock.settimeout(timeout)
            sock.connect(target)
            if ep.kind == "tcp":
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            key = base64.b64encode(os.urandom(16)).decode()
            request = (
                f"GET {path} HTTP/1.1\r\n"
                f"Host: {ep.host_header}\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\n"
                "Sec-WebSocket-Version: 13\r\n"
                "\r\n"
            )
            sock.sendall(request.encode("ascii"))
            raw = bytearray()
            while b"\r\n\r\n" not in raw:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise WebSocketTimeout("handshake timed out")
                sock.settimeout(remaining)
                chunk = sock.recv(4096)
                if not chunk:
                    raise WebSocketError("handshake closed")
                raw += chunk
                if len(raw) > MAX_HANDSHAKE:
                    raise WebSocketError("handshake response too large")
            head, _, rest = bytes(raw).partition(b"\r\n\r\n")
            cls._check_handshake(head, key)
        except WebSocketError:
            sock.close()
            raise
        except TimeoutError:
            sock.close()
            raise WebSocketTimeout("connection timed out") from None
        except (OSError, UnicodeError):
            sock.close()
            raise WebSocketError("connection failed") from None
        return cls(sock, buffered=rest, max_message=max_message, timeout=timeout)

    @staticmethod
    def _check_handshake(head: bytes, key: str) -> None:
        lines = head.decode("latin-1").split("\r\n")
        status = lines[0].split(" ", 2)
        if len(status) < 2 or status[0] != "HTTP/1.1" or status[1] != "101":
            code = status[1] if len(status) > 1 and status[1].isdigit() else "?"
            raise WebSocketError(f"handshake refused ({code})")
        headers: dict[str, str] = {}
        for line in lines[1:]:
            name, sep, value = line.partition(":")
            if not sep:
                raise WebSocketError("handshake header malformed")
            headers[name.strip().lower()] = value.strip()
        if headers.get("upgrade", "").lower() != "websocket":
            raise WebSocketError("handshake upgrade missing")
        if "upgrade" not in [t.strip().lower() for t in headers.get("connection", "").split(",")]:
            raise WebSocketError("handshake connection missing")
        expected = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
        if headers.get("sec-websocket-accept") != expected:
            raise WebSocketError("handshake accept mismatch")
        if headers.get("sec-websocket-extensions") or headers.get("sec-websocket-protocol"):
            raise WebSocketError("handshake negotiated an unrequested extension")

    # ---- 송신 ----
    def _send_frame(self, opcode: int, payload: bytes, *, fin: bool = True) -> None:
        if self._closed:
            raise WebSocketClosed(None)
        try:
            self._sock.settimeout(self._timeout)
            self._sock.sendall(encode_frame(opcode, payload, fin=fin))
        except OSError:
            self._abort()
            raise WebSocketError("send failed") from None

    def send_text(self, text: str) -> None:
        data = text.encode("utf-8")
        if len(data) > self._max:
            raise WebSocketError("message too large")
        self._send_frame(OP_TEXT, data)

    def send_binary(self, data: bytes) -> None:
        if len(data) > self._max:
            raise WebSocketError("message too large")
        self._send_frame(OP_BINARY, bytes(data))

    def ping(self, data: bytes = b"") -> None:
        if len(data) > 125:
            raise WebSocketError("control payload too large")
        self._send_frame(OP_PING, data)

    def close(self, code: int = 1000, reason: str = "") -> None:
        if self._closed:
            return
        payload = struct.pack("!H", code) + reason.encode("utf-8")[:123]
        try:
            self._sock.settimeout(1.0)
            self._sock.sendall(encode_frame(OP_CLOSE, payload))
        except OSError:
            pass
        self._abort()

    def _abort(self) -> None:
        self._closed = True
        try:
            self._sock.close()
        except OSError:
            pass

    @property
    def closed(self) -> bool:
        return self._closed

    # ---- 수신 ----
    def _read_exact(self, n: int, deadline: float) -> bytes:
        while len(self._buf) < n:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError
            try:
                self._sock.settimeout(remaining)
                chunk = self._sock.recv(max(65536, n - len(self._buf)))
            except socket.timeout:
                raise TimeoutError from None
            except OSError:
                self._abort()
                raise WebSocketError("receive failed") from None
            if not chunk:
                self._abort()
                raise WebSocketClosed(1006)
            self._buf += chunk
        out = bytes(self._buf[:n])
        del self._buf[:n]
        return out

    def _read_frame(self, deadline: float) -> tuple[bool, int, bytes]:
        b0, b1 = self._read_exact(2, deadline)
        fin = bool(b0 & 0x80)
        if b0 & 0x70:
            self._fail(1002, "reserved bits set")
        opcode = b0 & 0x0F
        if b1 & 0x80:
            self._fail(1002, "server frame is masked")
        n = b1 & 0x7F
        if n == 126:
            (n,) = struct.unpack("!H", self._read_exact(2, deadline))
        elif n == 127:
            (n,) = struct.unpack("!Q", self._read_exact(8, deadline))
            if n >> 63:
                self._fail(1002, "invalid length")
        if opcode >= 0x8:
            if not fin or n > 125:
                self._fail(1002, "invalid control frame")
        elif opcode not in (OP_CONT, OP_TEXT, OP_BINARY):
            self._fail(1002, "unknown opcode")
        if n > self._max:
            self._fail(1009, "message too large")
        return fin, opcode, self._read_exact(n, deadline) if n else b""

    def _fail(self, code: int, why: str) -> None:
        self.close(code)
        raise WebSocketError(why)

    def recv(self, timeout: float | None = None) -> str | bytes:
        """완성된 데이터 메시지 하나(text면 str, binary면 bytes).

        시간 초과는 TimeoutError이며 그때 연결은 닫힌다(프레임 중간일 수 있어 다시 쓰지 않는다)."""
        if self._closed:
            raise WebSocketClosed(None)
        deadline = time.monotonic() + (self._timeout if timeout is None else timeout)
        try:
            return self._recv(deadline)
        except TimeoutError:
            self._abort()
            raise

    def _recv(self, deadline: float) -> str | bytes:
        parts: list[bytes] = []
        size = 0
        first: int | None = None
        while True:
            fin, opcode, payload = self._read_frame(deadline)
            if opcode == OP_PING:
                self._send_frame(OP_PONG, payload)
                continue
            if opcode == OP_PONG:
                continue
            if opcode == OP_CLOSE:
                code = struct.unpack("!H", payload[:2])[0] if len(payload) >= 2 else 1005
                if len(payload) == 1:
                    code = 1002
                reason = payload[2:].decode("utf-8", "replace")
                try:
                    self._sock.settimeout(1.0)
                    self._sock.sendall(encode_frame(OP_CLOSE, payload[:2]))
                except OSError:
                    pass
                self._abort()
                raise WebSocketClosed(code, reason)
            if opcode == OP_CONT:
                if first is None:
                    self._fail(1002, "unexpected continuation")
            else:
                if first is not None:
                    self._fail(1002, "interleaved data frame")
                first = opcode
            size += len(payload)
            if size > self._max:
                self._fail(1009, "message too large")
            parts.append(payload)
            if fin:
                data = b"".join(parts)
                if first == OP_TEXT:
                    try:
                        return data.decode("utf-8")
                    except UnicodeDecodeError:
                        self._fail(1007, "invalid utf-8")
                return data
