"""서버 현지 일요일 03시 갱신과 승인된 자료의 일별 복구본을 관리한다."""
import asyncio
import logging
from datetime import datetime, timedelta

from ..errors import ApiError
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
        self._task: asyncio.Task | None = None
        self._stop = asyncio.Event()
        self._backup_key = None

    def start(self) -> None:
        if self.service.enabled and (self._task is None or self._task.done()):
            self._stop = asyncio.Event()
            self.invalidate_backup()
            self._task = asyncio.create_task(self._run())

    async def stop(self) -> None:
        # 진행 중인 디스크 작업이 끝난 뒤 저장소를 닫을 수 있게 한다.
        self._stop.set()
        if self._task is not None:
            await self._task
            self._task = None

    async def _run(self) -> None:
        while not self._stop.is_set():
            try:
                await self.tick()
            except (ApiError, OSError, ValueError):
                logging.getLogger(__name__).warning("대화 기억 예약 작업을 다음 주기에 재시도합니다.")
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=60)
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
