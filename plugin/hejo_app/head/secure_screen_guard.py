"""격리 브라우저의 사용자 권한과 세대별 AI 접근을 상호 배제한다."""

import math
import secrets
import threading
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager


class ScreenGuard:
    """중계기가 직접 접근을 막은 새 브라우저에만 open_ai를 호출한다."""

    def __init__(self) -> None:
        self._condition = threading.Condition()
        self._user_lock = threading.Lock()
        self._phase = "new"
        self._active = 0
        self._generation = 0
        self._token: str | None = None

    def open_ai(self) -> None:
        with self._condition:
            if self._phase != "new":
                raise PermissionError
            self._phase = "ai"

    @contextmanager
    def ai(self, generation: int | None = None) -> Iterator[int]:
        with self._condition:
            if self._phase != "ai" or (generation is not None and generation != self._generation):
                raise PermissionError
            self._active += 1
        try:
            yield self._generation
        except BaseException:
            with self._condition:
                self._phase = "blocked"
            raise
        finally:
            with self._condition:
                self._active -= 1
                if not self._active:
                    self._condition.notify_all()

    def acquire(self, revoke: Callable[[], None], timeout: float = 3.0) -> str:
        """revoke는 자체 제한 시간 안에 연결·구독 종료를 확인하고 실패하면 예외를 낸다."""
        with self._condition:
            if self._phase != "ai":
                raise PermissionError
            self._phase = "draining"
        try:
            if not math.isfinite(timeout) or timeout <= 0:
                raise TimeoutError
            deadline = time.monotonic() + timeout
            # 종료 처리 중 다른 스레드가 ai()에서 나올 수 있어야 한다.
            if revoke() is not None:
                raise PermissionError
            with self._condition:
                self._condition.wait_for(lambda: not self._active, deadline - time.monotonic())
                if self._active or time.monotonic() >= deadline:
                    raise TimeoutError
                if self._phase != "draining":
                    raise PermissionError
                self._token = secrets.token_hex(32)
                return self._token
        finally:
            with self._condition:
                self._phase = "blocked"

    def _require_token(self, token: str) -> None:
        if (self._token is None or type(token) is not str or not token.isascii()
                or not secrets.compare_digest(self._token, token)):
            raise PermissionError

    @contextmanager
    def user(self, token: str) -> Iterator[None]:
        with self._user_lock:
            with self._condition:
                self._require_token(token)
            try:
                yield
            except BaseException:
                with self._condition:
                    self._token = None
                raise

    def close(self, token: str) -> None:
        # 대기 중인 사용자 작업도 진입할 때 토큰을 다시 확인한다.
        with self._condition:
            self._require_token(token)
            self._token = None

    def resume(self, token: str, verify: Callable[[], None]) -> None:
        """사용자 작업 종료 후 검증한다. 동시 취소가 먼저 끝나면 다시 열지 않는다."""
        with self.user(token):
            if verify() is not None:
                raise PermissionError
            with self._condition:
                self._require_token(token)
                self._token = None
                self._generation += 1
                self._phase = "ai"
