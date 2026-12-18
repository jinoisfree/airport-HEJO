"""격리 실증 전용. HEJO가 직계 자식에 전용 소켓을 상속할 수 있다고 가정한다."""

import hmac
import json
import os
import secrets
import socket
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path
from threading import Lock
from time import monotonic
from types import SimpleNamespace


def claim(profile, session, manager):
    return json.dumps([profile, session, manager], separators=(",", ":")).encode()


@contextmanager
def employee(profile, session, manager):
    """시험 실행기가 정한 직원 문맥만 주입한다. 자식은 소켓을 재위임하지 않는다."""
    server, child = socket.socketpair(type=socket.SOCK_DGRAM)
    with server, child:
        server.settimeout(5)
        fd = child.fileno()
        with subprocess.Popen(
            [sys.executable, "-IB", __file__, str(fd)],
            pass_fds=(fd,), env={k: os.environ[k] for k in ("HOME", "HERMES_HOME")},
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        ) as process:
            child.close()
            try:
                server.send(claim(profile, session, manager))
                yield process, server
            finally:
                if process.poll() is None:
                    process.terminate()


class Receipt:
    """실행기가 소유한 한 연결에서 하나의 잠금 요청만 검증한다."""

    def __init__(self, requests, connection, profile, session, manager):
        from hejo_app.head.vault_request_tool import MANAGERS

        self._requests = requests
        self._connection = connection
        self._args = profile, session, manager
        self._identity = requests._identity(profile, session)
        self._lock = Lock()
        self._expected = None
        process, channel = connection
        message = claim(*self._args)
        if not self._identity or manager not in MANAGERS or process.poll() is not None:
            return
        try:
            if channel.recv(len(message) + 1) != message:
                return
            nonce = secrets.token_bytes(32)
            self._deadline = monotonic() + 5
            channel.send(nonce)
            self._expected = nonce + message
        except OSError:
            return

    def accept(self, active_requests, active_connection):
        with self._lock:
            expected, self._expected = self._expected, None
        if (expected is None or active_connection is not self._connection
                or active_requests is not self._requests):
            return False
        process, channel = active_connection
        if process.poll() is not None:
            return False
        try:
            response = channel.recv(len(expected) + 1)
        except OSError:
            return False
        profile, session, manager = self._args
        accepted = (hmac.compare_digest(response, expected)
                    and active_requests._identity(profile, session) == self._identity
                    and process.poll() is None and monotonic() < self._deadline
                    and active_requests.create(
                        profile, session, manager, expected_identity=self._identity,
                        still_connected=lambda: process.poll() is None and monotonic() < self._deadline))
        if process.poll() is None:
            channel.send(b"1" if accepted else b"0")
        return accepted


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin"))
    from hejo_app.head.vault_request_tool import make_handler

    with socket.socket(fileno=int(sys.argv[1])) as channel:
        channel.set_inheritable(False)
        channel.settimeout(10)
        profile, session, manager = json.loads(channel.recv(4096))

        def submit(staff, session_id, requested):
            message = claim(staff, session_id, requested)
            channel.send(message)
            nonce = channel.recv(32)
            channel.send(nonce + message)
            return channel.recv(1) == b"1"

        handler = make_handler(SimpleNamespace(profile_name=profile), lambda: profile, submit)
        result = handler({"manager": manager}, session_id=session)
        sys.exit(0 if result == '{"ok":true}' else 1)
