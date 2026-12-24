"""헤드 브라우저 미리보기: 밀려나지 않은 헤드 전달이면(상태 무관, `queued` 제외) 헤드를, 그 전달의 위임을 받은
직원 전달이 수행 중이면(우선) 그 직원을 고르고, 고른 전달이 브라우저 도구를 시작한 적이 있을 때만 그 화면을 요청마다
읽는다(판정은 `head.mem.preview_browser_used`). 시작한 적이 없으면 다른 후보로 대체하지 않고 화면이 없다.
뒤의 헤드 전달이나 그 전달이 맡긴 직원이 브라우저를 시작하면 밀려난다(`head.mem.preview_superseded`). 사용자가 조작 중인
화면에는 권한을 돌려준 뒤 적용한다.

화면은 그 프로필의 Hermes 브라우저 설정이 가리키는 CDP 주소에서 읽고(`browser_cdp`), 메모리에서만 다룬다.
(주제, 전달)마다 마지막으로 내준 화면 한 장의 `frame_id`와 그 화면을 찍은 대상 페이지를 메모리에 두고, 그 화면을 누르는 요청(73차
화면 직접 누르기·숫자 키패드)은 그 화면이 30초 안의 마지막 화면이고 같은 주인이 여전히 화면 주인이며 대상 페이지가 남아 있을
때만 받는다.
확대 화면 입력은 문서와 초점도 대조하고 화면을 한 번만 쓴다. 좌표와 입력은 DB·디스크·로그에 쓰지 않는다.

연속 전송(`records`)은 움직이는 동안 스크린캐스트 그림을 입력 불가 `display` 레코드로 바로 보내고, 움직임이 멈추면 단건 캡처
한 장을 기존과 같은 검사로 `verified`(입력 가능, `frame_id`) 레코드로 발급한다. AI 포인터는 사용자 제어가 없을 때만 싣는다.

사용자가 탭을 만지는 구간은 `touched(대상, 참/거짓)`로 알린다. 조작 권한은 가져온 때부터 끝날 때까지, 권한 없는 누르기·입력은
전송하는 동안이다. 참과 거짓은 늘 짝이 맞는다.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import logging
import secrets
import time
from collections.abc import AsyncIterator
from contextlib import AsyncExitStack, contextmanager
from dataclasses import dataclass, field, replace
from threading import Lock, Timer
from typing import BinaryIO, Callable, Literal

from . import browser_activity, browser_cdp
from .browser_cast import CastClosed, CastFrame
from .browser_control import BrowserControl, ScrollGrant, take_browser
from .browser_stream import Record
from .secure_screen_protocol import ScreenStale
from .types import DELEGATION_OPEN

log = logging.getLogger(__name__)

_EMPTY = {"frame": None}
FRAME_TTL = 30.0
_CHECK = 1.0              # 연속 전송 중 권한·주인을 다시 확인하는 간격
_REFRESH = 20.0           # 멈춘 화면도 `FRAME_TTL`이 지나기 전에 입력 가능 화면을 새로 발급한다
_EMPTY_RETRY = 0.5        # 화면이 없을 때 다시 확인하는 간격
_SKEW_LIMIT = 1.0         # 포인터 이벤트의 시계 어긋남 상한(초)
_SKEW_MARGIN = 0.002      # `performance` 시각의 정밀도 낮춤·반올림 여유(초)


class PreviewStale(Exception):
    """화면의 유효성 또는 입력 결과를 확인할 수 없다. 자동으로 다시 보내지 않는다."""


class KeypadNotFound(Exception):
    """입력할 숫자 버튼을 숫자마다 정확히 하나씩 찾지 못했다(아무것도 누르지 않았다)."""


@dataclass(frozen=True)
class _Shot:
    frame_id: str
    owner: tuple[str, str, str]
    cdp_url: str
    target_id: str
    ws_url: str
    width: int
    height: int
    at: float
    loader_id: str = ""
    focus: tuple | None = field(default=None, repr=False)
    image_digest: bytes = field(default=b"", repr=False)

    @property
    def target(self) -> tuple[str, str, str]:
        return self.cdp_url, self.target_id, self.ws_url


@dataclass
class _Manual:
    key: tuple[str, str]
    owner: tuple[str, str, str]
    target: tuple[str, str, str]
    proof: BrowserControl
    stream: BinaryIO
    timer: Timer | None = None
    scroll: ScrollGrant = field(default_factory=ScrollGrant)


@dataclass
class _Pointer:
    """연속 전송 하나의 AI 포인터 수집 상태. 좌표는 여기에 두지 않는다."""

    owner: tuple[str, str, str] | None = None
    session: str | None = None
    epoch: int = -1
    failed: bool = False

    @property
    def watching(self) -> bool:
        return self.epoch >= 0


class BrowserPreview:
    def __init__(self, clock: Callable[[], float] = time.monotonic, *,
                 blocked: Callable[[str, str], bool] = lambda profile, topic: False,
                 allowed: Callable[[tuple[str, str]], bool] = lambda target: True,
                 touched: Callable[[tuple[str, str], bool], None] = lambda target, active: None):
        self._blocked = blocked
        self._touched = touched
        self._allowed = allowed
        self._capturing = asyncio.Lock()
        self._pressing = asyncio.Lock()
        self._clock = clock
        self._document_key = secrets.token_bytes(32)
        self._lock = Lock()  # 도구 스레드가 인계할 때 촬영 중인 화면과 이전 권한을 함께 회수한다.
        self._pending: Literal["capture", "scroll", "retry"] | None = None
        self._shots: dict[tuple[str, str], _Shot] = {}
        # 여러 주제가 같은 브라우저를 볼 수 있으므로 수동 조작 중인 화면은 다른 경로로도 내주지 않는다.
        self._manual: _Manual | None = None
        self._streams: dict[tuple[str, str], browser_cdp.PreviewStream] = {}
        # 권한을 가져오거나 돌려주거나 회수할 때마다 올린다. 이전 세대의 포인터 이벤트는 버린다.
        self._pointer_epoch = 0

    def _release(self) -> None:
        manual, self._manual = self._manual, None
        self._pending = None
        self._shots.clear()
        self._pointer_epoch += 1
        if manual:
            manual.scroll.clear()
            if manual.timer:
                manual.timer.cancel()
                manual.timer = None
            self._touch(manual.target, False)
            manual.stream.close()

    def _touch(self, target: tuple[str, str, str], active: bool) -> None:
        """시작을 알리지 못하면 조작하지 않는다. 종료를 알리지 못해도 권한 회수는 계속한다."""
        try:
            self._touched(target[:2], active)
        except Exception as exc:  # noqa: BLE001 - 원인 문구(주소가 섞일 수 있음)는 남기지 않는다
            if active:
                raise PreviewStale from None
            log.warning("화면 조작 종료를 기록하지 못했습니다: %s", type(exc).__name__)

    def close_stream(self, stream: browser_cdp.PreviewStream) -> None:
        with self._lock:
            if self._manual:
                self._manual.scroll.clear(stream)
            for key, current in list(self._streams.items()):
                if current is stream:
                    del self._streams[key]

    def _scroll_broken(self, key: tuple[str, str], stream: browser_cdp.PreviewStream) -> None:
        """전송한 휠의 처리를 확인하지 못했다. 그 증명은 폐기하고(이후 같은 scroll_id는 409) 다시 보내지 않는다."""
        with self._lock:
            if self._manual:
                self._manual.scroll.clear(stream)
            shot = self._shots.get(key)
            if shot and shot.frame_id:
                self._shots[key] = replace(shot, frame_id="")

    def _schedule(self, manual: _Manual) -> None:
        def check():
            with self._lock:
                if self._manual is manual:
                    self._schedule(manual)

        remaining = manual.proof.remaining(self._clock())
        if remaining <= 0:
            self._release()
            return
        manual.timer = Timer(remaining, check)
        manual.timer.daemon = True
        try:
            manual.timer.start()
        except RuntimeError:
            self._release()
            raise PreviewStale from None

    def _access(self, key: tuple[str, str], control: str | None) -> _Manual | None:
        manual = self._manual
        now = self._clock()
        if manual and manual.proof.expired(now):
            self._release()
            manual = None
        if manual is None:
            if control is not None:
                raise PreviewStale
            return None
        if manual.key != key:
            raise PreviewStale
        try:
            manual.proof.verify(control, first_get=False, now=now)
        except ScreenStale:
            raise PreviewStale from None
        return manual

    def control(self, head, topic_id: str, delivery_id: str, body: dict, *, control: str | None) -> dict:
        if self._pressing.locked():
            raise PreviewStale
        return self._control(head, topic_id, delivery_id, body, control=control)

    async def control_async(self, head, topic_id: str, delivery_id: str, body: dict, *, control: str | None) -> dict:
        """입력 종료 뒤에 반환한다. 가져올 때만 잠금을 먼저 잡고 원래 문서를 활성화한다."""
        async with self._pressing:
            key = (topic_id, delivery_id)
            if body["action"] == "release":
                # 연결별 입력 잠금을 잡고 반환한다. 잠금을 기다리던 휠은 반환 뒤 권한 확인에서 전송 없이 거절된다.
                with self._lock:
                    manual = self._manual
                    streams = {s for s in (self._streams.get(key), manual and manual.scroll.connection) if s}
                async with AsyncExitStack() as locks:
                    for stream in streams:
                        await locks.enter_async_context(stream.lock)
                    # 이미 쓴 휠이 페이지에 도착한 뒤에 반환한다(반환 뒤에 늦은 스크롤이 일어나지 않게). 처리 응답이
                    # 제한 시간 안에 오지 않으면 입력 연결을 닫는다.
                    for stream in streams:
                        await stream.settle()
                    result = self._control(head, topic_id, delivery_id, body, control=control)
                return result
            result = self._control(head, topic_id, delivery_id, body, control=control)
            # 사용자가 가져오면 AI 포인터 수집을 바로 멈춘다.
            with self._lock:
                streams = list(self._streams.values())
            for stream in streams:
                await stream.unwatch()
            with self._lock:
                manual = self._access(key, control)
                shot = self._shots.get(key)
            try:
                if (not shot or not shot.loader_id
                        or not await browser_cdp.activate_view(*shot.target, shot.loader_id)):
                    raise PreviewStale
                self._current(head, topic_id, delivery_id, body["frame_id"], control=control)
            except BaseException:
                with self._lock:
                    if self._manual is manual:
                        self._release()
                raise
            return result

    def _control(self, head, topic_id: str, delivery_id: str, body: dict, *, control: str | None) -> dict:
        key = (topic_id, delivery_id)
        if body["action"] == "release":
            with self._lock:
                if not self._access(key, control):
                    raise PreviewStale
                self._release()
            return {"owner": "ai"}
        shot = self._current(head, topic_id, delivery_id, body["frame_id"])
        with self._lock:
            if self._shots.get(key) is not shot or self._manual:
                raise PreviewStale
            proof = BrowserControl()
            try:
                proof.verify(control, first_get=True, now=self._clock())
                stream = take_browser(shot.owner[0])
            except ScreenStale:
                raise PreviewStale from None
            self._pending = None
            self._shots = {key: shot}
            self._pointer_epoch += 1
            self._manual = _Manual(key, shot.owner, shot.target, proof, stream)
            try:
                self._touch(shot.target, True)
            except BaseException:
                self._release()
                raise
            self._schedule(self._manual)
            if self._manual is None:
                raise PreviewStale
        return {"owner": "user"}

    def revoke(self, profile: str, topic: str) -> None:
        """다른 주제나 프로필도 같은 브라우저를 쓸 수 있어 인계 시 모든 기존 권한을 회수한다."""
        with self._lock:
            # 이미 전송 중인 조작(처리 응답을 기다리는 휠 포함)은 회수할 수 없으므로 제어권을 넘기지 않는다.
            if self._pressing.locked() or any(s.wheels.pending for s in self._streams.values()):
                self._pending = None
                self._shots.clear()
                if self._manual:
                    self._manual.scroll.clear()
                raise PermissionError
            self._release()

    def _owner(self, head, topic_id: str, delivery_id: str) -> tuple[str, str, str] | None:
        """화면의 주인 `(프로필, 주제, 전달)`. 선택 규칙(`_candidate`)이 고른 주인의 전달이 브라우저 도구를 시작한 적이
        있을 때만 그 주인이고, 아니면 없음이다. 다른 후보(이전 직원·헤드)로 넘어가지 않는다."""
        owner = self._candidate(head, topic_id, delivery_id)
        if owner is None:
            return None
        profile, owner_topic, owner_delivery = owner
        if not head.mem.preview_browser_used(owner_topic, owner_delivery, profile):
            # 주인이 없을 때처럼 이 (주제, 전달)에 발급한 화면도 지워 그 `frame_id`의 조작을 받지 않는다.
            self._shots.pop((topic_id, delivery_id), None)
            return None
        return owner

    def _candidate(self, head, topic_id: str, delivery_id: str) -> tuple[str, str, str] | None:
        """선택 규칙의 주인. 밀려난 전달이면 없음. 위임받은 직원 전달이 수행 중이면 가장 최근 위임의 것을, 아니면 그 전달이
        주제의 헤드 전달(`queued` 제외)일 때 헤드. 브라우저 사용 여부는 `_owner`가 본다."""
        profile = head.scope.head()
        # 인증 중에는 위임 화면으로도 대체하지 않는다. 캡처 후와 입력 직전에도 검사한다.
        if not profile or self._blocked(profile, topic_id):
            self._shots.pop((topic_id, delivery_id), None)
            return None
        held = self._manual is not None and self._manual.key == (topic_id, delivery_id)
        if not held and head.mem.preview_superseded(topic_id, delivery_id, profile):
            return None
        delegations = [d for kind, d in head.mem.delegations_linked(delivery_id)
                       if kind == "sent" and d.origin_delivery_id == delivery_id and d.origin_topic_id == topic_id
                       and d.head_profile == profile and d.state in DELEGATION_OPEN]
        for d in reversed(delegations):
            if head.mem.preview_running(d.target_topic_id, d.target_delivery_id, d.target_profile):
                # 현재 직원이 인증 중이면 다른 직원이나 헤드의 공유 화면으로 대체하지 않는다.
                if self._blocked(d.target_profile, d.target_topic_id):
                    self._shots.pop((topic_id, delivery_id), None)
                    return None
                return d.target_profile, d.target_topic_id, d.target_delivery_id
        # 헤드 화면은 상태와 관계없이 고른다(74차: 답을 기다리는 동안에도 누른다).
        if head.mem.preview_head_turn(topic_id, delivery_id, profile):
            return profile, topic_id, delivery_id
        return None

    def _prune(self) -> None:
        now = self._clock()
        for key, shot in list(self._shots.items()):
            if now - shot.at > FRAME_TTL:
                del self._shots[key]

    async def read(self, head, topic_id: str, delivery_id: str, *, control: str | None = None) -> dict:
        """JSON 단건 조회. 그림은 Base64다."""
        while True:
            result = await self._read(head, topic_id, delivery_id, control)
            if result is not None:
                header, jpeg, _ = result
                if jpeg is None:
                    return header
                return {"frame": base64.b64encode(jpeg).decode("ascii"), **header}

    async def _read(self, head, topic_id, delivery_id, control, stream: browser_cdp.PreviewStream | None = None,
                    *, wait: bool = False):
        """화면 한 장을 확인하고 (응답 머리, JPEG, 주인)을 돌려준다. 화면이 없으면 JPEG·주인이 None.
        연속 전송에서 입력·휠·탭 알림과 겹쳐 이번에는 발급하지 않을 때는 None(다음 정지 때 다시)."""
        key = (topic_id, delivery_id)
        busy = self._capturing.locked() or self._pressing.locked()
        # 폴링이 겹치면 대기열에 쌓지 않고 다음 요청에서 다시 읽는다.
        if stream is None and busy:
            with self._lock:
                self._access(key, control)
            return dict(_EMPTY), None, None
        if stream is not None and not wait and (busy or stream.wheels.pending):
            return None
        async with self._capturing:
            if stream is not None and self._pressing.locked():
                async with self._pressing:
                    pass  # 입력 직후의 화면을 읽되 촬영 중에는 다음 입력을 막지 않는다.
            with self._lock:
                manual = self._access(key, control)
                self._prune()
                owner = self._owner(head, topic_id, delivery_id)
                previous = self._shots.get(key)
                if manual and (stream is None or manual.owner != owner):
                    manual.scroll.clear()
                    self._shots.pop(key, None)
                    if manual.owner != owner:
                        raise PreviewStale
                if owner is None:
                    self._shots.pop(key, None)
                    return dict(_EMPTY), None, None
                self._pending = "capture"
            try:
                target = manual.target if manual else None
                if stream is None:
                    view = await browser_cdp.capture_profile_view(owner[0])
                else:
                    if not manual and previous and previous.owner == owner:
                        target = previous.target
                    try:
                        view = await stream.verified(owner[0], target=target)
                    except browser_cdp.Unsettled:
                        return None
                # 인계가 끝난 뒤에도 인증 탭에 남은 화면을 일반 기록으로 보내지 않는다.
                allowed = bool(view and view.jpeg and self._allowed((view.cdp_url, view.target_id)))
                with self._lock:
                    if self._access(key, control) is not manual:
                        raise PreviewStale
                    if self._pending in ("retry", "scroll") and stream is not None:
                        return None
                    if target and view and target != (view.cdp_url, view.target_id, view.ws_url):
                        self._shots.pop(key, None)
                        raise PreviewStale
                    if (self._pending not in ("capture", "scroll") or not view or not allowed
                            or self._owner(head, topic_id, delivery_id) != owner):
                        if manual:
                            manual.scroll.clear()
                        self._shots.pop(key, None)
                        return dict(_EMPTY), None, None
                    digest = hashlib.sha256(view.jpeg).digest() if stream is not None else b""
                    shot = _Shot("", owner, view.cdp_url, view.target_id, view.ws_url, view.width, view.height,
                                 self._clock(), view.loader_id, view.focus, digest)
                    if (stream is not None and previous and previous.frame_id and self._shots.get(key) is previous
                            and shot.at - previous.at <= FRAME_TTL
                            and shot == replace(previous, frame_id="", at=shot.at)):
                        frame_id = previous.frame_id
                    else:
                        # 창에서 대기하던 키가 다음 탭에 넘어가지 않도록 문서별 불투명 표식을 붙인다.
                        identity = repr((key, owner, shot.target, shot.loader_id)).encode()
                        document = hmac.digest(self._document_key, identity, "sha256")[:16].hex()
                        frame_id = f"frm_{document}." + secrets.token_urlsafe(16)
                    scroll = {}
                    if manual:
                        manual.proof.renew(self._clock())
                        binding = None
                        if stream is not None and shot.loader_id and view.scroll_target:
                            binding = shot.target, shot.loader_id, view.scroll_target, shot.width, shot.height
                        scroll = manual.scroll.frame(stream, binding)
                        if scroll:
                            # 모든 휠의 처리 응답 뒤에 찍은 그림이므로 마지막으로 보낸 순번이 반영돼 있다.
                            stream.wheels.reset(scroll["scroll_seq"])
                    if self._pending != "scroll":
                        self._shots[key] = replace(shot, frame_id=frame_id)
            except BaseException:
                with self._lock:
                    # 권한 가져오기 직전에 일반 수신을 끝내도 마지막으로 받은 화면은 유효하다.
                    if manual and self._manual is manual:
                        manual.scroll.clear()
                        self._shots.pop(key, None)
                raise
            finally:
                with self._lock:
                    self._pending = None
        header = {"profile": owner[0], "frame_id": frame_id, "width": view.width, "height": view.height, **scroll}
        if view.origin:
            header["origin"] = view.origin
        return header, view.jpeg, owner

    # -- 연속 전송 -----------------------------------------------------------------------------------------------
    async def records(self, head, topic_id: str, delivery_id: str, *, control: str | None,
                      stream: browser_cdp.PreviewStream) -> AsyncIterator[Record]:
        """연속 전송 레코드 공급자. 첫 레코드는 단건 조회와 같은 검사를 거친 `verified` 또는 화면 없음이고, 그 전의 권한 오류는
        응답 전에 올라온다. 이후 움직임은 `display`, 멈추면 `verified`, 사용자 제어가 없으면 AI 포인터를 보낸다."""
        key = (topic_id, delivery_id)
        with self._lock:
            manual = self._access(key, control)
            self._streams[key] = stream
        stream.wheels.on_break = lambda: self._scroll_broken(key, stream)
        pointer = _Pointer()
        try:
            async for record in self._feed(head, key, control, stream, manual, pointer):
                yield record
        finally:
            with self._lock:
                if self._streams.get(key) is stream:
                    del self._streams[key]
                if self._manual:
                    self._manual.scroll.clear(stream)
            if pointer.watching:
                await asyncio.shield(stream.unwatch())

    async def _issue(self, head, key, control, stream, *, wait: bool = False):
        """입력 가능 화면 한 장(`verified`) 또는 화면 없음 레코드와 그 주인. 이번에 발급하지 않으면 None."""
        result = await self._read(head, *key, control, stream, wait=wait)
        if result is None:
            return None
        header, jpeg, owner = result
        if jpeg is None:
            return Record("state", dict(_EMPTY)), None
        return Record("verified", header, jpeg, "jpeg"), owner

    def _recheck(self, head, key, control, manual: _Manual | None) -> tuple[str, str, str] | None:
        """연속 전송 중 주기적으로 기존 권한·주인 검사를 다시 한다. 권한을 잃거나 제어 중 주인이 바뀌면 PreviewStale."""
        with self._lock:
            if self._access(key, control) is not manual:
                raise PreviewStale
            owner = self._owner(head, *key)
            if manual:
                if manual.owner != owner:
                    manual.scroll.clear()
                    self._shots.pop(key, None)
                    raise PreviewStale
                manual.proof.renew(self._clock())
            if owner is None:
                self._shots.pop(key, None)
            return owner

    def _showable(self, owner, stream: browser_cdp.PreviewStream, manual: _Manual | None,
                  head_profile: tuple[str | None, str]) -> bool:
        """표시 전용 그림마다 하는 가벼운 확인(제어권 동일·인증 중 아님·인증 탭 아님). 주인 판정(DB)은 주기 확인이 한다."""
        target = stream.target
        return (owner is not None and target is not None and self._manual is manual
                and not self._blocked(owner[0], owner[1])
                and not (head_profile[0] and self._blocked(*head_profile))
                and bool(self._allowed((target[0], target[1]))))

    def _session(self, head, owner) -> str | None:
        """화면 주인 (프로필, 주제)의 Hermes 세션. 구하지 못하면 None(포인터를 싣지 않는다)."""
        try:
            session = head.mem.hermes_session(owner[1], owner[0])
        except Exception:  # noqa: BLE001 - 세션을 모르면 포인터만 없다
            return None
        return session if isinstance(session, str) and session else None

    def _accept(self, owner: tuple[str, str, str], session: str, epoch: int):
        profile = owner[0]

        def accept(event) -> bool:
            # 사용자 제어·회수 뒤의 이벤트, 인증 중인 화면의 이벤트는 버린다.
            if self._manual is not None or self._pointer_epoch != epoch or self._blocked(profile, owner[1]):
                return False
            started = browser_activity.started(profile, session)
            now = time.time()
            return (started is not None and event.skew < _SKEW_LIMIT and event.created <= now
                    and event.created - event.skew - _SKEW_MARGIN >= started)

        return accept

    async def _feed(self, head, key, control, stream: browser_cdp.PreviewStream, manual: _Manual | None,
                    pointer: _Pointer) -> AsyncIterator[Record]:
        first = None
        deadline = time.monotonic() + 2.0
        while first is None and time.monotonic() < deadline:
            first = await self._issue(head, key, control, stream, wait=True)
            if first is None:
                await asyncio.sleep(0.05)
        record, owner = first if first is not None else (Record("state", dict(_EMPTY)), None)
        yield record
        live = record.kind == "verified"
        now = time.monotonic()
        checked = verified_at = now
        moved = 0.0                     # 마지막 움직임(새 그림·휠) 시각
        dirty = False                   # 마지막 입력 가능 화면 뒤에 움직임이 있었다
        after = stream.latest
        shown: bytes | None = None      # 마지막으로 보낸 표시 전용 그림
        wheels = stream.wheels.count
        size = (record.header.get("width", 0), record.header.get("height", 0)) if live else (0, 0)
        head_profile = (head.scope.head(), key[0])

        async def stop_pointer():
            if pointer.watching:
                pointer.epoch = -1
                await stream.unwatch()

        while True:
            if not live:
                await asyncio.sleep(_EMPTY_RETRY)
                issued = await self._issue(head, key, control, stream)
                if issued is None:
                    continue
                record, owner = issued
                if record.kind == "verified":
                    live, verified_at, dirty, after = True, time.monotonic(), False, stream.latest
                    size = (record.header["width"], record.header["height"])
                    checked = time.monotonic()
                yield record
                continue

            now = time.monotonic()
            if self._manual is not manual or now - checked >= _CHECK:
                current = self._recheck(head, key, control, manual)
                head_profile = (head.scope.head(), key[0])
                checked = now
                if current != owner:
                    await stop_pointer()
                    pointer.owner = pointer.session = None
                    if current is None or owner is None or current[0] != owner[0]:
                        await stream.reset()
                    owner, live = current, False
                    yield Record("state", dict(_EMPTY))
                    continue

            if stream.alerted:
                # 탭·문서 변경 알림: 표시를 멈추고 기존 전체 확인을 다시 통과해야 재개한다. 순번 증명도 폐기한다.
                stream.wheels.fail()
                await stop_pointer()
                issued = await self._issue(head, key, control, stream)
                if issued is None:
                    await asyncio.sleep(0.05)
                    continue
                record, owner = issued
                live = record.kind == "verified"
                if live:
                    verified_at, dirty, after = time.monotonic(), False, stream.latest
                    size = (record.header["width"], record.header["height"])
                yield record
                continue

            # AI 포인터: 사용자 제어가 없고 화면 주인의 세션을 알 때만 이 탭에 리스너를 둔다.
            if manual is None and pointer.owner != owner:
                await stop_pointer()
                pointer.owner, pointer.session, pointer.failed = owner, self._session(head, owner), False
            if (manual is None and self._manual is None and not pointer.watching and not pointer.failed
                    and pointer.session and stream.valid):
                epoch = self._pointer_epoch
                if await stream.watch(epoch, self._accept(owner, pointer.session, epoch)):
                    pointer.epoch = epoch
                else:
                    pointer.failed = True
            elif pointer.watching and (self._manual is not None or self._pointer_epoch != pointer.epoch):
                await stop_pointer()

            if stream.wheels.count != wheels:
                wheels, dirty = stream.wheels.count, True
            # 정지 판정: 새 그림이 `_STILL` 동안 없고 처리 응답을 기다리는 휠이 없다. 그 뒤에만 단건 캡처를 한다.
            now = time.monotonic()
            quiet = now - max(moved, stream.wheels.last)
            if stream.wheels.pending == 0 and quiet >= browser_cdp._STILL and (dirty or now - verified_at >= _REFRESH):
                await stream.delivered()   # 늦게 도착하는 휠보다 먼저 입력 가능 화면을 찍지 않는다
                issued = await self._issue(head, key, control, stream)
                if issued is None:
                    moved = time.monotonic()  # 입력·알림과 겹쳤다. 다음 정지 때 다시 찍는다.
                    continue
                record, owner = issued
                checked = time.monotonic()
                if record.kind == "verified":
                    verified_at, dirty = time.monotonic(), False
                    size = (record.header["width"], record.header["height"])
                else:
                    live = False
                    await stop_pointer()
                yield record
                continue
            if stream.wheels.pending:
                wait = 0.02
            elif dirty:
                wait = browser_cdp._STILL - quiet
            else:
                wait = _REFRESH - (now - verified_at)
            timeout = max(0.005, min(_CHECK - (now - checked), wait))
            try:
                events = await stream.next_events(after, timeout, pointer=pointer.watching)
            except CastClosed:
                await stop_pointer()
                await stream.close()
                live = False
                yield Record("state", dict(_EMPTY))
                continue
            for event in events:
                if isinstance(event, CastFrame):
                    after = event.seq
                    if event.image == shown:
                        continue  # 같은 그림은 움직임이 아니다(단건 캡처가 만든 합성 등)
                    shown, moved, dirty = event.image, time.monotonic(), True
                    if not stream.valid or not self._showable(owner, stream, manual, head_profile):
                        continue
                    header = {"profile": owner[0], "width": event.width or size[0],
                              "height": event.height or size[1]}
                    with self._lock:
                        # 앱이 보는 그림이 입력 가능 화면보다 새로우므로 이전 frame_id로는 누르거나 입력할 수 없다.
                        shot = self._shots.get(key)
                        if shot is not None and shot.frame_id:
                            self._shots[key] = replace(shot, frame_id="")
                        ident = manual.scroll.ident(stream) if manual is not None and self._manual is manual else None
                    if ident is not None:
                        header.update(scroll_id=ident, scroll_seq=stream.wheels.composed(event.stamp))
                    yield Record("display", header, event.image, "jpeg")
                elif pointer.watching and self._manual is None and self._pointer_epoch == pointer.epoch:
                    # 좌표는 보내는 즉시 버린다. 생성 시각·어긋남은 싣지 않는다.
                    yield Record("pointer", {"pointer": {"kind": event.kind, "x": event.x, "y": event.y}})

    def _current(self, head, topic_id: str, delivery_id: str, frame_id: str, *, consume: bool = False,
                 control: str | None = None) -> _Shot:
        key = (topic_id, delivery_id)
        with self._lock:
            manual = self._access(key, control)
            shot = self._shots.get(key)
            if (shot is None or not shot.frame_id or not isinstance(frame_id, str)
                    or not hmac.compare_digest(shot.frame_id.encode(), frame_id.encode("utf-8", "replace"))):
                raise PreviewStale()
        # 인증 저장소의 잠금을 기다리는 동안 revoke가 권한을 회수할 수 있다.
        allowed = self._allowed((shot.cdp_url, shot.target_id))
        with self._lock:
            if self._access(key, control) is not manual or self._shots.get(key) is not shot:
                raise PreviewStale()
            if consume:
                if manual:
                    manual.scroll.clear()
                del self._shots[key]
            if (not allowed or self._clock() - shot.at > FRAME_TTL
                    or self._owner(head, topic_id, delivery_id) != shot.owner):
                raise PreviewStale()
            if consume and self._pending == "capture":
                self._pending = "retry"  # 입력 전에 촬영을 시작한 화면은 발급하지 않는다.
        return shot

    @contextmanager
    def _sending(self, key: tuple[str, str], control: str | None, shot: _Shot):
        """전송 중에는 요청 시작 시점부터 잠금을 유지한다. 실패한 요청은 기한을 연장하지 않는다."""
        if control is None:
            try:
                self._touch(shot.target, True)
                yield
            finally:
                self._touch(shot.target, False)
            return
        with self._lock:
            manual = self._access(key, control)
            previous = manual.proof.renew(self._clock())
        try:
            yield
        except BaseException:
            with self._lock:
                if self._manual is manual:
                    manual.proof.renew(previous)
                    if manual.proof.expired(self._clock()):
                        self._release()
            raise

    async def _wheel(self, head, key, body, control):
        """연속 스크롤 한 건. 연결별 입력 잠금 안에서 순번 소비 → 전송 직전 직접 확인 → 쓰기를 한 번에 한다."""
        with self._lock:
            manual = self._access(key, control)
            shot = self._shots.get(key)
            stream = manual.scroll.connection if manual else None
            if not manual or not shot or stream is None:
                raise PreviewStale
        allowed = self._allowed((shot.cdp_url, shot.target_id))
        async with stream.lock:
            with self._lock:
                current = self._shots.get(key)
                if (self._access(key, control) is not manual or current is None or current.target != shot.target
                        or not allowed or self._owner(head, *key) != current.owner
                        or manual.scroll.connection is not stream):
                    manual.scroll.clear()
                    raise PreviewStale
                try:
                    manual.scroll.consume(body)
                except ScreenStale:
                    raise PreviewStale from None
                # 문서 정보는 다음 휠에도 쓴다. 클릭과 키는 전송 뒤 새로 찍은 그림에서만 받는다.
                self._shots[key] = replace(current, frame_id="")
                if self._pending == "capture":
                    self._pending = "scroll"
            try:
                with self._sending(key, control, current):
                    await stream.wheel(current.target, (current.target_id, current.loader_id), current.focus, body)
            except BaseException as exc:
                with self._lock:
                    manual.scroll.clear(stream)
                    self._shots.pop(key, None)
                    if self._pending == "scroll":
                        self._pending = "retry"
                if isinstance(exc, Exception):
                    raise PreviewStale from None
                raise

    async def input(self, head, topic_id: str, delivery_id: str, body: dict, *, control: str | None = None) -> dict:
        """전송 전 화면을 소비한다. 응답이 끊기거나 문서가 바뀌더라도 재사용할 수 없다."""
        async with self._pressing:
            if "scroll_id" in body:
                await self._wheel(head, (topic_id, delivery_id), body, control)
                return {"applied": True}
            shot = self._current(head, topic_id, delivery_id, body["frame_id"], consume=True, control=control)
            if not shot.loader_id:
                raise PreviewStale()
            with self._sending((topic_id, delivery_id), control, shot):
                if not await browser_cdp.preview_input(
                        shot.cdp_url, shot.target_id, shot.ws_url, shot.loader_id, body, focus=shot.focus):
                    raise PreviewStale()
        return {"applied": True}

    async def click(self, head, topic_id: str, delivery_id: str, frame_id: str, x: float, y: float, *,
                    control: str | None = None) -> dict:
        """마지막 화면의 비율 좌표 `(x, y)`를 그 대상 페이지에 한 번 누른다. 조건이 맞지 않으면 `PreviewStale`."""
        async with self._pressing:
            shot = self._current(head, topic_id, delivery_id, frame_id, consume=control is not None, control=control)
            if control is not None and not shot.loader_id:
                raise PreviewStale
            with self._sending((topic_id, delivery_id), control, shot):
                if not await browser_cdp.click(shot.cdp_url, shot.target_id, shot.ws_url, x * shot.width, y * shot.height,
                                               **({"loader_id": shot.loader_id} if shot.loader_id else {})):
                    raise PreviewStale()
        return {"clicked": True}

    async def keypad(self, head, topic_id: str, delivery_id: str, frame_id: str, digits: str, *,
                     control: str | None = None) -> dict:
        """마지막 화면의 대상 페이지에서 숫자 버튼을 차례로 누른다. 숫자는 이 호출 안에서만 쓰고 버린다."""
        async with self._pressing:
            # 수동 제어 중에는 숫자판을 탐색하지 않고 활성 문서를 확인하는 직접 클릭만 사용한다.
            if control is not None:
                raise PreviewStale
            shot = self._current(head, topic_id, delivery_id, frame_id)
            with self._sending((topic_id, delivery_id), None, shot):
                pressed = await browser_cdp.press_digits(shot.cdp_url, shot.target_id, shot.ws_url, digits,
                                                         shot.width, shot.height)
        if pressed is None:
            raise PreviewStale()
        if pressed == browser_cdp.KEYPAD_NOT_FOUND:
            raise KeypadNotFound()
        return {"pressed": pressed}
