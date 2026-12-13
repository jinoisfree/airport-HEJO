"""개발실 로컬 중계. 프로세스 서명과 프로필 대조는 서버가 제공한 정책만 신뢰한다."""

import json
import os
import socket
import struct
import sys
import threading
import time
import uuid

from ..errors import ApiError
from .guard import require

LIMIT = 1024 * 1024
_lock = threading.Lock()


def peer(sock, allow_peer):
    require(sock.family == socket.AF_UNIX and allow_peer, 403)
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
    identity = allow_peer(pid)
    require(identity, 403)
    return identity


def send(sock, body):
    data = json.dumps(body, allow_nan=False).encode()
    require(0 < len(data) <= LIMIT)
    sock.sendall(struct.pack(">I", len(data)) + data)


def receive(sock):
    deadline = time.monotonic() + 60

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
