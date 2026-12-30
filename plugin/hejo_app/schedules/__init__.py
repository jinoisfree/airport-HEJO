"""예약(계약 6절 **예약**). 등록·복구, 직원 변경, 신호와 실행 결과를 차례로 점검한다.

`service.schedules`가 `Schedules` 하나다. 예약의 원본은 Hermes이고 여기에는 Hermes에 없는 값만 있다(`book.py`).
`make`·`cancel`은 막히는 호출이므로 웹 루프에서는 `asyncio.to_thread`로 부른다."""

from __future__ import annotations

import asyncio
import logging
from typing import TYPE_CHECKING

from ..announce import Announcer
from ..clock import Clock
from ..dev_announce import emit_dev
from ..events import EventBus
from ..hermes_cron import CronDraft, HermesCron
from ..store import Store
from ..views import Views
from .book import Book, Row
from .maker import Made, Maker, MakeUnconfirmed
from .results import Results
from .signals import Signals
from .transfer import Transfer

if TYPE_CHECKING:
    from ..service import Service

log = logging.getLogger("hejo_app")

__all__ = ["Book", "CronDraft", "Made", "MakeUnconfirmed", "Row", "Schedules"]


class Schedules:
    def __init__(self, store: Store, cron: HermesCron, clock: Clock, bus: EventBus, views: Views, announcer: Announcer,
                 *, service: Service) -> None:
        self.cron = cron
        self.book = Book(store)
        try:
            self.book.reconcile()  # 첫 요청과 점검보다 먼저, Hermes 호출 없이 옛 판이 바꾼 것을 받는다
        except Exception as exc:  # noqa: BLE001 - 예약 때문에 플러그인이 뜨지 못하면 안 된다
            log.warning("예약 맞추기 실패: %s", type(exc).__name__)
        self.maker = Maker(store, self.book, cron, clock)
        self.signals = Signals(service, self.book, cron, maker=self.maker)
        self.transfer = Transfer(self.maker, service)
        self.results = Results(store, self.book, cron, clock, bus, views, announcer)

    def make(self, key: str, *, profile: str, draft: CronDraft, topic_id: str | None, owner: str,
             first: str | None = None, start: str | None = None) -> Made:
        """예약 하나를 만들어 켠다. 같은 `key`로 다시 부르면 이미 만든 예약을 돌려준다. `first`(API 시각)가 다음 차례보다 뒤이면
        그날까지 멈춰 둔다. 실패는 `HermesCron`의 예외이고, 만들어졌는지 모르면 `MakeUnconfirmed`다."""
        return self.maker.make(key, profile=profile, draft=draft, topic_id=topic_id, owner=owner, first=first, start=start)

    def cancel(self, row: Row) -> None:
        self.maker.cancel(row)

    async def tick(self) -> None:
        """점검 한 번(`SCHEDULE_POLL_SECONDS`마다). 만들기 쪽의 실패가 결과 넣기를 막지 않는다."""
        try:
            for notice in await asyncio.to_thread(self.maker.step):
                try:
                    self.results.say(notice)
                except Exception as exc:  # noqa: BLE001 - 안내는 남아 있어 다음 점검 때 다시 한다
                    log.warning("예약 안내를 넣지 못함: %s", type(exc).__name__)
        except Exception as exc:  # noqa: BLE001 - 할 일이 섞일 수 있어 종류만 남긴다
            log.warning("예약 만들기·재개 점검 실패: %s", type(exc).__name__)
        try:
            await asyncio.to_thread(self.transfer.recover)
        except Exception as exc:  # noqa: BLE001
            log.warning("예약 직원 변경 점검 실패: %s", type(exc).__name__)
        try:
            await self.signals.tick()
        except Exception as exc:  # noqa: BLE001
            log.warning("예약 신호 점검 실패: %s", type(exc).__name__)
        for topic_id in self.maker.take_closed_choices():
            emit_dev(self.results.bus, self.results.views, topic_id)
        try:
            await self.results.tick()
        except Exception as exc:  # noqa: BLE001
            log.warning("예약 결과 점검 실패: %s", type(exc).__name__)
