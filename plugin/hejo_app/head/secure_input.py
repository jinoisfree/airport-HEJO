"""보안 입력 요청 저장소(75차, 계약 6절 **보안 입력 카드**). 메모리에만 둔다.

- 요청은 헤드 도구 `hejo_secure_input`이 만들고(헤드 세션·주제·기억한 브라우저 대상), 앱이 헤드 주제를 보는 동안 목록으로 읽어 카드로
  보이며, 사용자가 넣은 값은 `submit` 경로가 이 요청 하나에 한 번만 쓰고 버린다. 값은 이 저장소에 두지 않는다.
- 같은 헤드 세션의 대기 요청은 하나다(새 요청이 옛 요청을 `cancelled`로 닫는다). 연결된 화면 외에는 300초 후 만료한다.
- 확인한 입력만 길이와 함께 알린다. 전송 도중 확인을 잃으면 `unconfirmed`로 닫는다.
- `screen`은 여러 화면을 조작한 뒤 명시적으로 완료한다. `picture`는 헤드의 `keypad` 요청에서 서버가 정하고, `wait`는 입력 없이
  페이지 변화나 사용자 완료를 기다려 `done`으로 닫는다. 그림 키는 카드가 살아 있는 동안 이 저장소에만 있다.
- 카드의 생성과 종료는 `create`와 `_close` 두 곳뿐이다(설계 4.3).
- 인증 화면과 저장 사진의 분리(설계 4.6): 보호 표식 `(cdp_url, target_id, 최상위 loaderId)`과 카드 발급 세대를 이 저장소가 갖는다.
  표식은 카드 종료·전달 종료로 지우지 않는다. 탭이 이동하거나 닫히면 새 문서(새 loaderId)는 표식에 걸리지 않으므로 그것이
  해제이고, 옛 문서의 표식은 프로세스가 끝날 때까지 남겨 이동 직전에 찍힌 사진도 막는다. 주소는 `browser_key`로 모아 같은
  브라우저의 다른 철자를 하나로 본다. 값·그림은 표식에 넣지 않는다.
- 사용자가 부탁한 결과 사진(`result_allowed`)은 카드가 떴던 문서의 표식과, 탭별로 적은 조작 중 횟수·마지막 종료 시각을 본다.
"""

from __future__ import annotations

import asyncio
import json
import secrets
import threading
import time
from contextlib import contextmanager
from dataclasses import dataclass, field
from typing import Any, Awaitable, Callable

from .browser_control import BrowserControl, ScrollGrant

TTL_SECONDS = 300
MAX_PENDING = 32
FINISH_GRACE_SECONDS = 15.0   # 만료 직전에 시작한 입력이 끝나기를 더 기다리는 시간(넣었는데 만료로 알리지 않게)
PICTURE_KEYS = 6              # 그림 숫자판 제출의 키 수(계약 6절)

WAITING = "waiting"
BUSY = "busy"           # 입력을 넣는 중(목록·취소·두 번째 입력에서 빠진다)
ENTERED = "entered"
CANCELLED = "cancelled"
EXPIRED = "expired"
DISCONNECTED = "disconnected"
FAILED = "failed"
UNCONFIRMED = "unconfirmed"
DONE = "done"           # 대기가 끝났다. 인증 성공을 뜻하지 않는다
DONE_MODES = ("wait", "screen")
MODES = ("text", "keypad", *DONE_MODES)
CARD_MODES = (*MODES, "picture")
# 로컬 중계에서 이 순서가 전송 번호다. 기존 상태의 번호는 바꾸지 않는다.
RESULT_STATES = (FAILED, CANCELLED, EXPIRED, ENTERED, UNCONFIRMED, DONE, DISCONNECTED)
# 아무것도 입력하지 않은 것이 확정된 결과. 연결 상태와 무관하게 도구에 그대로 전달한다(계약 6절).
NOT_ENTERED = frozenset((FAILED, CANCELLED, EXPIRED, DISCONNECTED))

Document = tuple[str, str, str]  # (cdp_url, target_id, 최상위 문서 loaderId)


class ScreenResult(str):
    """IPC 클라이언트가 직접 조작 화면 전환을 확인한 결과. 공개 JSON에는 표시를 넣지 않는다."""


def checked_mode(requested: str, effective: str | None) -> str:
    """원래 방식 유지 또는 기존 입력에서 직접 조작 화면으로의 전환만 허용한다."""
    if requested in MODES:
        if effective is None or effective == requested:
            return requested
        if requested in ("text", "keypad") and effective == "screen":
            return effective
    raise ValueError


def result_body(status: str, length: int, mode: str) -> dict:
    """프로세스 경계에서는 실제 발급 방식에 맞는 상태와 검증된 길이만 새로 구성한다."""
    if status not in RESULT_STATES or mode not in MODES or type(length) is not int:
        raise ValueError
    if status == ENTERED:
        if mode in DONE_MODES or not 1 <= length <= (12 if mode == "keypad" else 64):
            raise ValueError
        return {"status": status, "length": length}
    if status == DONE and mode not in DONE_MODES:
        raise ValueError
    if status == DISCONNECTED and mode != "screen":
        raise ValueError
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


def browser_key(cdp_url: Any) -> str | None:
    """같은 브라우저를 가리키는 CDP 주소를 하나로 모은다. CDP는 루프백만 쓰므로 `localhost`·`127.0.0.1`·`::1`, 대소문자,
    끝 빗금, 스킴(http·ws·TLS 여부)이 달라도 포트가 같으면 같은 브라우저로 본다(더 많이 막는 쪽). 읽을 수 없으면 None."""
    from .browser_cdp import _endpoint

    endpoint = _endpoint(cdp_url) if isinstance(cdp_url, str) else None
    return None if endpoint is None else f"loopback:{endpoint[1]}"


def _document(value: Any) -> Document | None:
    """찍힌 문서·표식 `(브라우저 키, target_id, loaderId)`. 주소는 `browser_key`로 바꿔 둔다."""
    if (isinstance(value, tuple) and len(value) == 3
            and all(isinstance(part, str) and part and part.isprintable() for part in value)):
        key = browser_key(value[0])
        return None if key is None else (key, value[1], value[2])
    return None


def _default_changed(watch: Any) -> bool:
    """대기 카드의 페이지 변화 확인(도구 스레드에서 부른다). CDP 일시 오류는 변화로 보지 않는다."""
    from . import auth_watch

    try:
        return asyncio.run(auth_watch.changed(watch)) is True
    except Exception:  # noqa: BLE001
        return False


async def _default_open_documents(cdp_url: str) -> frozenset | None:
    from . import auth_watch

    return await auth_watch.open_documents(cdp_url)


@dataclass(eq=False)
class SecureRequest:
    id: str
    mode: str
    label: str
    origin: str
    topic_id: str
    profile: str
    session: str
    focus: Any = field(repr=False)  # browser_cdp.Focus 또는 SecureScreen. `wait`는 None
    expires: float                  # Unix 초
    live: Callable[[], bool] = field(repr=False)
    state: str = WAITING
    length: int | None = None
    done: threading.Event = field(default_factory=threading.Event)
    watch: Any = field(default=None, repr=False)          # auth_watch.Watch(`wait`만)
    image: bool = False                                   # `wait`에 `show`가 있었다
    keys: tuple[dict, ...] | None = field(default=None, repr=False)  # 그림 숫자판의 공개 키(발급 때 한 번 고정)
    # 연속 조회와 입력·반환이 같은 순간에 도착해도 조회가 입력을 밀어내지 않는다.
    stream_lock: asyncio.Lock = field(default_factory=asyncio.Lock, repr=False)
    stream_reading: bool = False
    stream_connection: threading.Event | None = field(default=None, repr=False)
    scroll: ScrollGrant = field(default_factory=ScrollGrant, repr=False)
    wheeling: bool = False
    screen_busy: bool = False
    screen_sent: bool = False
    control: BrowserControl | None = field(default=None, repr=False)
    touched: tuple[str, str] | None = None   # `screen`이 조작 중으로 적어 둔 탭. 닫힐 때 종료를 적는다

    def timeout_state(self, now: float) -> str | None:
        if self.control is not None and self.control.claimed:
            return DISCONNECTED if self.control.expired(now) else None
        return EXPIRED if now >= self.expires else None

    def item(self) -> dict[str, Any]:
        body: dict[str, Any] = {"id": self.id, "mode": self.mode, "label": self.label, "origin": self.origin,
                                "expires": 0 if self.mode == "screen" else int(self.expires)}
        if self.mode == "wait" and self.image:
            body["image"] = True
        return body

    def result(self) -> dict[str, Any]:
        body: dict[str, Any] = {"status": self.state}
        if self.state == ENTERED and self.length is not None:
            body["length"] = self.length
        return body

    def key_ids(self) -> frozenset[str]:
        return frozenset(key["id"] for key in self.keys or ())


class SecureInputs:
    """요청 표. 모든 상태 변경은 잠금 안에서 하고, 끝난 요청은 표에서 바로 뺀다."""

    def __init__(self, clock: Callable[[], float] = time.time, *, poll_seconds: float = 1.0,
                 changed: Callable[[Any], bool] | None = None,
                 open_documents: Callable[[str], Awaitable[frozenset | None]] | None = None):
        self._clock = clock
        self._lock = threading.Lock()
        self._items: dict[str, SecureRequest] = {}
        self._closing: list[tuple[SecureRequest, Any]] = []
        self.poll_seconds = poll_seconds
        self._changed = changed or _default_changed
        self._open_documents = open_documents or _default_open_documents
        # 인증 화면 보호(설계 4.6). 메모리에만 있고 재시작하면 사라진다(그래서 시작 표식을 다시 만든다).
        self._marks: set[Document] = set()
        # 직접 조작 중 다른 문서로 이동할 수 있어 같은 대상의 후속 화면도 기록에서 제외한다.
        self._direct_targets: set[tuple[str, str]] = set()
        self._started: set[str] = set()   # 시작 표식을 만든 CDP 주소
        self._generation = 0              # 카드 발급 세대(카드를 만들 때마다 1 증가)
        # 부탁받은 결과 사진의 보호. `_marks`와 달리 처음 볼 때 열려 있었을 뿐인 문서는 넣지 않는다(여는 시각으로 가린다).
        self._card_marks: set[Document] = set()
        self._created = clock()
        self._touch_lock = threading.Lock()
        self._touches: dict[tuple[str, str], tuple[int, float]] = {}   # 탭 → (조작 중 횟수, 마지막 종료 시각)

    @contextmanager
    def _locked(self):
        """표에서 먼저 제거한 뒤 브라우저 종료는 잠금 밖에서 수행한다. 도구는 폐기가 끝나야 깨어난다."""
        closing = []
        try:
            with self._lock:
                try:
                    yield
                finally:
                    closing, self._closing = self._closing, []
        finally:
            for request, screen in closing:
                try:
                    complete = getattr(screen, "complete", None) if request.state == DONE else None
                    if complete is not None:
                        complete()
                    else:
                        screen.close()
                except Exception:
                    request.state = UNCONFIRMED if request.screen_sent else FAILED
                finally:
                    request.done.set()

    # -- 만들기·읽기 -------------------------------------------------------------------------------------------------
    def create(self, *, profile: str, session: str, topic_id: str, mode: str, label: str, focus: Any = None,
               live: Callable[[], bool], watch: Any = None, origin: str | None = None,
               document: Document | None = None, image: bool = False,
               keys: list[dict] | tuple[dict, ...] | None = None) -> SecureRequest | None:
        """카드를 만드는 유일한 곳. `wait`는 `focus` 없이 `watch`를, `picture`는 고정한 공개 키를 받는다."""
        if mode not in CARD_MODES:
            return None
        if mode == "wait":
            if watch is None or focus is not None or keys is not None or not isinstance(origin, str) or not origin:
                return None
        else:
            if focus is None or watch is not None or image:
                return None
            if (mode == "picture") != (keys is not None):
                return None
            origin = "현재 탭" if mode == "screen" else focus.origin
        if keys is not None:
            keys = tuple(dict(key) for key in keys)
            if len({key.get("id") for key in keys}) != len(keys) or not keys:
                return None
        if document is None and focus is not None and getattr(focus, "documents", ()):
            top = focus.documents[0]
            document = (focus.cdp_url, focus.target_id, top.loader_id)
        document = _document(document)
        with self._locked():
            self._prune()
            old = next((r for r in self._items.values() if r.profile == profile and r.session == session), None)
            # 선점 이후에는 이전 입력이 끝날 때까지 같은 세션에 새 카드를 열지 않는다.
            if (old is not None and (old.state == BUSY or old.screen_busy or old.screen_sent)) or not live():
                return None
            if old is not None:
                self._close(old, CANCELLED)
            if len(self._items) >= MAX_PENDING:
                return None
            request = SecureRequest("sin_" + secrets.token_urlsafe(18), mode, label, origin, topic_id, profile,
                                    session, focus, self._clock() + TTL_SECONDS, live, watch=watch,
                                    image=bool(image) and mode == "wait", keys=keys,
                                    control=BrowserControl() if mode == "screen" else None)
            self._items[request.id] = request
            # 모드와 무관하게 그 탭의 문서를 표식으로 남기고 세대를 올린다(캡처 중 발급된 카드의 사진을 버리게).
            self._generation += 1
            if document is not None:
                self._marks.add(document)
                self._card_marks.add(document)
                if mode == "screen":
                    self._direct_targets.add(document[:2])
                    request.touched = document[:2]
                    self._touch(request.touched, True)
        return request

    def list(self, topic_id: str, head_profile: str | None = None) -> list[dict[str, Any]]:
        """그 주제에서 대기 중인 요청(만든 순서). `head_profile`이 주어지면 그 헤드가 만든 것만."""
        with self._locked():
            return [r.item() for r in list(self._items.values())
                    if r.topic_id == topic_id and self._waiting(r) and (head_profile is None or r.profile == head_profile)]

    def get(self, request_id: str) -> SecureRequest | None:
        """대기 중이고 만료 전이며 권한이 살아 있는 요청."""
        with self._locked():
            return self._pending(request_id)

    def picture_keys(self, request: SecureRequest) -> list[dict] | None:
        """그림 숫자판의 공개 키(발급 때 고정한 그대로). 대기 중이 아니면 None."""
        with self._locked():
            if self._pending(request.id) is not request or request.mode != "picture" or not request.keys:
                return None
            return [dict(key) for key in request.keys]

    # -- 입력·취소 ---------------------------------------------------------------------------------------------------
    def screen_live(self, request: SecureRequest) -> bool:
        """중계기의 전송 직전 확인. 이 콜백에서 중계기 자신을 닫지는 않는다."""
        with self._lock:
            return (self._items.get(request.id) is request and request.state == WAITING
                    and (not request.wheeling or request.scroll.connection is not None)
                    and self._live(request) and request.timeout_state(self._clock()) is None)

    def close_stream(self, request: SecureRequest, connection: threading.Event) -> bool:
        """취소된 조회 스레드가 늦게 시작하거나 끝나도 연결을 되살리지 않는다."""
        with self._lock:
            connection.set()
            if request.stream_connection is not connection:
                return False
            request.stream_connection = None
            request.scroll.clear()
            return True

    def screen_action(self, request: SecureRequest, body: dict | None, *, control: str | None = None,
                      stream: bool = False, connection: threading.Event | None = None) -> dict | None:
        """화면 하나를 읽거나 조작한다. 진행 중에도 만료·취소·권한 회수는 즉시 반영한다."""
        from .secure_screen_protocol import ScreenStale, ScreenUnavailable, ScreenUnconfirmed

        wheel = body is not None and "scroll_id" in body
        sending = body is not None and ("frame_id" in body or wheel)
        with self._locked():
            if connection is not None and connection.is_set():
                raise ScreenStale
            if request.mode != "screen" or self._pending(request.id) is not request:
                return None
            started = self._clock()
            request.control.verify(control, first_get=body is None, now=started)
            screen = request.focus
            if request.screen_busy:
                if wheel:
                    raise ScreenStale
                return None
            if wheel:
                request.scroll.consume(body)
                request.wheeling = True
                request.control.screen_received({})
            elif body is not None:
                request.control.require_screen("frame_id" if sending else "confirmation_id")
                request.scroll.clear()
            elif stream and connection is not None:
                if request.stream_connection is not connection:
                    request.scroll.clear()
                    request.stream_connection = connection
            else:
                request.scroll.clear()
            previous = request.control.renew(started)
            request.screen_busy = True
            sent = request.screen_sent
            if sending:
                request.screen_sent = True  # 처리 도중 닫히면 미입력을 보증할 수 없다.
        try:
            if body is None:
                capture = getattr(screen, "stream_capture", screen.capture) if stream else screen.capture
                result = capture()
            else:
                if wheel:
                    screen.wheel(body)
                else:
                    screen.apply(body)
                result = {"applied": True}
        except ScreenStale as error:
            with self._locked():
                if body is not None and request.state == WAITING:
                    request.screen_sent = sent
                    request.control.renew(previous)
                if self._pending(request.id) is not request:
                    return None
                request.screen_busy = False
                request.wheeling = False
                request.scroll.clear()
                if body is None:
                    request.control.screen_received({})
                    if isinstance(error, ScreenUnavailable):
                        return {"state": WAITING}
            raise
        except Exception:
            with self._locked():
                if self._pending(request.id) is request:
                    self._close(request, FAILED)
            if sending:
                raise ScreenUnconfirmed from None
            return None
        with self._locked():
            if self._pending(request.id) is not request:
                if sending:
                    raise ScreenUnconfirmed
                return None
            request.screen_busy = False
            request.wheeling = False
            if body is None:
                if connection is not None and connection is not request.stream_connection:
                    request.control.screen_received({})
                    raise ScreenStale
                if result is None:
                    # 캡처 중 휠이 끼어들어 이번 화면은 발급하지 않았다. 입력 권한 없이 연결만 유지한다.
                    result = {"state": WAITING}
                request.control.screen_received(result)
                if stream and result.get("frame_id") and "state" not in result:
                    grant = request.scroll.frame(connection, getattr(screen, "wheel_target", None))
                    result = {**result, **grant}
                else:
                    request.scroll.clear()
            return result

    # -- 연속 전송(계약 6절 **화면 연속 전송**) ----------------------------------------------------------------------
    def stream_check(self, request: SecureRequest, connection: threading.Event, *, control: str | None) -> bool:
        """연속 전송 중 주기 확인. 같은 기기의 연결이 살아 있으면 제어권을 갱신한다. 권한을 잃었으면 False."""
        with self._locked():
            if (connection.is_set() or request.stream_connection is not connection or request.mode != "screen"
                    or self._pending(request.id) is not request):
                return False
            now = self._clock()
            request.control.verify(control, first_get=False, now=now)
            request.control.renew(now)
            return True

    def stream_refresh(self, request: SecureRequest, connection: threading.Event, *,
                       control: str | None) -> dict | None:
        """움직임이 멈춘 뒤의 입력 가능 화면(또는 상태). 휠을 막지 않도록 화면 처리 중 표시(`screen_busy`)를 쓰지 않는다.
        입력 처리 중이거나 캡처 중 휠이 소비됐으면 None(이번에는 발급하지 않음). 권한을 잃었으면 ScreenStale."""
        from .secure_screen_protocol import ScreenStale, ScreenUnavailable

        with self._locked():
            if (connection.is_set() or request.stream_connection is not connection or request.mode != "screen"
                    or self._pending(request.id) is not request):
                raise ScreenStale
            request.control.verify(control, first_get=False, now=self._clock())
            if request.screen_busy:
                return None
            seq = request.scroll.snapshot(connection)
            screen = request.focus
        try:
            result = screen.stream_capture()
        except ScreenStale as error:
            with self._locked():
                if self._pending(request.id) is request:
                    request.scroll.clear()
                    request.control.screen_received({})
                    if isinstance(error, ScreenUnavailable):
                        return {"state": WAITING}
            raise
        except Exception:
            with self._locked():
                if self._pending(request.id) is request and not request.screen_busy:
                    self._close(request, FAILED)
            raise ScreenStale from None
        with self._locked():
            if self._pending(request.id) is not request or request.stream_connection is not connection:
                raise ScreenStale
            if result is None or request.screen_busy or request.scroll.snapshot(connection) != seq:
                return None
            request.control.renew(self._clock())
            request.control.screen_received(result)
            if result.get("frame_id") and "state" not in result:
                result = {**result, **request.scroll.frame(connection, getattr(screen, "wheel_target", None))}
            else:
                request.scroll.clear()
            return result

    def stream_scroll(self, request: SecureRequest, connection: threading.Event) -> str | None:
        """표시 전용 그림에 붙일 연속 스크롤 증명 id(이 연결의 것만)."""
        with self._lock:
            if request.stream_connection is not connection:
                return None
            return request.scroll.ident(connection)

    def drop_scroll(self, request: SecureRequest, connection: threading.Event) -> None:
        """전송한 휠의 처리를 확인하지 못했다. 이 연결의 증명을 폐기한다(이후 같은 scroll_id는 409)."""
        with self._lock:
            request.scroll.clear(connection)

    def claim(self, request_id: str, *, control: str | None = None) -> SecureRequest | None:
        """입력을 시작한다(한 번만). 대기 중이 아니거나 만료됐으면 None."""
        with self._locked():
            request = self._pending(request_id)
            if request is None:
                return None
            if request.mode == "screen":
                request.control.verify(control, first_get=False, now=self._clock())
            if request.screen_busy:
                return None
            if request.mode == "screen":
                request.control.require_screen("frame_id")
                # 화면은 최초 연결 시한과 무관하게 완료를 선점한 시점부터 처리 유예 시간을 센다.
                request.expires = self._clock()
            request.state = BUSY
            return request

    def can_send(self, request: SecureRequest) -> bool:
        """브라우저가 실제로 쓰기 직전에도 선점·권한과 대기 기한을 확인한다."""
        with self._lock:
            return (self._items.get(request.id) is request and request.state == BUSY
                    and self._clock() < request.expires + FINISH_GRACE_SECONDS and self._live(request))

    def finish(self, request: SecureRequest, state: str, length: int | None = None) -> str:
        """먼저 닫힌 결과가 우선이다. 늦은 성공이 도구와 앱의 결과를 갈라놓지 않는다."""
        if state not in (ENTERED, FAILED, UNCONFIRMED, DONE):
            raise ValueError("state")
        if (state == DONE) != (request.mode in DONE_MODES) and state in (ENTERED, DONE):
            raise ValueError("state")
        with self._locked():
            if request.state == BUSY:
                request.length = length if state == ENTERED else None
                self._close(request, state)
        return request.state

    def cancel(self, request_id: str) -> bool:
        with self._locked():
            request = self._pending(request_id)
            if request is None:
                return False
            self._close(request, CANCELLED)
            return True

    def abandon(self, request: SecureRequest) -> dict[str, Any]:
        """도구의 대기가 중단됐다. 사용자 취소와 구별하고, 제출·종료와 한 잠금에서 대조한다."""
        with self._locked():
            if request.state == WAITING:
                self._close(request, FAILED)
            elif request.state == BUSY:
                self._close(request, UNCONFIRMED)
        return request.result()

    # -- 도구 대기 ---------------------------------------------------------------------------------------------------
    def wait(self, request: SecureRequest) -> dict[str, Any]:
        """끝날 때까지(최대 만료까지, 입력 중이면 조금 더) 기다려 `{"status", "length"?}`를 돌려준다. 값은 없다.
        대기 카드는 약 1초마다 페이지 변화를 확인해 변화가 있으면 `done`으로 닫는다."""
        while True:
            if request.done.wait(self.poll_seconds):
                return request.result()
            watch = None
            with self._locked():
                if request.state == WAITING:
                    if self._waiting(request):
                        watch = request.watch
                elif request.state == BUSY and self._clock() >= request.expires + FINISH_GRACE_SECONDS:
                    self._close(request, UNCONFIRMED)
            if watch is not None and request.mode == "wait":
                try:
                    moved = self._changed(watch) is True
                except Exception:  # noqa: BLE001 - 확인 실패는 변화가 아니다(계속 기다린다)
                    moved = False
                if moved:
                    with self._locked():
                        if request.state == WAITING and self._waiting(request):
                            self._close(request, DONE)
            if request.done.is_set():
                return request.result()

    # -- 인증 화면과 저장 사진의 분리(설계 4.6) -------------------------------------------------------------------------
    def desktop_ticket(self) -> int | None:
        """전체 화면은 어느 주제에서든 카드가 발급되면 그 전에 시작한 촬영도 버린다."""
        with self._lock:
            return None if self._items or self._closing else self._generation

    def preview_allowed(self, document: Any) -> bool:
        if not isinstance(document, tuple) or len(document) not in (2, 3):
            return False
        key = browser_key(document[0])
        target = document[1]
        with self._lock:
            return (key is not None and isinstance(target, str) and bool(target)
                    and (key, target) not in self._direct_targets
                    and not any(r.mode == "screen" for r in self._items.values()))

    def manual_touched(self, target: tuple[str, str], active: bool) -> None:
        """사용자가 그 `(cdp_url, target_id)`를 조작하기 시작했거나(참) 끝냈다(거짓). 조작마다 한 번씩 짝을 맞춰 부른다."""
        key = browser_key(target[0])
        if key is not None:
            self._touch((key, target[1]), active)

    def _touch(self, target: tuple[str, str], active: bool) -> None:
        # 미리보기 잠금이나 `_lock` 안에서도 불리므로 전용 잠금만 쓰고, 그 안에서 다른 잠금을 잡지 않는다.
        with self._touch_lock:
            count, ended = self._touches.get(target, (0, 0.0))
            self._touches[target] = ((count + 1, ended) if active
                                     else (max(count - 1, 0), max(ended, self._clock())))

    def result_allowed(self, ticket: int | None, document: Any, opened_at: float | None) -> bool:
        """사용자가 부탁한 결과 사진을 남겨도 되는 문서인가. `opened_at`은 그 문서가 열린 시각(초)이다.
        저장 직전·직후의 확인은 None을 준다: 촬영 뒤에 시작한 조작 때문에 정상 사진을 버리지 않도록 카드 조건만 본다."""
        doc = _document(document)
        with self._locked():
            self._prune()
            if (type(ticket) is not int or doc is None or self._items or self._generation != ticket
                    or doc[0] not in self._started or doc in self._card_marks):
                return False
        if opened_at is None:
            return True
        with self._touch_lock:
            count, ended = self._touches.get(doc[:2], (0, 0.0))
        return not count and opened_at > max(self._created, ended)

    async def screen_ticket(self, cdp_url: str) -> int | None:
        """사진을 찍기 전에 부른다. 대기 중인 카드가 있거나 그 CDP 주소의 시작 표식을 아직 만들지 못했으면 None.
        처음 다루는 주소면 열린 문서 목록을 읽어 모두 표식으로 넣는다(읽지 못하면 읽을 때까지 None)."""
        key = browser_key(cdp_url)
        if key is None:
            return None
        with self._locked():
            self._prune()
            if self._items:
                return None
            if key in self._started:
                return self._generation
        try:
            opened = await self._open_documents(cdp_url)
        except Exception:  # noqa: BLE001
            opened = None
        documents = None
        if isinstance(opened, (set, frozenset)):
            documents = {(key, *pair) for pair in opened
                         if isinstance(pair, tuple) and len(pair) == 2 and all(isinstance(p, str) and p for p in pair)}
            if len(documents) != len(opened):
                documents = None  # 모양이 다른 항목이 하나라도 있으면 읽지 못한 것으로 본다
        with self._locked():
            if documents is not None:
                if key not in self._started:
                    # 재시작 전에 어느 문서에 카드가 떴는지 모르므로 처음 볼 때 열린 문서를 모두 보호한다.
                    self._marks |= documents
                    self._started.add(key)
                # 닫히거나 이동한 문서의 표식도 지우지 않는다. loaderId는 문서마다 새로 생기므로 이동한 탭의 새 문서는 표식에
                # 걸리지 않고(해제는 그대로 일어난다), 이동 직전에 찍기 시작한 옛 문서의 사진은 다른 경로의 목록 갱신과 겹쳐도
                # 계속 막힌다. 표식은 카드 수와 시작 때 열린 문서 수만큼만 쌓이고 메모리에만 있다.
            self._prune()
            if key not in self._started or self._items:
                return None
            return self._generation

    def screen_allowed(self, ticket: int | None, document: Any) -> bool:
        """저장 직전에 부른다. 대기 중인 카드가 없고, 발급 세대가 ticket과 같고, 찍힌 문서가 표식에 없을 때만 참."""
        doc = _document(document)
        with self._locked():
            self._prune()
            return (type(ticket) is int and doc is not None and not self._items and self._generation == ticket
                    and doc[0] in self._started and doc not in self._marks and doc[:2] not in self._direct_targets)

    # -- 내부 --------------------------------------------------------------------------------------------------------
    def _pending(self, request_id: str) -> SecureRequest | None:
        request = self._items.get(request_id) if isinstance(request_id, str) else None
        return request if request is not None and self._waiting(request) else None

    def _waiting(self, request: SecureRequest) -> bool:
        if request.state != WAITING:
            return False
        # 화면 권한 확인에는 DB 조회가 포함되므로 그 사이 지난 시간까지 반영한다.
        if timeout := request.timeout_state(self._clock()):
            self._close(request, timeout)
            return False
        if self._live(request):
            if request.control is not None and (timeout := request.timeout_state(self._clock())):
                self._close(request, timeout)
                return False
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
        """카드를 닫는 유일한 곳. 고정한 대상·그림 키를 버린다. 보호 표식은 지우지 않는다."""
        if request.mode == "screen":
            # 연결 표식은 스트림 정리 콜백이 회수해야 해당 캡처도 종료한다.
            request.scroll.clear()
            if request.screen_sent and state != DONE:
                state = UNCONFIRMED
            self._closing.append((request, request.focus))
            request.control = None
            if request.touched is not None:
                self._touch(request.touched, False)
                request.touched = None
        request.state = state
        request.focus = None
        request.watch = None
        request.keys = None
        self._items.pop(request.id, None)
        if request.mode != "screen":
            request.done.set()

    def _prune(self) -> None:
        now = self._clock()
        for request in list(self._items.values()):
            if request.state == WAITING and (timeout := request.timeout_state(now)):
                self._close(request, timeout)
