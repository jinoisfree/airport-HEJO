"""Paseo의 로컬 세션 스냅숏을 묶음 개발실에 내보낼 값으로 줄인다.

Paseo의 판 번호는 보지 않는다. 여기서 쓰는 응답의 모양만 확인한다.
"""
from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime

from ...head.screen import MASK, mask
from ..consent import IDENTIFIER
from .policy import is_agent_id

MAX_AGENTS = 5000  # 끝없이 이어지는 커서에 대한 상한
_STATES = {"initializing", "running", "idle", "error", "closed"}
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


def has_active_turn(turn) -> bool:
    number = turn.get("turnId") if isinstance(turn, dict) else None
    return isinstance(number, str) and bool(number.strip())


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

    if status == "closed" or agent.get("providerUnavailable"):
        state = "disconnected"
    elif pending:
        state = "waiting"
    elif status == "error":
        state = "error"
    elif status == "running" and has_active_turn(turn):
        state = "running"
    elif status == "initializing" or waiting or agent.get("nextTurnPending"):
        state = "waiting"
    else:
        _need(status == "idle" and turn is None, "activeTurn")
        state = "finished"
    agent_id = agent["id"]
    return workspace, {
        "server_id": server_id, "agent_id": agent_id,
        "name": mask(" ".join((title or "").split())) or "이름 없는 개발", "state": state,
        "permissions": len(pending) - questions, "questions": questions, "updated_at": updated,
        "web_path": f"/h/{server_id}/agent/{agent_id}",
    }


_TRUNCATION = ("truncated", "isTruncated", "inputTruncated")


def _has_content(value) -> bool:
    """도구마다 입력 이름이 다르다. 설명용 형식이나 빈 값만으로는 허락하지 않는다."""
    if isinstance(value, dict):
        return any(_has_content(v) for k, v in value.items() if k not in ("type", "cwd") and k not in _TRUNCATION)
    if isinstance(value, list):
        return any(map(_has_content, value))
    return bool(value.strip()) if isinstance(value, str) else value is not None


def _readable(perm: dict, field: str) -> bool:
    raw = perm.get(field)
    if perm["kind"] != "tool":
        # 계획·모드 등은 기존에 확인할 수 있던 입력만 허용한다.
        return field == "input" and isinstance(raw, dict) and any(
            isinstance(raw.get(k), str) and raw[k].strip()
            for k in ("command", "cmd", "path", "file", "file_path", "filePath", "plan", "script", "patch", "content"))
    if field == "detail" and isinstance(raw, dict) and raw.get("type") == "unknown":
        # Codex가 변경 내용을 찾지 못하면 사유만 담긴 대역을 보낸다.
        return False
    return isinstance(raw, (dict, str)) and _has_content(raw)


def card(server: str, session: str, perm: dict, parsed: dict) -> dict:
    """같은 원본으로 표시와 전송 직전 검사를 한다. 잘린 값으로는 허락하지 않는다."""

    # development.flow가 이 연결부를 불러오므로 카드 생성 시점에 가져온다.
    from ..development.material import mask_permission

    source = json.dumps([server, session, perm], sort_keys=True, ensure_ascii=False, allow_nan=False)
    _need(not re.search(r"[\ud800-\udfff]", source), "permission encoding")
    fingerprint = hashlib.sha256(source.encode()).hexdigest()
    masked = False
    clipped = False

    def clean(value):
        nonlocal masked, clipped
        if isinstance(value, str):
            shown = mask_permission(value)
            masked |= shown != value
            return shown
        if isinstance(value, list):
            return [clean(x) for x in value]
        if isinstance(value, dict):
            out = {}
            for k, v in value.items():
                if k in _TRUNCATION and v:
                    clipped = True
                if mask(k + "=value") != k + "=value":
                    masked = True
                    out[clean(k)] = MASK
                else:
                    out[clean(k)] = clean(v)
            return out
        return value

    field = "input" if perm.get("input") is not None else "detail"
    fields = {k: perm[k] for k in ("name", "title", "description", field) if k in perm}
    detail = json.dumps(clean(fields), ensure_ascii=False, indent=2)
    shown = {k: clean(parsed[k]) for k in ("title", "questions", "actions")}
    shown.update(id=parsed["id"], kind=parsed["kind"])
    questions = shown["questions"]
    actions = shown["actions"]
    reason = ""
    raw_actions = perm.get("actions")
    if any(obj.get(k) for obj in (perm, perm.get("detail"), perm.get("metadata"))
           if isinstance(obj, dict) for k in _TRUNCATION):
        clipped = True
    if clipped or len(detail) > 16384:
        reason = "내용이 잘려 확인할 수 없어요."
    elif perm["kind"] == "question":
        keys = {}
        for q in questions:
            for key in (q["question"], q["header"]):
                if not key.strip() or keys.setdefault(key, q["question"]) != q["question"]:
                    reason = "질문을 구분할 수 없어요."
        if not questions or len({q["question"] for q in questions}) != len(questions):
            reason = "질문 내용을 읽을 수 없어요."
    elif not _readable(perm, field):
        reason = "실행할 내용을 확인할 수 없어요."
    if perm["kind"] != "question" and raw_actions and (not isinstance(raw_actions, list) or len(actions) != len(raw_actions)
                          or any(not isinstance(a.get("label"), str) or not a["label"].strip()
                                 or a["label"] != b["label"] for a, b in zip(raw_actions, actions))):
        reason = "선택지 내용을 확인할 수 없어요."
        actions.clear()
    if len({a["id"] for a in actions}) != len(actions):
        actions.clear()
        reason = "선택지를 구분할 수 없어요."
    if masked:
        reason = "비밀 값 모양을 가려 전체 내용을 확인할 수 없어요."
    if len(detail) > 16384:
        shown["questions"] = []
    return dict(shown, detail=detail[:16384], fingerprint=fingerprint, masked=masked, blocked=reason)


def message(row: dict) -> dict | None:
    text = row["text"]
    if row["kind"] not in ("user_message", "assistant_message") or not text:
        return None
    shown = mask(text)
    return dict(kind=row["kind"], text=shown[:16384], masked=shown != text, truncated=len(shown) > 16384)
