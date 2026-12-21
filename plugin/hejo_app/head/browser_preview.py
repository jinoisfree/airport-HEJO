"""헤드 브라우저 미리보기: 그 주제의 가장 최근 헤드 전달이면(상태 무관, `queued` 제외) 헤드의, 그 전달의 위임을 받은
직원 전달이 수행 중이면(우선) 그 직원의 화면을 요청마다 읽는다.

화면은 그 프로필의 Hermes 브라우저 설정이 가리키는 CDP 주소에서 읽고(`browser_cdp`), 메모리에서만 다룬다.
(주제, 전달)마다 마지막으로 내준 화면 한 장의 `frame_id`와 그 화면을 찍은 대상 페이지를 메모리에 두고, 그 화면을 누르는 요청(73차
화면 직접 누르기·숫자 키패드)은 그 화면이 30초 안의 마지막 화면이고 같은 주인이 여전히 화면 주인이며 대상 페이지가 남아 있을
때만 받는다.
좌표·숫자는 DB·디스크·로그에 쓰지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import hmac
import secrets
import time
from dataclasses import dataclass
from threading import Lock
from typing import Callable

from . import browser_cdp
from .types import DELEGATION_OPEN

_EMPTY = {"frame": None}
FRAME_TTL = 30.0


class PreviewStale(Exception):
    """누르려는 화면이 마지막 화면이 아니거나 30초가 지났거나 화면 주인·대상 페이지가 바뀌었다(아무것도 누르지 않았다)."""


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


class BrowserPreview:
    def __init__(self, clock: Callable[[], float] = time.monotonic, *,
                 blocked: Callable[[str, str], bool] = lambda profile, topic: False,
                 allowed: Callable[[tuple[str, str]], bool] = lambda target: True):
        self._blocked = blocked
        self._allowed = allowed
        self._capturing = asyncio.Lock()
        self._pressing = asyncio.Lock()
        self._clock = clock
        self._lock = Lock()  # 도구 스레드가 인계할 때 촬영 중인 화면과 이전 권한을 함께 회수한다.
        self._pending = False
        self._shots: dict[tuple[str, str], _Shot] = {}

    def revoke(self, profile: str, topic: str) -> None:
        """다른 주제나 프로필도 같은 브라우저를 쓸 수 있어 인계 시 모든 기존 권한을 회수한다."""
        with self._lock:
            self._pending = False
            self._shots.clear()
            # 이미 전송 중인 조작은 회수할 수 없으므로 제어권을 넘기지 않는다.
            if self._pressing.locked():
                raise PermissionError

    def _owner(self, head, topic_id: str, delivery_id: str) -> tuple[str, str, str] | None:
        """화면의 주인 `(프로필, 주제, 전달)`. 위임받은 직원 전달이 수행 중이면 가장 최근 위임의 것을, 아니면 그 전달이
        주제의 가장 최근 헤드 전달(`queued` 제외)일 때 헤드."""
        profile = head.scope.head()
        # 인증 중에는 위임 화면으로도 대체하지 않는다. 캡처 후와 입력 직전에도 검사한다.
        if not profile or self._blocked(profile, topic_id):
            self._shots.pop((topic_id, delivery_id), None)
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
        # 헤드 화면은 그 주제의 가장 최근 헤드 전달이면 상태와 관계없이 준다(74차: 답을 기다리는 동안에도 누른다).
        if head.mem.preview_latest_head(topic_id, delivery_id, profile):
            return profile, topic_id, delivery_id
        return None

    def _prune(self) -> None:
        now = self._clock()
        for key, shot in list(self._shots.items()):
            if now - shot.at > FRAME_TTL:
                del self._shots[key]

    async def read(self, head, topic_id: str, delivery_id: str) -> dict:
        # 폴링이 겹치면 대기열에 쌓지 않고 다음 요청에서 다시 읽는다.
        if self._capturing.locked():
            return dict(_EMPTY)
        key = (topic_id, delivery_id)
        async with self._capturing:
            with self._lock:
                self._prune()
                owner = self._owner(head, topic_id, delivery_id)
                if owner is None:
                    self._shots.pop(key, None)
                    return dict(_EMPTY)
                self._pending = True
            try:
                view = await browser_cdp.capture_profile_view(owner[0])
                # 인계가 끝난 뒤에도 인증 탭에 남은 화면을 일반 기록으로 보내지 않는다.
                encoded = None
                if view and view.jpeg and self._allowed((view.cdp_url, view.target_id)):
                    encoded = base64.b64encode(view.jpeg).decode("ascii")
                with self._lock:
                    if (not self._pending or not view or not encoded
                            or self._owner(head, topic_id, delivery_id) != owner):
                        self._shots.pop(key, None)
                        return dict(_EMPTY)
                    frame_id = "frm_" + secrets.token_urlsafe(16)
                    self._shots[key] = _Shot(frame_id, owner, view.cdp_url, view.target_id, view.ws_url,
                                             view.width, view.height, self._clock())
            finally:
                with self._lock:
                    self._pending = False
        return {"frame": encoded, "profile": owner[0], "frame_id": frame_id,
                "width": view.width, "height": view.height}

    def _current(self, head, topic_id: str, delivery_id: str, frame_id: str) -> _Shot:
        with self._lock:
            shot = self._shots.get((topic_id, delivery_id))
            if (shot is None or not isinstance(frame_id, str)
                    or not hmac.compare_digest(shot.frame_id.encode(), frame_id.encode("utf-8", "replace"))
                    or self._clock() - shot.at > FRAME_TTL or self._owner(head, topic_id, delivery_id) != shot.owner):
                raise PreviewStale()
        if not self._allowed((shot.cdp_url, shot.target_id)):
            raise PreviewStale()
        return shot

    async def click(self, head, topic_id: str, delivery_id: str, frame_id: str, x: float, y: float) -> dict:
        """마지막 화면의 비율 좌표 `(x, y)`를 그 대상 페이지에 한 번 누른다. 조건이 맞지 않으면 `PreviewStale`."""
        async with self._pressing:
            shot = self._current(head, topic_id, delivery_id, frame_id)
            if not await browser_cdp.click(shot.cdp_url, shot.target_id, shot.ws_url, x * shot.width, y * shot.height):
                raise PreviewStale()
        return {"clicked": True}

    async def keypad(self, head, topic_id: str, delivery_id: str, frame_id: str, digits: str) -> dict:
        """마지막 화면의 대상 페이지에서 숫자 버튼을 차례로 누른다. 숫자는 이 호출 안에서만 쓰고 버린다."""
        async with self._pressing:
            shot = self._current(head, topic_id, delivery_id, frame_id)
            pressed = await browser_cdp.press_digits(shot.cdp_url, shot.target_id, shot.ws_url, digits,
                                                     shot.width, shot.height)
        if pressed is None:
            raise PreviewStale()
        if pressed == browser_cdp.KEYPAD_NOT_FOUND:
            raise KeypadNotFound()
        return {"pressed": pressed}
