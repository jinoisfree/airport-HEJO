"""계약 11절 이벤트: `<epoch>-<seq>` id, 보관·재생(`since`), SSE 형식, 실시간 구독.

- `seq`는 모든 이벤트(`message.delta` 포함)가 소비하는 단조 증가 정수이고, `message.delta`는 번호만 쓰고
  보관·재생하지 않는다.
- 이벤트는 이벤트 루프 스레드에서만 방출한다(구독 큐가 `asyncio.Queue`).
"""

from __future__ import annotations

import asyncio
import json
import re
from dataclasses import dataclass
from typing import Any, AsyncIterator, Callable

from . import errors
from .constants import EVENT_RETENTION_COUNT, SSE_KEEPALIVE_SECONDS, SSE_RETRY_MS
from .store import Store

EVENT_TYPES = (
    "message.created",
    "message.delta",
    "approval.requested",
    "approval.resolved",
    "question.requested",
    "question.resolved",
    "message.completed",
    "agent.status",
    "topic.updated",
    "message.activity",
    "topic_groups.updated",
)

_ID_PATTERN = re.compile(r"^([0-9A-Za-z]+)-([0-9]+)$")


@dataclass(frozen=True)
class Event:
    seq: int
    id: str
    type: str
    data: dict[str, Any]
    live_topic: Callable[[dict], dict] | None = None


def format_sse_event(event_id: str, name: str, data_json: str) -> str:
    """`id:`·`event:`·`data:` 줄과 빈 줄. JSON 문자열에 줄바꿈이 있으면 줄마다 `data:`를 반복한다."""
    lines = [f"id: {event_id}", f"event: {name}"]
    lines.extend(f"data: {part}" for part in data_json.split("\n"))
    return "\n".join(lines) + "\n\n"


def encode_data(data: dict[str, Any]) -> str:
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


class EventBus:
    def __init__(self, store: Store, retention: int = EVENT_RETENTION_COUNT):
        self.store = store
        self.retention = retention
        start = store.scalar("SELECT seq FROM sqlite_sequence WHERE name = 'events'", default=0)
        self._counter = max(int(start), int(store.scalar("SELECT MAX(seq) FROM events", default=0)))
        self._subscribers: set[asyncio.Queue[Event]] = set()

    @property
    def last_seq(self) -> int:
        return self._counter

    def resync(self) -> None:
        """DB의 이벤트 표를 밖에서 바꿨을 때(시험 시드) 카운터를 다시 맞춘다."""
        start = self.store.scalar("SELECT seq FROM sqlite_sequence WHERE name = 'events'", default=0)
        self._counter = max(self._counter, int(start), int(self.store.scalar("SELECT MAX(seq) FROM events", default=0)))

    def emit(self, event_type: str, data: dict[str, Any], *, retain: bool | None = None, live_topic=None) -> str:
        """이벤트 하나를 방출한다. `retain` 기본은 `message.delta`만 보관하지 않음."""
        if event_type not in EVENT_TYPES:
            raise ValueError(f"알 수 없는 이벤트 종류: {event_type}")
        if retain is None:
            retain = event_type != "message.delta"
        self._counter += 1
        seq = self._counter
        if retain:
            self.store.run(
                "INSERT INTO events(seq, type, data, created_at) VALUES (?, ?, ?, ?)",
                (seq, event_type, encode_data(data), self.store.now_ts()),
            )
            self.store.run(
                "DELETE FROM events WHERE seq NOT IN (SELECT seq FROM events ORDER BY seq DESC LIMIT ?)",
                (self.retention,),
            )
        event = Event(seq=seq, id=f"{self.store.epoch}-{seq}", type=event_type, data=data, live_topic=live_topic)
        for queue in list(self._subscribers):
            queue.put_nowait(event)
        return event.id

    # -- since ------------------------------------------------------------------------------------------------
    def parse_since(self, since: str) -> int:
        """`since`를 검사해 seq를 돌려준다. 형식 오류·미래 id는 400, epoch 불일치·보관 하한 미만은 410."""
        match = _ID_PATTERN.fullmatch(since)
        if not match:
            raise errors.ApiError(400, "invalid_cursor", "since 형식이 올바르지 않습니다.")
        if match.group(1) != self.store.epoch:
            raise errors.cursor_expired("epoch", "since가 다른 DB의 이벤트를 가리킵니다. 페이지를 다시 불러온 뒤 구독하세요.")
        digits = match.group(2).lstrip("0") or "0"
        if len(digits) > len(str(self._counter)) or int(digits) > self._counter:
            raise errors.ApiError(400, "invalid_cursor", "since가 아직 발행되지 않은 이벤트를 가리킵니다.")
        seq = int(digits)
        oldest = self.store.scalar("SELECT MIN(seq) FROM events", default=None)
        floor = (int(oldest) - 1) if oldest is not None else 0
        if seq < floor:
            raise errors.cursor_expired("retention", "since가 보관 범위를 벗어났습니다. 페이지를 다시 불러온 뒤 구독하세요.")
        return seq

    def replay_after(self, seq: int) -> list[Event]:
        from .activity_display import display_fields
        events = []
        for row in self.store.all("SELECT seq, type, data FROM events WHERE seq > ? ORDER BY seq", (seq,)):
            data = json.loads(row["data"])
            # 이전 버전의 이벤트는 원본을 덮어쓰지 않고 재생본만 정제한다.
            message = data.get("message")
            activities = message.get("activities") if isinstance(message, dict) else None
            for activity in [data.get("activity"), *(activities if isinstance(activities, list) else [])]:
                if isinstance(activity, dict):
                    name = activity.get("name")
                    activity["name"], activity["label"], activity["context"] = display_fields(
                        activity.get("kind"), name if isinstance(name, str) else "")
            events.append(Event(seq=row["seq"], id=f"{self.store.epoch}-{row['seq']}", type=row["type"], data=data))
        return events

    def forget_topic(self, topic_id: str) -> None:
        """주제 삭제 트랜잭션에서 해당 주제의 재생 자료만 지운다. 순번과 구독은 유지한다."""
        for row in self.store.all("SELECT seq, data FROM events"):
            data = json.loads(row["data"])
            if topic_id in (data.get("topic_id"), (data.get("topic") or {}).get("id"),
                            (data.get("pending") or {}).get("topic_id"), (data.get("message") or {}).get("topic_id")):
                self.store.run("DELETE FROM events WHERE seq = ?", (row["seq"],))

    # -- 구독 -------------------------------------------------------------------------------------------------
    def subscribe(self) -> asyncio.Queue[Event]:
        queue: asyncio.Queue[Event] = asyncio.Queue()
        self._subscribers.add(queue)
        return queue

    def unsubscribe(self, queue: asyncio.Queue[Event]) -> None:
        self._subscribers.discard(queue)

    @property
    def subscriber_count(self) -> int:
        return len(self._subscribers)

    async def stream(
        self,
        since_seq: int | None,
        *,
        keepalive_seconds: float = SSE_KEEPALIVE_SECONDS,
        retry_ms: int = SSE_RETRY_MS,
        topic_filter: Callable[[dict], dict] | None = None,
    ) -> AsyncIterator[str]:
        """SSE 본문. 첫머리 `retry:`, `since` 뒤의 보관 이벤트, 이어서 실시간 이벤트, 비는 동안 keepalive 주석."""
        def outgoing(event, *, live=False):
            data = event.data
            if topic_filter and event.type == "topic.updated":
                at_event = getattr(topic_filter, "at_event", None) if live else None
                topic = at_event(data["topic"], event.seq) if callable(at_event) else topic_filter(data["topic"])
                data = dict(data, topic=topic)
                if event.live_topic:
                    data["topic"] = event.live_topic(data["topic"])
            return format_sse_event(event.id, event.type, encode_data(data))

        queue = self.subscribe()
        try:
            # 첫 yield 전 같은 루프 차례에 재생 범위를 확정한다. 이후 이벤트는 delta까지 큐 순서로 보낸다.
            replay = self.replay_after(since_seq) if since_seq is not None else []
            yield f"retry: {retry_ms}\n\n"
            for event in replay:
                yield outgoing(event)
            del replay
            while True:
                try:
                    event = await asyncio.wait_for(queue.get(), timeout=keepalive_seconds)
                except asyncio.TimeoutError:
                    yield ": keepalive\n\n"
                    continue
                yield outgoing(event, live=True)
        finally:
            self.unsubscribe(queue)
