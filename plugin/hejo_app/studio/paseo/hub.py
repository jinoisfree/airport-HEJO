"""Paseo의 로컬 세션 스냅숏을 묶음 개발실에 내보낼 값으로 줄인다.

Paseo의 판 번호는 보지 않는다. 여기서 쓰는 응답의 모양만 확인한다.
"""
from __future__ import annotations

import re
from datetime import datetime

from ...head.screen import mask
from ..consent import IDENTIFIER
from .policy import is_agent_id

MAX_AGENTS = 5000  # 끝없이 이어지는 커서에 대한 상한
_STATES = {"initializing": "running", "running": "running", "idle": "finished",
           "error": "error", "closed": "disconnected"}
_KINDS = ("question", "tool", "plan", "mode", "other")


class Unreadable(ValueError):
    """응답의 모양이 다르다. 문구는 어긋난 곳의 이름뿐이며 로그에 그대로 적는다(받은 값을 넣지 않는다)."""


def _need(condition, where: str) -> None:
    if not condition:
        raise Unreadable(where)


def server(info: dict, protocol: int) -> str:
    version = info.get("protocolVersion", protocol)  # 스키마에서 선택 값이다
    _need(type(version) is int and version == protocol, "protocolVersion")
    _need(isinstance(info.get("serverId"), str) and re.fullmatch(IDENTIFIER, info["serverId"]), "serverId")
    return info["serverId"]


def _updated(value) -> str:
    _need(isinstance(value, str) and re.fullmatch(
        r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|[+-][0-9]{2}:[0-9]{2})", value), "updatedAt")
    try:
        datetime.fromisoformat(value)
    except ValueError:
        raise Unreadable("updatedAt") from None
    return value


def summary(server_id: str, agent: dict) -> tuple[str | None, dict] | None:
    """작업 공간은 HEJO 작업을 제외할 때만 쓴다. 허락·질문의 내용은 복사하지 않는다."""
    _need(isinstance(agent, dict) and is_agent_id(agent.get("id")), "id")
    for field in ("internal", "background", "providerUnavailable", "nextTurnPending"):
        _need(type(agent.get(field, False)) is bool, field)
    _need(isinstance(agent.get("labels"), dict), "labels")
    if (agent.get("archivedAt") is not None or agent.get("internal") or agent.get("background")
            or "paseo.parent-agent-id" in agent["labels"]):
        return None
    workspace = agent.get("workspaceId")
    _need(workspace is None or (isinstance(workspace, str) and workspace.strip()), "workspaceId")
    updated = _updated(agent.get("updatedAt"))
    title = agent.get("title", False)              # 이름이 없으면 null이다. 칸이 없으면 모양이 다르다
    _need(title is None or (isinstance(title, str) and not re.search(r"[\ud800-\udfff]", title)), "title")
    pending = agent.get("pendingPermissions")
    _need(isinstance(pending, list) and all(
        isinstance(entry, dict) and isinstance(entry.get("id"), str) and entry["id"] and entry.get("kind") in _KINDS
        for entry in pending), "pendingPermissions")
    questions = sum(entry["kind"] == "question" for entry in pending)
    status, turn, work = agent.get("status"), agent.get("activeTurn"), agent.get("backgroundWork", {})
    _need(isinstance(status, str) and status in _STATES, "status")
    _need(isinstance(turn, (dict, type(None))), "activeTurn")
    _need(isinstance(work, dict), "backgroundWork")
    waiting = agent.get("waitingOn", work.get("count", 0))
    _need(type(waiting) is int and waiting >= 0, "waitingOn")

    state = _STATES[status]
    if agent.get("providerUnavailable"):
        state = "disconnected"
    elif pending and state != "disconnected":
        state = "waiting"
    elif state == "finished" and (waiting or agent.get("nextTurnPending") or turn):
        state = "running"
    agent_id = agent["id"]
    return workspace, {
        "server_id": server_id, "agent_id": agent_id,
        "name": mask(" ".join((title or "").split())) or "이름 없는 개발", "state": state,
        "permissions": len(pending) - questions, "questions": questions, "updated_at": updated,
        "web_path": f"/h/{server_id}/agent/{agent_id}",
    }
