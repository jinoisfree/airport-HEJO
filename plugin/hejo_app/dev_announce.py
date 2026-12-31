"""헤드 주제의 `dev_link`가 바뀌었음을 앱에 알린다(계약 11.3절 `topic.updated`).

개발 작업은 채팅 주제의 사실(상태·보관·대기)을 바꾸지 않으므로 `Announcer`의 비교를 거치지 않고, 제목 바꾸기(`topic_title.emit_renamed`)처럼
지금 주제를 그대로 실어 직접 낸다. `reason`은 기존 값 `status`를 쓴다(앱은 모르는 값이 오면 이벤트를 읽지 못한다).
"""

from __future__ import annotations

import asyncio
import logging
from typing import Any, Callable

from .events import EventBus
from .views import Views

log = logging.getLogger("hejo_app")


def emit_dev(bus: EventBus, views: Views, topic_id: str, *, live_topic=None) -> dict[str, Any] | None:
    """이벤트 루프 스레드에서 부른다. 주제가 없으면(그 사이 지워짐) 아무것도 내지 않고 None. 이미 끝난 개발 작업 처리를 깨지 않게 예외를 내지 않는다."""
    try:
        row = views.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        if row is None:
            return None
        view = views.topic(row)
        bus.emit("topic.updated", dict(topic=view, previous_status=view["status"], reason="status", takeoff=False), live_topic=live_topic)
        return view
    except Exception as exc:  # noqa: BLE001 - 다음 변화나 다시 조회할 때 맞춰진다
        log.warning("개발 연결 갱신 알림 실패: %s", type(exc).__name__)
        return None


class DevNotifier:
    """개발 작업 서비스의 `notify`. 어느 스레드에서 불려도 방출은 `loop_of()`의 이벤트 루프에서 한다."""

    def __init__(self, bus: EventBus, views: Views, loop_of: Callable[[], asyncio.AbstractEventLoop | None]):
        self.bus, self.views, self.loop_of = bus, views, loop_of

    def __call__(self, head_topic_id: str) -> None:
        # 루프 스레드에서 불려도 바로 내지 않고 다음 차례로 넘긴다(부른 쪽의 처리가 끝난 값을 싣는다).
        try:
            loop = self.loop_of()
            if loop is not None and not loop.is_closed():
                loop.call_soon_threadsafe(emit_dev, self.bus, self.views, head_topic_id)
        except Exception as exc:  # noqa: BLE001 - 확인과 넘기기 사이에 루프가 닫힐 수 있다
            log.debug("개발 연결 갱신 알림을 넘기지 못했습니다: %s", type(exc).__name__)
