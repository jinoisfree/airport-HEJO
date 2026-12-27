"""서버 현지 일요일 03시 갱신, 승인된 자료의 일별 복구본, HEJO 자료 백업의 주기를 관리한다."""
from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable
from datetime import datetime, timedelta
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from .recall_service import RecallService


def _last_sunday(now: datetime) -> datetime:
    # 현지 달력에서 먼저 계산해 일광 절약 시간 전환 전후의 시차를 각각 적용한다.
    local = now.replace(tzinfo=None)
    sunday = local.replace(hour=3, minute=0, second=0, microsecond=0)
    sunday -= timedelta(days=local.isoweekday() % 7)
    if sunday > local:
        sunday -= timedelta(weeks=1)
    return sunday.astimezone()


class RecallSync:
    def __init__(self, service: RecallService):
        self.service = service
        self._tasks: list[asyncio.Task] = []
        self._stop = asyncio.Event()
        self._backup_key = None

    def start(self) -> None:
        if not self._tasks:
            self._stop = asyncio.Event()
            self.invalidate_backup()
            self._tasks = [asyncio.create_task(self._run(self.service.data.tick, 3600)),
                           asyncio.create_task(self._run(self.tick, 60))]

    async def stop(self) -> None:
        # 진행 중인 디스크 작업이 끝난 뒤 저장소를 닫을 수 있게 한다.
        self._stop.set()
        await asyncio.gather(*self._tasks)
        self._tasks = []

    async def _run(self, work: Callable[[], Awaitable[None]], seconds: float) -> None:
        while not self._stop.is_set():
            try:
                await work()
            except Exception as exc:  # noqa: BLE001 - 한 자료의 고장이 다른 자료나 종료로 번지지 않는다
                logging.getLogger(__name__).warning("기억·백업 예약 작업을 다음 주기에 재시도합니다: %s", type(exc).__name__)
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=seconds)
            except TimeoutError:
                continue

    def invalidate_backup(self) -> None:
        """동일 초에 본문만 바뀌어도 다음 검사에서 복구본을 다시 비교한다."""
        self._backup_key = None

    async def tick(self) -> None:
        if self.service.enabled:
            await asyncio.to_thread(self._check)

    def _check(self) -> None:
        service = self.service
        with service.lock:
            state = service.store.status()
            if state["storage"] != "ready":
                self.invalidate_backup()
                return
            now = service.clock.now().astimezone()
            due = _last_sunday(now)
            revision = state["revision"]
            approved = []
            for row in state["sources"]:
                if row["state"] == "blocked":
                    continue
                success = row["last_success"]
                if row["state"] != "pending" and (not success or datetime.fromisoformat(success) < due):
                    service.store.refresh(revision, row["id"])
                if row["backup"] and row["count"]:
                    approved.append((row["id"], success, row["count"]))

            key = (now.date(), revision, tuple(approved))
            if approved and key != self._backup_key:
                service.backups.create(revision)
                self._backup_key = key
