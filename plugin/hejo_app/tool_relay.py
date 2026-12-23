"""직원의 도구(Hermes 게이트웨이 프로세스)에서 HEJO 본체(웹앱 프로세스)로 가는 로컬 통로.

도구 쪽은 `request`로 요청 하나를 보내 문자열 하나를 받고, 본체 쪽은 `Listener`가 `handlers`의 함수를 부른다.
도구를 더 올릴 때는 `handlers`에 `이름: 함수(profile, session, args) -> str` 한 줄만 더한다. 통로는 어떤 도구도 알지 못하며,
헤드 여부 같은 권한 판정은 그 함수가 맡는다.

한 연결의 순서는 본체의 준비 신호 → 요청 → 답이다. 도구는 준비 신호를 받은 뒤에만 요청을 보내므로 그 전의 실패는 실행되지
않은 것이 확실하다(`RelayError.sent`가 False). 그 뒤 답 없이 끝나면 실행됐는지 알 수 없다(True). 다시 보내지 않는다.
"""

import errno
import fcntl
import logging
import os
import socket
import stat
import threading
from collections.abc import Callable
from pathlib import Path
from time import monotonic, sleep
from typing import Any

from .head.secure_input_ipc import _address, _peer_uid, _remaining, _remove_socket, _require, _socket_info
from .studio.ipc import receive, send

log = logging.getLogger("hejo_app")

SOCKET = "hejo_app/tool.sock"  # `$HERMES_HOME` 루트 기준. 폴더 0700, 소켓 0600
MAX_ACTIVE = 16  # 본체가 동시에 맡는 연결 수. 넘으면 준비 신호 없이 끊는다.
IO_SECONDS = 5.0  # 준비 신호, 요청 읽기, 답 쓰기의 기한. 처리 함수의 실행 시간은 넣지 않는다.
_POLL = 0.2

_READY = {"status": "ready"}
_REFUSED = {"status": "refused"}  # 처리 함수를 부르지 않았다
_FAILED = {"status": "failed"}  # 처리 함수를 부른 뒤 실패했다


class RelayError(Exception):
    """sent가 False면 실행되지 않은 것이 확실하고, True면 실행됐는지 알 수 없다."""

    def __init__(self, sent: bool, reason: str):
        super().__init__(reason)  # 단계와 예외 종류만 담아 그대로 로그에 남겨도 된다
        self.sent = sent


def _failed(stage: str, exc: BaseException) -> None:
    log.warning("도구 통로 실패: %s (%s)", stage, type(exc).__name__)


def _socket_path(home) -> Path:
    """통로 폴더와 그 위(home)가 자기 것이고 남이 바꿀 수 없는지 확인한다."""
    path = Path(home).resolve(strict=True) / SOCKET
    for folder in (path.parent.parent, path.parent):
        entry = folder.lstat()
        _require(stat.S_ISDIR(entry.st_mode) and entry.st_uid == os.geteuid() and not entry.st_mode & 0o022)
    return path


def request(home, tool: str, profile: str, session: str, args: Any, *, timeout: float = 60) -> str:
    """본체에 요청 하나를 보내고 처리 함수의 문자열을 그대로 돌려준다. 실패는 모두 `RelayError`다."""
    sent, stage = False, "connect"
    try:
        deadline = monotonic() + timeout
        path = _socket_path(home)
        _require(stat.S_IMODE(_socket_info(path).st_mode) == 0o600)
        with socket.socket(socket.AF_UNIX) as channel:
            channel.settimeout(min(IO_SECONDS, timeout))
            with _address(path) as address:
                channel.connect(address)
            _require(_peer_uid(channel) == os.geteuid())
            _require(receive(channel, min(IO_SECONDS, _remaining(deadline))) == _READY)
            stage = "send"
            channel.settimeout(_remaining(deadline))
            try:
                send(channel, {"tool": tool, "profile": profile, "session": session, "args": args})
            except OSError:  # 크기와 형식 오류는 쓰기 전에 나므로 여기 오지 않는다
                sent = True
                raise
            sent, stage = True, "reply"
            reply = receive(channel, _remaining(deadline))
            sent = reply != _REFUSED
            _require(reply.get("status") == "done" and isinstance(reply.get("result"), str))
            return reply["result"]
    except Exception as exc:
        reason = f"{stage} ({type(exc).__name__})"
    # 원래 예외에는 경로가 있을 수 있어 `__context__`로도 남기지 않는다.
    raise RelayError(sent, reason)


class Listener:
    """본체 쪽. 소켓을 닫은 것(`fileno() < 0`)이 곧 끝났다는 표시다."""

    def __init__(self, home, handlers: dict[str, Callable[[str, str, Any], str]]):
        self._home, self._handlers = home, handlers
        self._slots = threading.BoundedSemaphore(MAX_ACTIVE)
        self._opened = None  # (소켓, `_remove_socket`의 인자)

    def start(self) -> "Listener":
        """다른 본체가 살아 있으면 그 소켓을 두고 예외를 낸다. 중간에 실패해 남은 소켓은 다음 시작이 지운다."""
        if self._opened is not None:
            return self
        (Path(self._home) / SOCKET).parent.mkdir(mode=0o700, exist_ok=True)
        path = _socket_path(self._home)
        guard = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            # 함께 시작한 다른 본체가 listen 전인 소켓을 남은 것으로 보고 지우지 않게 한다.
            fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
            entry = os.fstat(guard)
            folder = (entry.st_dev, entry.st_ino)
            _clear_stale(path, folder)
            server = socket.socket(socket.AF_UNIX)
            with _address(path) as address:
                server.bind(address)
            os.chmod(path, 0o600)
            server.listen(MAX_ACTIVE)
            server.settimeout(_POLL)
            threading.Thread(target=self._accept, args=(server,), daemon=True).start()
            self._opened = server, (path, folder, _socket_info(path))
        finally:
            os.close(guard)
        return self

    def close(self) -> None:
        """새 요청을 받지 않는다. 이미 부른 처리 함수는 기다리지 않으며, 끝나면 그 답은 보낸다."""
        opened, self._opened = self._opened, None
        if opened is None:
            return
        server, created = opened
        server.close()
        try:
            _remove_socket(*created)
        except (OSError, ValueError) as exc:
            _failed("cleanup", exc)

    def _accept(self, server) -> None:
        while True:
            try:
                channel, _ = server.accept()
                threading.Thread(target=self._serve, args=(server, channel), daemon=True).start()
            except TimeoutError:
                continue
            except (OSError, RuntimeError) as exc:
                if server.fileno() < 0:
                    return
                _failed("accept", exc)  # 열린 파일이나 스레드 한도. 풀리면 이어서 받는다.
                sleep(_POLL)

    def _serve(self, server, channel) -> None:
        with channel:
            if not self._slots.acquire(blocking=False):
                log.warning("도구 통로 실패: busy")
                return
            try:
                _require(_peer_uid(channel) == os.geteuid())
                channel.settimeout(IO_SECONDS)
                send(channel, _READY)
                reply = self._handle(server, channel)
                channel.settimeout(IO_SECONDS)
                send(channel, reply)
            except Exception as exc:
                _failed("serve", exc)
            finally:
                self._slots.release()

    def _handle(self, server, channel) -> dict:
        try:
            body = receive(channel, IO_SECONDS)
            tool, profile, session, args = (body[key] for key in ("tool", "profile", "session", "args"))
            _require(all(isinstance(text, str) and text.strip() for text in (tool, profile, session)))
            handler = self._handlers[tool]
            _require(server.fileno() >= 0)  # 닫힌 뒤에 도착한 요청은 실행하지 않는다
        except Exception as exc:
            _failed("request", exc)
            return _REFUSED
        try:
            result = handler(profile, session, args)
            _require(isinstance(result, str))
            return {"status": "done", "result": result}
        except BaseException as exc:  # 취소 예외도 여기서 끝낸다. 문구는 도구 쪽에도 로그에도 내보내지 않는다.
            _failed("handler", exc)
            return _FAILED


def _clear_stale(path: Path, folder) -> None:
    """비정상 종료로 남은 소켓만 지운다. 자기 소켓이 아니거나 연결이 거절되지 않으면 예외를 낸다."""
    try:
        old = _socket_info(path)
        with socket.socket(socket.AF_UNIX) as probe, _address(path) as address:
            probe.settimeout(IO_SECONDS)
            probe.connect(address)
    except FileNotFoundError:
        return
    except ConnectionRefusedError:
        _remove_socket(path, folder, old)
        return
    raise OSError(errno.EADDRINUSE, os.strerror(errno.EADDRINUSE))
