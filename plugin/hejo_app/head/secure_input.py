"""보안 입력 요청 저장소(75차, 계약 6절 **보안 입력 카드**). 메모리에만 둔다.

- 요청은 헤드 도구 `hejo_secure_input`이 만들고(헤드 세션·주제·기억한 브라우저 대상), 앱이 헤드 주제를 보는 동안 목록으로 읽어 카드로
  보이며, 사용자가 넣은 값은 `submit` 경로가 이 요청 하나에 한 번만 쓰고 버린다. 값은 이 저장소에 두지 않는다.
- 같은 헤드 세션의 대기 요청은 하나다(새 요청이 옛 요청을 `cancelled`로 닫는다). 만료는 300초.
- 결과(`entered`·`cancelled`·`expired`·`failed`, 넣었으면 글자 수)는 기다리는 도구 스레드에 이벤트로 넘긴다.
"""

from __future__ import annotations

import secrets
import threading
import time
from dataclasses import dataclass, field
from typing import Any, Callable

TTL_SECONDS = 300
MAX_PENDING = 32
FINISH_GRACE_SECONDS = 15.0   # 만료 직전에 시작한 입력이 끝나기를 더 기다리는 시간(넣었는데 만료로 알리지 않게)

WAITING = "waiting"
BUSY = "busy"           # 입력을 넣는 중(목록·취소·두 번째 입력에서 빠진다)
ENTERED = "entered"
CANCELLED = "cancelled"
EXPIRED = "expired"
FAILED = "failed"
_FINAL = (ENTERED, CANCELLED, EXPIRED, FAILED)
MODES = ("text", "keypad")


@dataclass(eq=False)
class SecureRequest:
    id: str
    mode: str
    label: str
    origin: str
    topic_id: str
    profile: str
    session: str
    focus: Any                      # browser_cdp.Focus(값 없음)
    expires: float                  # Unix 초
    live: Callable[[], bool] = field(repr=False)
    state: str = WAITING
    length: int | None = None
    done: threading.Event = field(default_factory=threading.Event)

    def item(self) -> dict[str, Any]:
        return {"id": self.id, "mode": self.mode, "label": self.label, "origin": self.origin, "expires": int(self.expires)}

    def result(self) -> dict[str, Any]:
        body: dict[str, Any] = {"status": self.state}
        if self.state == ENTERED and self.length is not None:
            body["length"] = self.length
        return body


class SecureInputs:
    """요청 표. 모든 상태 변경은 잠금 안에서 하고, 끝난 요청은 표에서 바로 뺀다."""

    def __init__(self, clock: Callable[[], float] = time.time, *, poll_seconds: float = 1.0):
        self._clock = clock
        self._lock = threading.Lock()
        self._items: dict[str, SecureRequest] = {}
        self.poll_seconds = poll_seconds

    # -- 만들기·읽기 -------------------------------------------------------------------------------------------------
    def create(self, *, profile: str, session: str, topic_id: str, mode: str, label: str, focus: Any,
               live: Callable[[], bool]) -> SecureRequest | None:
        if mode not in MODES:
            return None
        with self._lock:
            self._prune()
            old = next((r for r in self._items.values() if r.profile == profile and r.session == session), None)
            # 선점 이후에는 이전 입력이 끝날 때까지 같은 세션에 새 카드를 열지 않는다.
            if (old is not None and old.state == BUSY) or not live():
                return None
            if old is not None:
                self._close(old, CANCELLED)
            if len(self._items) >= MAX_PENDING:
                return None
            request = SecureRequest("sin_" + secrets.token_urlsafe(18), mode, label, focus.origin, topic_id, profile,
                                    session, focus, self._clock() + TTL_SECONDS, live)
            self._items[request.id] = request
        return request

    def list(self, topic_id: str, head_profile: str | None = None) -> list[dict[str, Any]]:
        """그 주제에서 대기 중인 요청(만든 순서). `head_profile`이 주어지면 그 헤드가 만든 것만."""
        with self._lock:
            return [r.item() for r in list(self._items.values())
                    if r.topic_id == topic_id and self._waiting(r) and (head_profile is None or r.profile == head_profile)]

    def get(self, request_id: str) -> SecureRequest | None:
        """대기 중이고 만료 전인 요청."""
        with self._lock:
            return self._pending(request_id)

    # -- 입력·취소 ---------------------------------------------------------------------------------------------------
    def claim(self, request_id: str) -> SecureRequest | None:
        """입력을 시작한다(한 번만). 대기 중이 아니거나 만료됐으면 None."""
        with self._lock:
            request = self._pending(request_id)
            if request is None:
                return None
            request.state = BUSY
            return request

    def finish(self, request: SecureRequest, state: str, length: int | None = None) -> None:
        if state not in _FINAL:
            raise ValueError("state")
        with self._lock:
            if request.state not in _FINAL:
                request.length = length if state == ENTERED else None
                self._close(request, state)

    def cancel(self, request_id: str) -> bool:
        with self._lock:
            request = self._pending(request_id)
            if request is None:
                return False
            self._close(request, CANCELLED)
            return True

    # -- 도구 대기 ---------------------------------------------------------------------------------------------------
    def wait(self, request: SecureRequest) -> dict[str, Any]:
        """끝날 때까지(최대 만료까지, 입력 중이면 조금 더) 기다려 `{"status", "length"?}`를 돌려준다. 값은 없다."""
        grace_until: float | None = None
        while True:
            if request.done.wait(self.poll_seconds):
                return request.result()
            with self._lock:
                now = self._clock()
                if request.state == WAITING:
                    self._waiting(request)
                elif request.state == BUSY and now >= request.expires:
                    grace_until = grace_until if grace_until is not None else now + FINISH_GRACE_SECONDS
                    if now >= grace_until:
                        request.length = None
                        self._close(request, FAILED)
            if request.done.is_set():
                return request.result()

    # -- 내부 --------------------------------------------------------------------------------------------------------
    def _pending(self, request_id: str) -> SecureRequest | None:
        request = self._items.get(request_id) if isinstance(request_id, str) else None
        return request if request is not None and self._waiting(request) else None

    def _waiting(self, request: SecureRequest) -> bool:
        if request.state != WAITING:
            return False
        if self._clock() >= request.expires:
            self._close(request, EXPIRED)
            return False
        try:
            if request.live():
                return True
        except Exception:  # noqa: BLE001 - 연결·DB 확인 실패는 값이나 예외 원문 없이 대기를 닫는다
            pass
        self._close(request, FAILED)
        return False

    def _close(self, request: SecureRequest, state: str) -> None:
        request.state = state
        request.focus = None
        self._items.pop(request.id, None)
        request.done.set()

    def _prune(self) -> None:
        now = self._clock()
        for request in list(self._items.values()):
            if request.state == WAITING and now >= request.expires:
                self._close(request, EXPIRED)
