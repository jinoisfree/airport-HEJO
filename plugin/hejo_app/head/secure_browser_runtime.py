"""전용 중계기 소유의 일회용 Chromium. 신뢰한 실행 파일과 내부 CDP 호출만 받는다."""

import json
import os
import selectors
import signal
import subprocess
import tempfile
import threading
import time
from contextlib import suppress
from pathlib import Path


_TIMEOUT = 5.0
_REAP_TIMEOUT = 5.0
_MAX_MESSAGE_BYTES = 16 * 1024 * 1024


class SecureBrowserRuntime:
    """호출을 하나씩 처리한다. 파이프 오류·기한 초과 후에는 절대 재연결하지 않는다."""

    def __init__(self, executable: str):
        binary = Path(executable).resolve()
        if (not Path(executable).is_absolute() or binary.name != "chrome-headless-shell"
                or not binary.is_file() or not os.access(binary, os.X_OK)):
            raise ValueError("시험용 Chromium headless shell이 필요합니다")
        self._serial = threading.RLock()
        self._state = threading.Lock()
        self._closed = False
        self._disposed = False
        self._sequence = 0
        self._pending = bytearray()
        self._home = tempfile.TemporaryDirectory()
        home = self._home.name
        try:
            # 자식에서만 stdin/stdout을 CDP fd 3/4로 옮긴다. 실행 경로는 셸 인자로만 준다.
            self._process = subprocess.Popen(
                ["/bin/sh", "-c", 'exec 3<&0 4>&1 </dev/null >/dev/null; exec "$@"',
                 "chromium", str(binary), "--remote-debugging-pipe", "--headless",
                 "--enable-automation", "--incognito", "--no-first-run", "--disable-sync",
                 "--disable-background-networking", "--disable-extensions", "--disable-breakpad",
                 "--disable-crash-reporter", "--password-store=basic", "--use-mock-keychain",
                 f"--user-data-dir={home}/profile", "about:blank"],
                cwd=home, env={"HOME": home, "TMPDIR": home, "PATH": os.defpath},
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                start_new_session=True, bufsize=0,
            )
        except BaseException:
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

    @property
    def alive(self) -> bool:
        with self._state:
            return not self._closed and self._process.poll() is None

    def close(self) -> None:
        # 진행 중인 읽기를 먼저 깨운다. 파이프를 닫고 임시 프로필을 지우는 것은 호출 종료 뒤다.
        with self._state:
            if not self._closed:
                self._closed = True
                with suppress(ProcessLookupError):
                    os.killpg(self._process.pid, signal.SIGKILL)
        with self._serial:
            if self._disposed:
                return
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
