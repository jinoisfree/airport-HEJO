"""전용 중계기 소유의 일회용 Chromium. 신뢰한 실행 파일과 내부 CDP 호출만 받는다."""

import json
import os
import re
import select
import selectors
import signal
import socket
import socketserver
import subprocess
import tempfile
import threading
import time

from .secure_screen_launch import public_addresses, validate_executable


_TIMEOUT = 5.0
_REAP_TIMEOUT = 5.0
_MAX_MESSAGE_BYTES = 16 * 1024 * 1024


class _Tunnel(socketserver.BaseRequestHandler):
    """TLS는 브라우저가 끝까지 소유한다. 평문 요청은 지정된 시험 서버만 허용한다."""

    def handle(self):
        client = self.request
        client.settimeout(_TIMEOUT)
        try:
            header = bytearray()
            while b"\r\n\r\n" not in header:
                data = client.recv(4096)
                if not data or len(header) + len(data) > 16384:
                    return
                header.extend(data)
            line, rest = header.split(b"\r\n", 1)
            match = re.fullmatch(rb"CONNECT ([a-zA-Z0-9.-]+):443 HTTP/1\.[01]", line)
            if match and not self.server.test_port:
                addresses = public_addresses(match[1].decode().lower())
                port = 443
            elif self.server.test_port:
                port = self.server.test_port
                request = re.fullmatch(
                    rb"(GET|POST) http://(?:127\.0\.0\.1|localhost):([0-9]+)(/[^ ]*) HTTP/1\.1", line)
                if not request or int(request[2]) != port:
                    return
                addresses = ["127.0.0.1"]
            else:
                return
            for address in addresses:
                if self.server.stopped.is_set():
                    return
                try:
                    remote = socket.create_connection((address, port), timeout=_TIMEOUT)
                    break
                except OSError:
                    continue
            else:
                return
            with remote:
                if match:
                    client.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                else:
                    remote.sendall(request[1] + b" " + request[3] + b" HTTP/1.0\r\n" + rest)
                peers = {client: remote, remote: client}
                while not self.server.stopped.is_set():
                    for source in select.select(list(peers), [], [], 0.5)[0]:
                        data = source.recv(65536)
                        if not data:
                            return
                        peers[source].sendall(data)
        except (ValueError, OSError):
            return  # 요청과 주소는 기록하지 않는다.


class _PublicProxy(socketserver.ThreadingTCPServer):
    daemon_threads = True
    test_port = None

    def __init__(self):
        super().__init__(("127.0.0.1", 0), _Tunnel)
        self.stopped = threading.Event()
        self.worker = threading.Thread(target=self.serve_forever, args=(0.05,), daemon=True)
        self.worker.start()

    def close(self):
        self.stopped.set()
        self.shutdown()
        self.server_close()
        self.worker.join()


class SecureBrowserRuntime:
    """호출을 하나씩 처리한다. 파이프 오류·기한 초과 후에는 절대 재연결하지 않는다."""

    def __init__(self, executable: str):
        binary = validate_executable(executable)
        headless = "--headless" if binary.name == "chrome-headless-shell" else "--headless=new"
        self._serial = threading.RLock()
        self._state = threading.Lock()
        self._closed = False
        self._disposed = False
        self._sequence = 0
        self._pending = bytearray()
        self._home = tempfile.TemporaryDirectory()
        home = self._home.name
        self._proxy = _PublicProxy()
        try:
            # 자식에서만 stdin/stdout을 CDP fd 3/4로 옮긴다. 실행 경로는 셸 인자로만 준다.
            self._process = subprocess.Popen(
                ["/bin/sh", "-c", 'exec 3<&0 4>&1 </dev/null >/dev/null; exec "$@"',
                 "chromium", str(binary), "--remote-debugging-pipe", headless,
                 "--enable-automation", "--incognito", "--no-first-run", "--disable-sync",
                 "--disable-background-networking", "--disable-extensions", "--disable-breakpad",
                 f"--proxy-server=http://127.0.0.1:{self._proxy.server_address[1]}",
                 "--proxy-bypass-list=<-loopback>", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
                 "--disable-quic", "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
                 "--disable-crash-reporter", "--password-store=basic", "--use-mock-keychain",
                 f"--user-data-dir={home}/profile", "about:blank"],
                cwd=home, env={"HOME": home, "TMPDIR": home, "PATH": os.defpath},
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                start_new_session=True, bufsize=0,
            )
        except BaseException:
            self._proxy.close()
            self._home.cleanup()
            raise
        try:
            self._write = self._process.stdin.fileno()
            self._read = self._process.stdout.fileno()
            os.set_blocking(self._write, False)
            os.set_blocking(self._read, False)
            self.call("Browser.getVersion")
        except BaseException:
            self.close()
            raise

    def allow_test_origin(self, origin: str) -> None:
        match = re.fullmatch(r"http://127\.0\.0\.1:([1-9][0-9]{0,4})", origin)
        if not match or int(match[1]) > 65535 or int(match[1]) == 9119 or self._proxy.test_port:
            raise ValueError
        self._proxy.test_port = int(match[1])

    @property
    def alive(self) -> bool:
        with self._state:
            return not self._closed and self._process.poll() is None

    def close(self) -> None:
        # 진행 중인 읽기를 먼저 깨운다. 파이프를 닫고 임시 프로필을 지우는 것은 호출 종료 뒤다.
        with self._state:
            if not self._closed:
                self._closed = True
                try:
                    os.killpg(self._process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                except PermissionError:
                    # macOS에서는 기동 직후 이미 종료된 그룹도 EPERM을 반환할 수 있다.
                    if self._process.poll() is None:
                        raise
        with self._serial:
            if self._disposed:
                return
            self._proxy.close()
            self._process.wait(timeout=_REAP_TIMEOUT)
            self._process.stdin.close()
            self._process.stdout.close()
            self._pending.clear()
            self._home.cleanup()
            self._disposed = True

    def call(self, method: str, params: dict | None = None, session_id: str | None = None) -> dict:
        with self._serial:
            if not self.alive:
                self.close()
                raise RuntimeError("브라우저 종료")
            self._sequence += 1
            request = {"id": self._sequence, "method": method, "params": params or {}}
            if session_id is not None:
                request["sessionId"] = session_id
            payload = json.dumps(request, allow_nan=False).encode() + b"\0"
            try:
                response = self._exchange(payload, time.monotonic() + _TIMEOUT)
                if not self.alive or response.get("sessionId") != session_id:
                    raise ValueError
            except (OSError, ValueError, RecursionError):
                self.close()
                raise RuntimeError("브라우저 통신 실패") from None
            if "error" in response or not isinstance(response.get("result"), dict):
                raise RuntimeError("브라우저 요청 거절")
            return response["result"]

    def _exchange(self, payload: bytes, deadline: float) -> dict:
        with selectors.DefaultSelector() as selector:
            selector.register(self._write, selectors.EVENT_WRITE)
            remaining = memoryview(payload)
            while remaining:
                _wait(selector, deadline)
                remaining = remaining[os.write(self._write, remaining):]
            selector.unregister(self._write)
            selector.register(self._read, selectors.EVENT_READ)
            while True:
                end = self._pending.find(0)
                while end == -1:
                    _wait(selector, deadline)
                    data = os.read(self._read, 65536)
                    if not data:
                        raise BrokenPipeError
                    start = len(self._pending)
                    self._pending.extend(data)
                    end = self._pending.find(0, start)
                    if end == -1 and len(self._pending) > _MAX_MESSAGE_BYTES:
                        raise ValueError
                if end > _MAX_MESSAGE_BYTES:
                    raise ValueError
                message = json.loads(self._pending[:end])
                del self._pending[:end + 1]
                if not isinstance(message, dict):
                    raise ValueError
                if "id" not in message:
                    continue  # 이벤트는 중계하거나 보관하지 않는다.
                if message["id"] != self._sequence:
                    raise ValueError
                return message


def _wait(selector: selectors.BaseSelector, deadline: float) -> None:
    remaining = deadline - time.monotonic()
    if remaining <= 0 or not selector.select(remaining):
        raise TimeoutError
