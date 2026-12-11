"""상태 이벤트 방출: `topic.updated`와 `agent.status`(계약 11.3·11.4절).

마지막으로 알린 값(`topics.announced`, `agent_status` 표)과 지금 DB의 사실에서 계산한 값을 비교해 실제로 바뀔 때만 낸다.
"""

from __future__ import annotations

import json
from typing import Any

from . import status
from .events import EventBus
from .store import Store
from .views import Views


class Announcer:
    def __init__(self, store: Store, bus: EventBus, views: Views):
        self.store, self.bus, self.views = store, bus, views

    def _snapshot(self, topic_view: dict[str, Any]) -> dict[str, Any]:
        return {
            "status": topic_view["status"],
            "pending_count": topic_view["pending_count"],
            "default_recipient": topic_view["default_recipient"],
            "agents": topic_view["agents"],
            "archived": topic_view["archived"],
        }

    def topic(self, topic_id: str) -> bool:
        """주제의 상태·보관·`default_recipient`·`pending_count`·`agents`가 마지막으로 알린 값과 다르면 `topic.updated`를 낸다."""
        row = self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        if row is None:
            return False
        project = self.store.one("SELECT * FROM projects WHERE id = ?", (row["project_id"],))
        current = self.views.topic(row, project)
        snap = self._snapshot(current)
        prev = json.loads(row["announced"]) if row["announced"] else None
        if prev == snap:
            return False
        if prev is None:
            reason = "created"
        elif prev["archived"] != snap["archived"]:
            reason = "archived" if snap["archived"] else "unarchived"
        elif prev["status"] != snap["status"] or prev["pending_count"] != snap["pending_count"]:
            reason = "status"
        else:
            reason = "responder"
        previous_status = prev["status"] if prev else None
        takeoff = prev is not None and previous_status != "DEPARTED" and snap["status"] == "DEPARTED"
        now = self.store.now_ts()
        with self.store.txn():
            self.store.run("UPDATE topics SET announced = ?, updated_at = ? WHERE id = ?", (json.dumps(snap), now, topic_id))
            if takeoff:
                self.store.run(
                    "INSERT INTO topic_departures(topic_id, project_id, departed_at) VALUES (?, ?, ?)",
                    (topic_id, row["project_id"], now),
                )
        current["updated_at"] = now
        self.bus.emit(
            "topic.updated",
            {"topic": current, "previous_status": previous_status, "reason": reason, "takeoff": takeoff},
        )
        return True

    def agent(self, project_id: str, profile: str, topic_id: str | None) -> bool:
        """그 프로젝트 안에서의 직원 상태가 마지막으로 알린 값과 다르면 `agent.status`를 낸다."""
        new = status.agent_status(self.store, project_id, profile)
        row = self.store.one("SELECT status FROM agent_status WHERE project_id = ? AND profile = ?", (project_id, profile))
        previous = row["status"] if row else "STANDBY"
        if new == previous:
            return False
        self.store.run(
            "INSERT INTO agent_status(project_id, profile, status) VALUES (?, ?, ?) "
            "ON CONFLICT(project_id, profile) DO UPDATE SET status = excluded.status",
            (project_id, profile, new),
        )
        self.bus.emit(
            "agent.status",
            {"project_id": project_id, "profile": profile, "status": new, "previous": previous, "topic_id": topic_id},
        )
        return True

    # -- 이벤트 없이 기준값만 맞추기(복구·시험 시드용) ---------------------------------------------------------
    def baseline_topic(self, topic_id: str) -> None:
        row = self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        project = self.store.one("SELECT * FROM projects WHERE id = ?", (row["project_id"],))
        snap = self._snapshot(self.views.topic(row, project))
        self.store.run("UPDATE topics SET announced = ? WHERE id = ?", (json.dumps(snap), topic_id))

    def baseline_agent(self, project_id: str, profile: str) -> None:
        new = status.agent_status(self.store, project_id, profile)
        self.store.run(
            "INSERT INTO agent_status(project_id, profile, status) VALUES (?, ?, ?) "
            "ON CONFLICT(project_id, profile) DO UPDATE SET status = excluded.status",
            (project_id, profile, new),
        )
