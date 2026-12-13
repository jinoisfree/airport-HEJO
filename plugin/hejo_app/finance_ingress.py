"""기기 키와 가계부 전용 루프백 수신기. 외부 연결은 HTTPS 프록시에서만 받는다."""

from __future__ import annotations

import hashlib
import json
import logging
import os
import secrets
import socket
import threading
from collections.abc import Callable
from http.server import BaseHTTPRequestHandler, HTTPServer

_BODY_LIMIT = 16 * 1024
_READ_SECONDS = 5


def _digest(token: str) -> str:
    return hashlib.sha256(token.encode("ascii")).hexdigest()


def device_command(devices: list[dict], cmd: dict) -> list[dict]:
    """호출자의 저장 트랜잭션 안에서 기기를 변경한다. 원키는 응답에만 넣는다."""
    action = cmd.get("action")
    if action == "device_add":
        name = cmd.get("name")
        if not isinstance(name, str) or not name.strip() or not name.isprintable():
            raise ValueError
        device = {"id": secrets.token_hex(16), "name": name.strip(), "revoked": "false"}
        devices.append(device)
    elif action in ("device_rotate", "device_revoke"):
        device = next((d for d in devices if d["id"] == cmd.get("id")), None)
        if device is None or device["revoked"] != "false":
            raise ValueError
        if action == "device_revoke":
            device.update(revoked="true", hash="")
            return []
    else:
        raise ValueError

    token = secrets.token_urlsafe(32)
    device["hash"] = _digest(token)
    return [{"type": "secret", "id": device["id"], "token": token}]


def authenticate(devices: list[dict], token: str) -> str:
    if not isinstance(token, str) or not token or not token.isascii():
        raise PermissionError
    digest = _digest(token)
    for device in devices:
        if device["revoked"] == "false" and secrets.compare_digest(device["hash"], digest):
            return device["id"]
    raise PermissionError


def _strings(pairs: list[tuple]) -> dict:
    body = dict(pairs)
    if len(body) != len(pairs) or not all(isinstance(v, str) for v in body.values()):
        raise ValueError
    for key, value in pairs:
        key.encode()
        value.encode()
    return body


class _Ingest(BaseHTTPRequestHandler):
    def log_message(self, *args):
        # 요청 행과 경로에 개인 정보가 포함될 수 있다.
        pass

    def send_error(self, code, message=None, explain=None):
        self._reply(code, {})

    def _reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def _read_body(self):
        lengths = self.headers.get_all("Content-Length", [])
        if ("Transfer-Encoding" in self.headers or len(lengths) != 1
                or not lengths[0].isdigit() or self.headers.get_content_type() != "application/json"):
            raise ValueError
        length = int(lengths[0])
        if not 0 < length <= _BODY_LIMIT:
            raise ValueError
        data = self.rfile.read(length)
        if len(data) != length:
            raise ValueError
        body = json.loads(data.decode(), object_pairs_hook=_strings)
        if not isinstance(body, dict):
            raise ValueError
        return body

    def do_POST(self):
        if self.path != "/ingest":
            return self.send_error(404)
        if self.headers.get_all("X-Forwarded-Proto", ["https"]) != ["https"]:
            return self.send_error(400)
        auth = self.headers.get_all("Authorization", [])
        if len(auth) != 1:
            return self.send_error(401)
        scheme, _, token = auth[0].partition(" ")
        if scheme.lower() != "bearer" or not token or not token.isascii() or " " in token:
            return self.send_error(401)
        try:
            body = self._read_body()
        except (ValueError, RecursionError):
            return self.send_error(400)
        try:
            result = self.server.ingest(token, body)
        except PermissionError:
            return self.send_error(401)
        except FileExistsError:
            return self.send_error(409)
        except ValueError:
            return self.send_error(400)
        except Exception:
            # 저장 계층의 예외 메시지에 원문이 섞일 수 있다.
            logging.getLogger(__name__).error("finance ingestion failed")
            return self.send_error(500)
        self._reply(200, {"id": result["id"], "status": result["status"]})


class _Receiver(HTTPServer):
    # 단일 장부의 동시 연결은 대기열로 제한한다. 느린 연결도 총 제한 시간을 적용한다.
    def finish_request(self, request, client_address):
        def expire():
            try:
                request.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass  # 이미 연결이 닫혔다.

        deadline = threading.Timer(_READ_SECONDS, expire)
        deadline.start()
        try:
            super().finish_request(request, client_address)
        finally:
            deadline.cancel()

    def handle_error(self, request, client_address):
        # 기본 서버의 예외 출력에는 수신 데이터가 포함될 수 있다.
        logging.getLogger(__name__).warning("finance request interrupted")


def start(accept: Callable[[str, dict], dict]) -> _Receiver | None:
    port = os.getenv("HEJO_FINANCE_PORT")
    if not port:
        return None
    if not port.isdecimal() or int(port) > 65535:
        raise ValueError("HEJO_FINANCE_PORT")
    server = _Receiver(("127.0.0.1", int(port)), _Ingest)
    server.ingest = accept
    worker = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
    try:
        worker.start()
    except RuntimeError:
        server.server_close()
        raise
    return server


def stop(handle: _Receiver | None) -> None:
    if handle is not None:
        handle.shutdown()
        handle.server_close()
