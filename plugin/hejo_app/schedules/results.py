"""끝난 예약 실행을 HEJO 대화에 한 번만 넣는다(계약 6절 **예약**의 결과 넣기).

Hermes 읽기는 작업 스레드에서, DB 쓰기와 이벤트는 웹 루프에서 한다."""

from __future__ import annotations

from ..announce import Announcer
from ..clock import Clock
from ..events import EventBus
from ..hermes_cron import HermesCron
from ..store import Store
from ..views import Views
from .book import Book


class Results:
    def __init__(self, store: Store, book: Book, cron: HermesCron, clock: Clock, bus: EventBus, views: Views, announcer: Announcer) -> None:
        self.store, self.book, self.cron, self.clock = store, book, cron, clock
        self.bus, self.views, self.announcer = bus, views, announcer

    async def tick(self) -> None:
        """연결된 예약의 끝난 실행을 읽어 넣는다. 한 예약의 실패가 다른 예약을 막지 않는다."""

    def say(self, topic_id: str, profile: str, text: str) -> None:
        """예약 결과가 아닌 안내 글(그 직원의 글)을 대화에 넣는다. 보관했거나 없는 대화에는 넣지 않는다."""
