"""헤드 브라우저 미리보기: 헤드 전달이나 그 전달의 위임을 받은 직원 전달이 수행 중일 때 그 프로필의 화면을 요청마다 읽는다.

화면은 그 프로필의 Hermes 브라우저 설정이 가리키는 CDP 주소에서 읽고(`browser_cdp`), 메모리에서만 다룬다.
"""

from __future__ import annotations

import asyncio
import base64

from . import browser_cdp
from .types import DELEGATION_OPEN

_EMPTY = {"frame": None}


class BrowserPreview:
    def __init__(self):
        self._capturing = asyncio.Lock()

    @staticmethod
    def _owner(head, topic_id: str, delivery_id: str) -> tuple[str, str, str] | None:
        """화면의 주인 `(프로필, 주제, 전달)`. 위임받은 직원 전달이 수행 중이면 가장 최근 위임의 것을, 아니면 헤드 전달."""
        profile = head.scope.head()
        if not profile:
            return None
        delegations = [d for kind, d in head.mem.delegations_linked(delivery_id)
                       if kind == "sent" and d.origin_delivery_id == delivery_id and d.origin_topic_id == topic_id
                       and d.head_profile == profile and d.state in DELEGATION_OPEN]
        for d in reversed(delegations):
            if head.mem.preview_running(d.target_topic_id, d.target_delivery_id, d.target_profile):
                return d.target_profile, d.target_topic_id, d.target_delivery_id
        if head.mem.preview_running(topic_id, delivery_id, profile):
            return profile, topic_id, delivery_id
        return None

    async def read(self, head, topic_id: str, delivery_id: str) -> dict:
        # 폴링이 겹치면 대기열에 쌓지 않고 다음 요청에서 다시 읽는다.
        if self._capturing.locked():
            return dict(_EMPTY)
        owner = self._owner(head, topic_id, delivery_id)
        if owner is None:
            return dict(_EMPTY)
        async with self._capturing:
            jpeg = await browser_cdp.capture_profile(owner[0])
        # 화면을 기다리는 동안 전달이 끝나거나 헤드·위임 상태가 바뀌었을 수 있다.
        if not jpeg or self._owner(head, topic_id, delivery_id) != owner:
            return dict(_EMPTY)
        return {"frame": base64.b64encode(jpeg).decode("ascii"), "profile": owner[0]}
