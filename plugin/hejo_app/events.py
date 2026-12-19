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
from typing import Any, AsyncIterator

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
)

_ID_PATTERN = re.compile(r"^([0-9A-Za-z]+)-([0-9]+)$")


@dataclass(frozen=True)
class Event:
    seq: int
    id: str
    type: str
    data: dict[str, Any]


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

    def emit(self, event_type: str, data: dict[str, Any], *, retain: bool | None = None) -> str:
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
        event = Event(seq=seq, id=f"{self.store.epoch}-{seq}", type=event_type, data=data)
        for queue in list(self._subscribers):
            queue.put_nowait(event)
        return event.id

    # -- since ------------------------------------------------------------------------------------------------
    def parse_since(self, since: str) -> int:
        """`since`를 검사해 seq를 돌려준다. 형식 오류·미래 id는 400, epoch 불일치·보관 하한 미만은 410."""
        match = _ID_PATTERN.match(since)
        if not match:
            raise errors.ApiError(400, "invalid_cursor", "since 형식이 올바르지 않습니다.")
        epoch, seq = match.group(1), int(match.group(2))
        if epoch != self.store.epoch:
            raise errors.cursor_expired("epoch", "since가 다른 DB의 이벤트를 가리킵니다. 페이지를 다시 불러온 뒤 구독하세요.")
        if seq > self._counter:
            raise errors.ApiError(400, "invalid_cursor", "since가 아직 발행되지 않은 이벤트를 가리킵니다.")
        oldest = self.store.scalar("SELECT MIN(seq) FROM events", default=None)
        floor = (int(oldest) - 1) if oldest is not None else 0
        if seq < floor:
            raise errors.cursor_expired("retention", "since가 보관 범위를 벗어났습니다. 페이지를 다시 불러온 뒤 구독하세요.")
        return seq

    def replay_after(self, seq: int) -> list[Event]:
        events = []
        for row in self.store.all("SELECT seq, type, data FROM events WHERE seq > ? ORDER BY seq", (seq,)):
            events.append(Event(seq=row["seq"], id=f"{self.store.epoch}-{row['seq']}", type=row["type"], data=json.loads(row["data"])))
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
    ) -> AsyncIterator[str]:
        """SSE 본문. 첫머리 `retry:`, `since` 뒤의 보관 이벤트, 이어서 실시간 이벤트, 비는 동안 keepalive 주석."""
        queue = self.subscribe()  # 먼저 구독해야 재생과 실시간 사이에 빈틈이 없다
        base = since_seq if since_seq is not None else self._counter  # 구독과 같은 순간의 기준(await 없음)
        replayed: set[int] = set()
        try:
            yield f"retry: {retry_ms}\n\n"
            if since_seq is not None:
                for event in self.replay_after(since_seq):
                    replayed.add(event.seq)
                    yield format_sse_event(event.id, event.type, encode_data(event.data))
            while True:
                try:
                    event = await asyncio.wait_for(queue.get(), timeout=keepalive_seconds)
                except asyncio.TimeoutError:
                    yield ": keepalive\n\n"
                    continue
                if event.seq <= base or event.seq in replayed:
                    continue  # 이미 재생했거나 기준 이전
                yield format_sse_event(event.id, event.type, encode_data(event.data))
        finally:
            self.unsubscribe(queue)
