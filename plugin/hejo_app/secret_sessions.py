"""지운 시크릿 대화의 세션을 Hermes에서도 지운다(계약 6절 **시크릿 대화**의 지우기).

장부(`secret_sessions`)에 있고 `topic_sessions`에 주인이 없는 세션만 지운다. 주인이 없어진 사실만 보므로 주제·일괄·프로젝트 삭제에 똑같이
적용되고, Hermes가 꺼져 있었거나 서버를 다시 켜도 장부에서 이어진다. 로그에는 종류와 개수만 남긴다.
"""

from __future__ import annotations

import asyncio
import logging
from collections.abc import Awaitable, Callable
from datetime import timedelta
from typing import Any

from .clock import format_ts
from .runner import HermesRunner
from .store import Store

log = logging.getLogger("hejo_app")

_BATCH = 500  # Hermes가 한 번에 받는 세션 수
_TRACE_DAYS = timedelta(days=8)  # Hermes는 지운 지 7일이 지난 자취만 정리한다
_NO_OWNER = ("NOT EXISTS (SELECT 1 FROM topic_sessions s WHERE s.profile = secret_sessions.profile "
             "AND s.hermes_session_id = secret_sessions.hermes_session_id)")


class SecretSessions:
    def __init__(self, store: Store, runner: HermesRunner):
        self.store, self.runner = store, runner

    async def tick(self) -> None:
        """점검 한 번(1분마다). 예외를 내지 않는다. 남은 일은 다음 점검 때 다시 한다."""
        try:
            await self._check()
        except Exception as exc:  # noqa: BLE001 - 한 번의 실패가 다음 점검을 막지 않는다
            log.warning("시크릿 세션 점검 실패: %s", type(exc).__name__)

    async def _check(self) -> None:
        cutoff = format_ts(self.store.clock.now() - _TRACE_DAYS)
        waiting: dict[str, list[str]] = {}
        for row in self.store.all(f"SELECT profile, hermes_session_id FROM secret_sessions WHERE deleted_at IS NULL AND {_NO_OWNER}"):
            waiting.setdefault(row["profile"], []).append(row["hermes_session_id"])
        old = {row["profile"] for row in self.store.all("SELECT DISTINCT profile FROM secret_sessions WHERE deleted_at <= ?", (cutoff,))}
        if not waiting and not old:
            return
        try:
            known = {p.name for p in await asyncio.to_thread(self.runner.list_profiles)}
        except Exception as exc:  # noqa: BLE001 - 목록을 모르면 아무 줄도 버리지 않는다
            log.warning("시크릿 세션 점검에서 직원 목록을 읽지 못함: %s", type(exc).__name__)
            known = set()
        for profile in sorted(waiting.keys() | old):
            if known and profile not in known:  # 직원이 사라지면 그 직원의 Hermes 기록도 없다
                self.store.run(f"DELETE FROM secret_sessions WHERE profile = ? AND {_NO_OWNER}", (profile,))
                continue
            if profile in waiting:
                await self._attempt("지우기", self._delete, profile, waiting[profile])
            if profile in old:
                await self._attempt("자취 정리", self._clear, profile, cutoff)

    async def _attempt(self, name: str, step: Callable[..., Awaitable[None]], *args: Any) -> None:
        """직원마다, 단계마다 따로 막는다."""
        try:
            await step(*args)
        except Exception as exc:  # noqa: BLE001
            log.warning("시크릿 세션 %s 실패: %s", name, type(exc).__name__)

    async def _delete(self, profile: str, session_ids: list[str]) -> None:
        for start in range(0, len(session_ids), _BATCH):
            batch = session_ids[start:start + _BATCH]
            left = set(await asyncio.to_thread(self.runner.delete_sessions, profile, batch))
            now = self.store.now_ts()
            with self.store.txn():
                for session_id in batch:
                    if session_id not in left:
                        self.store.run("UPDATE secret_sessions SET deleted_at = ? WHERE profile = ? AND hermes_session_id = ?",
                                       (now, profile, session_id))
            if left:
                log.warning("아직 지우지 못한 시크릿 세션: %d개", len(left))

    async def _clear(self, profile: str, cutoff: str) -> None:
        await asyncio.to_thread(self.runner.clear_deleted, profile)
        self.store.run("DELETE FROM secret_sessions WHERE profile = ? AND deleted_at <= ?", (profile, cutoff))
