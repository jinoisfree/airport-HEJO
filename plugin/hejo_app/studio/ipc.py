"""개발실 로컬 중계. 프로세스 서명과 프로필 대조는 서버가 제공한 정책만 신뢰한다."""

import json
import os
import socket
import stat
import struct
import sys
import threading
import time
import uuid
from collections.abc import Callable
from contextlib import suppress
from dataclasses import dataclass
from pathlib import Path

from ..errors import ApiError
from .guard import require

LIMIT = 1024 * 1024
# macOS SDK sys/un.h, mach/message.h. audit_token_t의 내부 필드는 해석하지 않는다.
_LOCAL_PEERTOKEN = 0x006
_AUDIT_TOKEN_SIZE = struct.calcsize("=8I")
_lock = threading.Lock()


@dataclass(frozen=True)
class AuditTokenPolicy:
    """운영 정책은 연결에서 얻은 토큰으로 서명을 확인하고 PID로 등록 정보를 대조한다."""

    verify: Callable[[int, bytes], bool | str | None]

    def __call__(self, pid: int, sock: socket.socket):
        require(sys.platform == "darwin", 403)
        token = sock.getsockopt(0, _LOCAL_PEERTOKEN, _AUDIT_TOKEN_SIZE)
        require(len(token) == _AUDIT_TOKEN_SIZE and any(token), 403)
        return self.verify(pid, token)


def peer(sock, allow_peer):
    require(sock.family == socket.AF_UNIX and callable(allow_peer), 403)
    if sys.platform == "darwin":
        # Darwin sys/un.h LOCAL_PEERPID 및 LOCAL_PEERCRED(xucred).
        pid = sock.getsockopt(0, 2)
        version, uid = struct.unpack_from("=II", sock.getsockopt(0, 1, 128))
        require(version == 0, 403)
    elif hasattr(socket, "SO_PEERCRED"):
        pid, uid, _ = struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    else:
        require(False, 503)
    require(uid == os.getuid() and pid > 0, 403)
    try:
        if isinstance(allow_peer, AuditTokenPolicy):
            identity = allow_peer(pid, sock)
        else:
            # 기존 PID 대역 전용. 토큰 검증 실패 시 이 경로로 재시도하지 않는다.
            identity = allow_peer(pid)
    except Exception:
        require(False, 403)
    require(identity, 403)
    return identity


def send(sock, body):
    data = json.dumps(body, allow_nan=False).encode()
    require(0 < len(data) <= LIMIT)
    sock.sendall(struct.pack(">I", len(data)) + data)


def receive(sock, timeout=60):
    deadline = time.monotonic() + timeout

    def read(n):
        data = bytearray()
        while len(data) < n:
            remaining = deadline - time.monotonic()
            require(remaining > 0, 503)
            sock.settimeout(remaining)
            chunk = sock.recv(n - len(data))
            require(chunk, 503)
            data.extend(chunk)
        return data

    size, = struct.unpack(">I", read(4))
    require(0 < size <= LIMIT)
    body = json.loads(read(size).decode("utf-8"))
    require(isinstance(body, dict))
    return body


class UnixRelay:
    def __init__(self, path, allow_peer):
        self.path, self.allow_peer = path, allow_peer

    def __call__(self, profile, session, args):
        request_id = str(uuid.uuid4())
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                sock.settimeout(3)
                sock.connect(os.fspath(self.path))
                require(peer(sock, self.allow_peer) is True, 403)
                send(sock, dict(version=1, id=request_id, action=args["action"],
                                session_id=session, profile=profile, args=args))
                reply = receive(sock)
                require(reply.keys() == {"id", "status", "result"} and reply["id"] == request_id, 403)
                status = reply["status"]
                require(status == 200, status if status in (403, 404, 409, 422) else 503)
                return reply["result"]
        except (OSError, ValueError):
            require(False, 503)


class StudioListener:
    """서명과 PID를 확인한 서버 정책이 해당 게이트웨이의 프로필을 돌려준다."""

    def __init__(self, path, studio, allow_peer):
        self.path = Path(path).absolute()
        self.studio = studio
        self.allow_peer = allow_peer
        self._lifecycle = threading.Lock()
        self._lock = threading.Lock()
        self._active = set()
        self._workers = []
        self._server = None
        self._bound = None

    def start(self):
        with self._lifecycle:
            if self._server is not None:
                return self
            require(callable(self.allow_peer), 403)
            self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            directory = self.path.parent.lstat()
            require(stat.S_ISDIR(directory.st_mode) and directory.st_uid == os.getuid()
                    and directory.st_mode & 0o077 == 0, 403)
            server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self._server = server
            try:
                # 기존 파일과 다른 서버의 소켓은 지우지 않는다.
                server.bind(os.fspath(self.path))
                self._bound = self.path.lstat()
                require(stat.S_ISSOCK(self._bound.st_mode), 403)
                self.path.chmod(0o600)
                server.listen(8)
                server.settimeout(0.2)
                for _ in range(4):
                    worker = threading.Thread(target=self._listen, args=(server,), daemon=True)
                    worker.start()
                    self._workers.append(worker)
            except BaseException:
                self._stop()
                raise
            return self

    def _listen(self, server):
        while self._server is server:
            try:
                sock, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            with sock:
                with self._lock:
                    if self._server is not server:
                        return
                    self._active.add(sock)
                try:
                    self.studio.serve_peer(sock, self.allow_peer)
                except (OSError, ApiError, ValueError, TypeError):
                    # 연결 중단이나 응답 인코딩 실패는 이 연결에만 한정한다.
                    pass
                finally:
                    with self._lock:
                        self._active.remove(sock)

    def close(self):
        with self._lifecycle:
            if self._server is not None:
                self._stop()

    def _stop(self):
        with self._lock:
            server, self._server = self._server, None
            server.close()
            for sock in self._active:
                with suppress(OSError):
                    sock.shutdown(socket.SHUT_RDWR)
        for worker in self._workers:
            worker.join()
        self._workers.clear()
        bound, self._bound = self._bound, None
        if bound is not None:
            with suppress(FileNotFoundError):
                if os.path.samestat(bound, self.path.lstat()):
                    self.path.unlink()


def serve(sock, allow_peer, dispatch, seen):
    """한 연결에서 한 요청만 받는다. 허용된 게이트웨이 PID의 실제 프로필을 대조한다."""
    request_id = None
    result = None
    try:
        owner = peer(sock, allow_peer)
        request = receive(sock)
        require(request.keys() == {"version", "id", "action", "session_id", "profile", "args"})
        require(type(request["version"]) is int and request["version"] == 1)
        require(isinstance(owner, str) and owner == request["profile"], 403)
        require(request["action"] == request["args"]["action"])
        request_id = str(uuid.UUID(request["id"]))
        with _lock:
            require(request_id not in seen, 403)
            require(len(seen) < 100000, 503)
            seen.add(request_id)
        result = dispatch(owner, request["session_id"], request["args"])
        status = 200
    except ApiError as exc:
        status = exc.status
    except Exception:
        status = 503
    sock.settimeout(3)
    send(sock, dict(id=request_id, status=status, result=result))
