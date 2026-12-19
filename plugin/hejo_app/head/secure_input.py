"""보안 입력 요청 저장소(75차, 계약 6절 **보안 입력 카드**). 메모리에만 둔다.

- 요청은 헤드 도구 `hejo_secure_input`이 만들고(헤드 세션·주제·기억한 브라우저 대상), 앱이 헤드 주제를 보는 동안 목록으로 읽어 카드로
  보이며, 사용자가 넣은 값은 `submit` 경로가 이 요청 하나에 한 번만 쓰고 버린다. 값은 이 저장소에 두지 않는다.
- 같은 헤드 세션의 대기 요청은 하나다(새 요청이 옛 요청을 `cancelled`로 닫는다). 만료는 300초.
- 확인한 입력만 길이와 함께 알린다. 전송 도중 확인을 잃으면 `unconfirmed`로 닫는다.
"""

from __future__ import annotations

import json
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
UNCONFIRMED = "unconfirmed"
MODES = ("text", "keypad")
# 로컬 중계에서 이 순서가 전송 번호다. 기존 네 상태의 번호는 바꾸지 않는다.
RESULT_STATES = (FAILED, CANCELLED, EXPIRED, ENTERED, UNCONFIRMED)


def result_body(status: str, length: int, mode: str) -> dict:
    """프로세스 경계에서는 허용한 상태와 검증된 길이만 새로 구성한다."""
    if status not in RESULT_STATES or mode not in MODES or type(length) is not int:
        raise ValueError
    if status == ENTERED:
        if not 1 <= length <= (12 if mode == "keypad" else 64):
            raise ValueError
        return {"status": status, "length": length}
    if length:
        raise ValueError
    return {"status": status}


def validate_result(raw: str, mode: str) -> dict:
    """중계·도구 반환·완료 이벤트 모두 중복 키나 추가 필드를 허용하지 않는다."""
    if not isinstance(raw, str) or len(raw) > 128:
        raise ValueError
    pairs = json.loads(raw, object_pairs_hook=tuple)
    if not isinstance(pairs, tuple):
        raise ValueError
    body = dict(pairs)
    result = result_body(body.get("status"), body.get("length", 0), mode)
    if len(pairs) != len(result) or body.keys() != result.keys():
        raise ValueError
    return result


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

    def can_send(self, request: SecureRequest) -> bool:
        """브라우저가 실제로 쓰기 직전에도 선점·권한과 대기 기한을 확인한다."""
        with self._lock:
            return (self._items.get(request.id) is request and request.state == BUSY
                    and self._clock() < request.expires + FINISH_GRACE_SECONDS and self._live(request))

    def finish(self, request: SecureRequest, state: str, length: int | None = None) -> str:
        """먼저 닫힌 결과가 우선이다. 늦은 성공이 도구와 앱의 결과를 갈라놓지 않는다."""
        if state not in (ENTERED, FAILED, UNCONFIRMED):
            raise ValueError("state")
        with self._lock:
            if request.state == BUSY:
                request.length = length if state == ENTERED else None
                self._close(request, state)
            return request.state

    def cancel(self, request_id: str) -> bool:
        with self._lock:
            request = self._pending(request_id)
            if request is None:
                return False
            self._close(request, CANCELLED)
            return True

    def abandon(self, request: SecureRequest) -> dict[str, Any]:
        """도구의 대기가 중단됐다. 사용자 취소와 구별하고, 제출·종료와 한 잠금에서 대조한다."""
        with self._lock:
            if request.state == WAITING:
                self._close(request, FAILED)
            elif request.state == BUSY:
                self._close(request, UNCONFIRMED)
            return request.result()

    # -- 도구 대기 ---------------------------------------------------------------------------------------------------
    def wait(self, request: SecureRequest) -> dict[str, Any]:
        """끝날 때까지(최대 만료까지, 입력 중이면 조금 더) 기다려 `{"status", "length"?}`를 돌려준다. 값은 없다."""
        while True:
            if request.done.wait(self.poll_seconds):
                return request.result()
            with self._lock:
                if request.state == WAITING:
                    self._waiting(request)
                elif request.state == BUSY and self._clock() >= request.expires + FINISH_GRACE_SECONDS:
                    self._close(request, UNCONFIRMED)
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
        if self._live(request):
            return True
        self._close(request, FAILED)
        return False

    @staticmethod
    def _live(request: SecureRequest) -> bool:
        try:
            return request.live()
        except Exception:  # 연결·DB 확인 실패로 권한을 알 수 없으면 전송하지 않는다.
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
