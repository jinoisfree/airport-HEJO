"""문자 도우미 소켓 연결. 연결 하나에 JSON 한 줄을 보내고 한 줄을 받는다.

막히는 호출이라 이벤트 루프에서 부르지 않는다. 호출마다 새로 연결하므로 여러 스레드에서 함께 써도 된다.
오류에는 종류만 담는다. 보낸 값과 받은 문자는 예외 문장과 로그에 넣지 않는다.
"""

from __future__ import annotations

import json
import socket
import time
import uuid
from pathlib import Path

SEND_TIMEOUT = 30.0            # 보내기의 전체 제한 시간(초)
MAX_ANSWER = 8 * 1024 * 1024   # 답 한 줄의 최대 크기
CODES = ("no_permission", "no_automation", "not_found", "bad_request", "failed")


class LinkError(Exception):
    """`code`는 `sms.HELP`의 키다. `maybe_sent`가 참이면 문자가 나갔는지 알 수 없다."""

    def __init__(self, code: str, maybe_sent: bool = False):
        super().__init__(code)
        self.code = code
        self.maybe_sent = maybe_sent


class Link:
    def __init__(self, path: Path, timeout: float = 10.0):
        self._path = path
        self._timeout = timeout

    def call(self, method: str, **params) -> dict:
        """답의 `result`를 준다. 아니면 `LinkError`."""
        sending = method == "send"
        request_id = uuid.uuid4().hex
        request = json.dumps({"id": request_id, "method": method, "params": params}).encode() + b"\n"
        deadline = time.monotonic() + (SEND_TIMEOUT if sending else self._timeout)
        wrote, answer = self._exchange(request, deadline)
        if answer is None:
            raise LinkError("unavailable", sending and wrote)
        return _result(answer, request_id, sending)

    def _exchange(self, request: bytes, deadline: float) -> tuple[bool, bytes | None]:
        """(요청을 조금이라도 썼는가, 답 한 줄). 붙지 못하거나 끊기거나 시간이 넘으면 답이 `None`이다."""
        wrote = False
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                _limit(sock, deadline)
                sock.connect(str(self._path))
                left = memoryview(request)
                try:
                    while left:
                        _limit(sock, deadline)
                        left = left[sock.send(left):]
                        wrote = True
                except OSError:
                    pass  # 도우미가 요청을 읽지 않고 답한 뒤 끊었을 수 있다(not_service). 이미 온 답을 읽어 본다
                return wrote, _read_line(sock, deadline)
        except OSError:  # 시간 초과(TimeoutError)도 여기에 든다
            return wrote, None


def _limit(sock: socket.socket, deadline: float) -> None:
    """다음 한 번의 입출력에 전체 제한 시간의 남은 만큼만 준다."""
    left = deadline - time.monotonic()
    if left <= 0:
        raise TimeoutError
    sock.settimeout(left)


def _read_line(sock: socket.socket, deadline: float) -> bytes | None:
    line = bytearray()
    while len(line) <= MAX_ANSWER:
        _limit(sock, deadline)
        chunk = sock.recv(65536)
        if not chunk:
            return None
        head, newline, _ = chunk.partition(b"\n")
        line += head
        if newline:
            return bytes(line)
    return b""  # 너무 긴 답은 버리고 알아볼 수 없는 답으로 다룬다


def _result(answer: bytes, request_id: str, sending: bool) -> dict:
    try:
        reply = json.loads(answer)
    except (ValueError, RecursionError):
        reply = None  # 여기서 바로 올리면 원래 예외에 답의 내용이 딸려 간다
    if isinstance(reply, dict):
        result, error = reply.get("result"), reply.get("error")
        if isinstance(error, dict) and error.get("code") == "not_service":
            raise LinkError("not_service")  # 요청을 읽지 않고 준 답이라 id가 없다
        if reply.get("id") == request_id and ("result" in reply) != ("error" in reply):
            if isinstance(result, dict) and (not sending or result.get("sent") is True):
                return result
            if isinstance(error, dict):
                code = error.get("code")
                known = code in CODES
                maybe_sent = error.get("maybe_sent", not known)
                raise LinkError(code if known else "failed", sending and maybe_sent is not False)
    raise LinkError("failed", sending)
