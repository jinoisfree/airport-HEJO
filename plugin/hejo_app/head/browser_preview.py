"""헤드 전달과 전용 공간의 연결만 메모리에 두고 화면은 요청마다 읽는다."""

from __future__ import annotations

import asyncio
import base64
import secrets
from collections import OrderedDict

_MAX_SPACES = 256


class BrowserPreview:
    def __init__(self):
        self._spaces: OrderedDict[str, str] = OrderedDict()
        self._capturing = asyncio.Lock()

    def register(self, delivery_id: str) -> str:
        if delivery_id in self._spaces:
            self._spaces.move_to_end(delivery_id)
        else:
            self._spaces[delivery_id] = "HEJO-" + secrets.token_hex(16)
            if len(self._spaces) > _MAX_SPACES:
                self._spaces.popitem(last=False)
        return self._spaces[delivery_id]

    async def read(self, head, topic_id: str, delivery_id: str) -> dict:
        # 폴링이 겹치면 대기열에 쌓지 않고 다음 요청에서 다시 읽는다.
        space = self._spaces.get(delivery_id)
        if not space or self._capturing.locked():
            return {"frame": None}
        profile = head.scope.head()
        if not profile or not head.mem.preview_running(topic_id, delivery_id, profile):
            return {"frame": None}

        from .browser_capture import capture

        self._spaces.move_to_end(delivery_id)
        async with self._capturing:
            jpeg = await capture(space)
        # 화면을 기다리는 동안 전달이 끝나거나 헤드·공간이 바뀌었을 수 있다.
        if (not jpeg or self._spaces.get(delivery_id) != space or head.scope.head() != profile
                or not head.mem.preview_running(topic_id, delivery_id, profile)):
            return {"frame": None}
        return {"frame": base64.b64encode(jpeg).decode("ascii")}
