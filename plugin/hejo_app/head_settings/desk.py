"""설정 줄을 모아 보기·바꾸기·카드 판정·적용·되돌리기를 하는 창구(계약 6절 **헤드가 바꾸는 설정**)."""

from __future__ import annotations

import logging
from typing import TYPE_CHECKING, Any

from .app_sync import AppSync
from .changes import Changes
from .row import Row

if TYPE_CHECKING:
    from ..service import Service

log = logging.getLogger("hejo_app")


def all_rows() -> tuple[Row, ...]:
    from . import rows_agents, rows_app, rows_head, rows_projects

    rows = (*rows_agents.ROWS, *rows_head.ROWS, *rows_projects.ROWS, *rows_app.ROWS)
    if len({row.key for row in rows}) != len(rows):
        raise ValueError("설정 줄의 key가 겹칩니다.")
    return rows


class SettingsDesk:
    """`head.types.SettingsP`와 HTTP 경로·주제 수명·주기 작업의 창구."""

    def __init__(self, service: "Service", rows: tuple[Row, ...] | None = None):
        self.service = service
        self.rows = {row.key: row for row in (all_rows() if rows is None else rows)}
        self.changes = Changes(service.store)
        self.app = AppSync(service.store, service.clock)

    # -- 헤드 도구(별도 스레드에서 부른다) ------------------------------------------------------------------------------
    def list(self, *, topic_id: str, area: str | None = None, profile: str | None = None,
             project_id: str | None = None) -> list[dict[str, Any]]:
        raise NotImplementedError

    def set(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, key: str, value: Any,
            profile: str | None = None, project_id: str | None = None,
            target_topic_id: str | None = None) -> dict[str, Any]:
        raise NotImplementedError

    def open(self, *, screen: str, topic_id: str, origin_key: str) -> dict[str, Any]:
        raise NotImplementedError

    # -- HTTP 경로(이벤트 루프) ----------------------------------------------------------------------------------------
    async def act_change(self, change_id: str, body: Any) -> dict[str, Any]:
        raise NotImplementedError

    async def act_card(self, card_id: str, body: Any) -> dict[str, Any]:
        raise NotImplementedError

    def get_app(self, query: dict[str, str]) -> dict[str, Any]:
        raise NotImplementedError

    async def put_app(self, body: Any) -> dict[str, Any]:
        raise NotImplementedError

    # -- 보기(views). 실패를 올려도 부르는 쪽이 없음으로 본다 -------------------------------------------------------------
    def message_changes(self, delivery_id: str) -> list[dict[str, Any]]:
        return self.changes.views_of(delivery_id)

    def topic_marks(self, topic_ids: list[str]) -> dict[str, set[str]]:
        """주제별 표시: `waiting`(기다리는 카드가 있음), `app`(맥 앱이 `/app-settings`를 읽을 일이 있음)."""
        waiting = set(self.changes.waiting_topics())
        app = {*self.changes.requesting_topics(), *self.app.open_topics()}
        return {t: marks for t in topic_ids
                if (marks := ({"waiting"} if t in waiting else set()) | ({"app"} if t in app else set()))}

    def waiting_topics(self) -> list[str]:
        return self.changes.waiting_topics()

    # -- 수명 -----------------------------------------------------------------------------------------------------------
    def head_changed(self, previous: str) -> None:
        """헤드 지정이 바뀌었다. 이벤트 루프에서 부른다. 예외를 내지 않는다."""

    def topic_archived(self, topic_id: str) -> None:
        """주제가 보관됐다. 보관을 알리는 `topic.updated`보다 먼저 부른다. 예외를 내지 않는다."""

    async def tick(self) -> None:
        """주기 작업(약 60초): 만료, 결과 미확인, 30일 지난 맥별 보고. 예외를 내지 않는다."""
