"""계약 5절 리소스 모양. DB 행 → API 딕셔너리(모든 필드는 항상 존재하고 값이 없으면 `null`)."""

from __future__ import annotations

import json
import sqlite3
from typing import Any

from . import routing, status
from .store import Store



FULL_HERMES_OFFERS = ("once", "session", "always", "deny")


def topic_grant_offered(payload: dict[str, Any]) -> bool:
    """Hermes가 그 허락에 `session`을 제공했는지(REQ-HV15-09). 없으면 Hermes가 한 번만 허락하게 한 요청이라 주제 허용으로 넘기지 않는다.
    선택지를 기록하지 않은 옛 대기 항목은 제공한 것으로 본다(엔진이 기본값을 전체 선택지로 둔다)."""
    return "session" in (payload.get("offers") or FULL_HERMES_OFFERS)


def approval_choices(payload: dict[str, Any]) -> list[str]:
    """대기 항목의 `choices`(계약 5절): `session`이 있으면 세 개, 없으면 `allow_once`·`deny` 두 개."""
    return ["allow_once", "allow_always_topic", "deny"] if topic_grant_offered(payload) else ["allow_once", "deny"]

class Views:
    def __init__(self, store: Store):
        self.store = store

    # -- 메시지·전달 ----------------------------------------------------------------------------------------
    def message(self, row: sqlite3.Row) -> dict[str, Any]:
        error = None
        if row["error_code"]:
            error = {"code": row["error_code"], "message": row["error_message"] or ""}
        recipients = json.loads(row["recipients"]) if row["recipients"] else None
        return {
            "id": row["id"],
            "topic_id": row["topic_id"],
            "seq": row["seq"],
            "author_kind": row["author_kind"],
            "author_profile": row["author_profile"],
            "delivery_id": row["delivery_id"],
            "text": row["text"],
            "state": row["state"],
            "recipients": recipients,
            "cleared": bool(row["cleared"]),
            "error": error,
            "created_at": row["created_at"],
            "completed_at": row["completed_at"],
            "activities": self.activities(row["id"]) if row["author_kind"] == "agent" else [],
            "activities_truncated": bool(row["activities_truncated"]),
            "card": json.loads(row["card"]) if row["card"] else None,
        }

    def activity(self, row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"], "kind": row["kind"], "name": row["name"], "label": row["label"], "context": row["context"],
            "state": row["state"], "started_at": row["started_at"], "ended_at": row["ended_at"],
        }

    def activities(self, message_id: str) -> list[dict[str, Any]]:
        """직원 답의 활동(시작 순). 저장은 `message_activities` 표다."""
        return [self.activity(r) for r in self.store.all("SELECT * FROM message_activities WHERE message_id = ? ORDER BY ord", (message_id,))]

    def message_by_id(self, message_id: str) -> dict[str, Any]:
        return self.message(self.store.one("SELECT * FROM messages WHERE id = ?", (message_id,)))

    def delivery(self, row: sqlite3.Row) -> dict[str, Any]:
        error = None
        if row["error_code"]:
            error = {"code": row["error_code"], "message": row["error_message"] or ""}
        return {
            "id": row["id"],
            "message_id": row["message_id"],
            "recipient_profile": row["recipient_profile"],
            "topic_session_id": row["topic_session"],
            "state": row["state"],
            "reply_message_id": row["reply_message_id"],
            "error": error,
        }

    def delivery_by_id(self, delivery_id: str) -> dict[str, Any]:
        return self.delivery(self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,)))

    # -- 대기(허락·질문) ------------------------------------------------------------------------------------
    def pending(self, row: sqlite3.Row) -> dict[str, Any]:
        topic = self.store.one("SELECT flight_no FROM topics WHERE id = ?", (row["topic_id"],))
        payload = json.loads(row["payload"])
        base = {
            "id": row["id"],
            "kind": row["kind"],
            "state": row["state"],
            "project_id": row["project_id"],
            "topic_id": row["topic_id"],
            "flight_code": routing.flight_code(topic["flight_no"]) if topic else "",
            "profile": row["profile"],
            "delivery_id": row["delivery_id"],
        }
        if row["kind"] == "approval":
            base.update({
                "tool_name": payload.get("tool_name"),
                "command": payload.get("command", ""),
                "description": payload.get("description", ""),
                "pattern_key": payload.get("pattern_key"),
                "choices": approval_choices(payload),
            })
        else:
            base["questions"] = payload.get("questions", [])
        base["created_at"] = row["created_at"]
        return base

    def pending_by_id(self, pending_id: str) -> dict[str, Any]:
        return self.pending(self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,)))

    # -- 주제 -----------------------------------------------------------------------------------------------
    def topic(self, row: sqlite3.Row, project: sqlite3.Row | None = None, state: str | None = None) -> dict[str, Any]:
        project = project or self.store.one("SELECT * FROM projects WHERE id = ?", (row["project_id"],))
        if state is None:
            state = status.topic_status(self.store, row["project_id"], row["id"])
        agents = [
            r["profile"]
            for r in self.store.all("SELECT profile FROM topic_sessions WHERE topic_id = ? ORDER BY seq", (row["id"],))
        ]
        pending_count = int(
            self.store.scalar("SELECT COUNT(*) FROM pending WHERE topic_id = ? AND state = 'pending'", (row["id"],), 0)
        )
        return {
            "id": row["id"],
            "project_id": row["project_id"],
            "title": row["title"],
            "flight_no": row["flight_no"],
            "flight_code": routing.flight_code(row["flight_no"]),
            "status": state,
            "archived": bool(row["archived"]),
            "agents": agents,
            "default_recipient": routing.default_recipient(
                self.store, row["id"], row["project_id"], project["lead_profile"] if project else None
            ),
            "pending_count": pending_count,
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
            "last_message_at": row["last_message_at"],
            "origin": json.loads(row["origin"]) if row["origin"] else None,
        }

    def topic_by_id(self, topic_id: str) -> dict[str, Any]:
        return self.topic(self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,)))

    # -- 프로젝트·멤버 ----------------------------------------------------------------------------------------
    def member(self, row: sqlite3.Row) -> dict[str, Any]:
        return {
            "profile": row["profile"],
            "display_name": row["display_name"],
            "role": row["role"],
            "status": status.agent_status(self.store, row["project_id"], row["profile"]),
            "joined_at": row["joined_at"],
        }

    def project(self, row: sqlite3.Row) -> dict[str, Any]:
        members = self.store.all("SELECT * FROM project_members WHERE project_id = ? ORDER BY rowid", (row["id"],))
        states = status.topic_status_map(self.store, row["id"])
        live = [
            states[t["id"]]
            for t in self.store.all("SELECT id FROM topics WHERE project_id = ? AND archived = 0", (row["id"],))
        ]
        return {
            "id": row["id"],
            "name": row["name"],
            "description": row["description"],
            "workspace_path": row["workspace_path"] or "",
            "lead_profile": row["lead_profile"],
            "customer_channel": (
                {**json.loads(row["customer_channel"]), "connected_at": row["customer_connected_at"]} if row["customer_channel"] else None
            ),
            "status": status.project_status(live),
            "topic_count": len(live),
            "members": [self.member(m) for m in members],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

    def project_by_id(self, project_id: str) -> dict[str, Any]:
        return self.project(self.store.one("SELECT * FROM projects WHERE id = ?", (project_id,)))
