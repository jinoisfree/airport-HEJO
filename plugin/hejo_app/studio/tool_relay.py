"""서버가 명시적으로 지정한 도구 헬퍼에만 검증된 요청을 한 번 전송한다."""

import os
import socket
import stat
from collections.abc import Callable
from pathlib import Path
from time import monotonic

from .guard import require
from .identity import pinned_peer
from .ipc import peer
from .packages import LocalPackages, _RESPONSE_LIMIT

_READY = b"HEJOTO01"
_PREPARE_SECONDS = 3
_RESULT_SECONDS = 100


def _remaining(deadline):
    seconds = deadline - monotonic()
    require(seconds > 0, 503)
    return seconds


def _read(sock, size, deadline):
    data = bytearray()
    while len(data) < size:
        sock.settimeout(_remaining(deadline))
        chunk = sock.recv(size - len(data))
        require(chunk, 503)
        data.extend(chunk)
    return bytes(data)


def tool_packages(directory: Path, helper_pin: tuple[bytes, str],
                  still_trusted: Callable[[], bool]) -> LocalPackages:
    require(directory.is_absolute() and callable(still_trusted), 403)
    policy = pinned_peer(*helper_pin)
    ipc = directory / "IPC"
    endpoint = ipc / "tool.sock"

    def verify_path():
        for path, mode in ((directory, stat.S_IFDIR | 0o700), (ipc, stat.S_IFDIR | 0o700),
                           (endpoint, stat.S_IFSOCK | 0o600)):
            info = path.lstat()
            require(info.st_uid == os.getuid() and info.st_mode == mode, 403)

    def verify_peer(sock):
        require(peer(sock, policy) is True, 403)
        require(still_trusted() is True, 403)

    def exchange(request: bytes, authorize: Callable[[], None]) -> bytes:
        # ToolJob.request가 정규화와 요청 크기 검사를 마친 바이트를 그대로 보낸다.
        frame = len(request).to_bytes(4, "big") + request
        deadline = monotonic() + _PREPARE_SECONDS
        verify_path()
        require(still_trusted() is True, 403)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(_remaining(deadline))
            sock.connect(os.fspath(endpoint))
            verify_path()
            verify_peer(sock)
            require(_read(sock, len(_READY), deadline) == _READY, 403)
            # 준비 응답을 기다리는 동안 전달 세션이나 프로필 권한이 바뀔 수 있다.
            authorize()
            verify_path()
            verify_peer(sock)
            sock.settimeout(_remaining(deadline))
            sock.sendall(frame)
            deadline = monotonic() + _RESULT_SECONDS
            size = int.from_bytes(_read(sock, 4, deadline), "big")
            require(0 < size <= _RESPONSE_LIMIT, 503)
            result = _read(sock, size, deadline)
            # 일회용 소켓 경로가 사라져도 열린 연결의 상대를 확인한 뒤 수신을 알린다.
            verify_peer(sock)
            sock.settimeout(_remaining(deadline))
            sock.sendall(b"\x01")
            return result

    return LocalPackages.with_transport(exchange)
