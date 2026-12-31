"""직할 갈래의 앱 표시값. 조회 권한을 확인한 한 주제의 등록 순서와 Paseo 관측값만 받는다."""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from datetime import datetime, timezone

from ..paseo.connector import PaseoConnector, PaseoUnavailable
from ..paseo.policy import is_agent_id
from .material import veil


@dataclass(frozen=True)
class Observation:
    """현재 담당의 관측값. 차례 종료 알림은 마지막 담당을 고를 때만 쓴다."""

    status: str
    pending: bool = False
    has_active_turn: bool = False
    model: str | None = None
    reasoning: str | None = None
    started_at: str | None = None
    finished_at: str | None = None
    instructed_at: str | None = None


def _utc(value):
    at = _instant(value)
    if at:
        return at.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
    return None


def observe(port, session, root):
    """담당 번호와 작업 폴더를 모두 대조한다. 대화 본문과 보고는 조회하지 않는다."""
    if not is_agent_id(session):
        return None
    try:
        agent = port._read(lambda conn: PaseoConnector._fetch_agent(conn, session))
    except PaseoUnavailable:
        return None
    if (not agent or agent.get("id") != session or agent.get("cwd") != root
            or agent.get("archivedAt") or agent.get("providerUnavailable")):
        return None
    status, pending = agent.get("status"), agent.get("pendingPermissions")
    if status not in ("running", "idle", "error", "closed", "initializing") or not isinstance(pending, list):
        return None
    turn = agent.get("activeTurn")
    turn_id = turn.get("turnId") if isinstance(turn, dict) else None
    finished = (status in ("idle", "closed") and turn is None and not agent.get("nextTurnPending")
                and agent.get("requiresAttention") is True and agent.get("attentionReason") == "finished")
    return Observation(status, pending=bool(pending), model=agent.get("model"),
                       reasoning=agent.get("effectiveThinkingOptionId") or agent.get("thinkingOptionId"),
                       started_at=_utc(turn.get("startedAt")) if isinstance(turn, dict) else None,
                       has_active_turn=isinstance(turn_id, str) and bool(turn_id.strip()),
                       finished_at=_utc(agent.get("attentionTimestamp")) if finished else None,
                       instructed_at=_utc(agent.get("lastUserMessageAt")))


def _instant(value):
    if isinstance(value, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}T[0-9:.]+(?:Z|[+-]\d{2}:\d{2})", value):
        try:
            parsed = datetime.fromisoformat(value)
        except ValueError:
            return None
        if parsed.tzinfo is not None:
            return parsed
    return None


def _last(agents):
    # 종료 알림을 이미 읽었으면 마지막 지시 시각으로 표시할 담당만 고른다.
    seen = []
    for agent in agents:
        times = [at for value in (agent.finished_at, agent.instructed_at) if (at := _instant(value))]
        if times:
            seen.append((max(times), agent))
    if not seen or (len(seen) == 2 and seen[0][0] == seen[1][0]):
        return None
    return max(seen, key=lambda pair: pair[0])[1]


def _public(row, text):
    checkout = row["checkout"]
    for value in (row["implementation"], row.get("verification"), checkout["root"], checkout["branch"]):
        if value:
            text = re.sub(re.escape(value), "[가림]", text, flags=re.IGNORECASE)
    return veil(re.sub(r"(?i)[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", "[가림]", text))[0]


def _label(row, value):
    if (isinstance(value, str) and re.fullmatch(r"[\w.+-][\w. +()-]{0,99}", value)
            and _public(row, value) == value):
        return value
    return None


def _model(name):
    opus = re.fullmatch(r"claude-opus-(\d+)[.-](\d+)", name)
    if opus:
        return f"Opus {opus[1]}.{opus[2]}"
    astra = re.fullmatch(r"gpt-(\d+\.\d+)-astra", name)
    return f"Astra {astra[1]}" if astra else name


def public_item(key, row, observations, previous=None):
    build = observations.get(row["implementation"])
    review = observations.get(row["verification"]) if row.get("verification") else None
    if row["state"] not in ("open", "closed"):
        return None
    agents = [agent for agent in (review, build) if agent is not None]
    active = next((agent for agent in agents if agent.status == "running"), None)
    result = dict(id=key, title=_public(row, row["title"]))
    if row["state"] == "closed":
        result["state"] = "done"
    elif any(agent.pending or agent.status == "error" for agent in agents):
        result["state"] = "blocked"
    elif active:
        result["state"] = "working"
        # 다음 차례를 기다릴 때도 running이다. 종료 알림으로 검증 완료를 알 수는 없다.
        if active is review and review.has_active_turn:
            result["phase"] = "reviewing"
        elif not row.get("verification"):
            result["phase"] = "building"
        if _instant(active.started_at):
            result["started_at"] = active.started_at
    elif build and (not row.get("verification") or review) and all(a.status in ("idle", "closed", "initializing") for a in agents):
        result["state"] = "waiting"
    else:
        return None

    times = [at for a in agents if (at := _instant(a.instructed_at))]
    if times:
        result["instructed_at"] = max(times).astimezone(timezone.utc).isoformat().replace("+00:00", "Z")

    if not active and previous and result.get("instructed_at") == previous.get("instructed_at"):
        # 쉬는 동안 모델 설정만 바뀌어도 표시에는 마지막으로 일할 때 관측한 값을 유지한다.
        result.update({k: previous[k] for k in ("model", "reasoning") if k in previous})
        return result
    source = active or _last(agents)
    if source:
        model = source.model.removesuffix("[1m]").rstrip() if isinstance(source.model, str) else None
        if name := _label(row, model):
            result["model"] = _model(name)
        if reasoning := _label(row, source.reasoning):
            result["reasoning"] = reasoning
    return result


def latest_batch(rows):
    if not rows:
        return {}
    batch = rows[next(reversed(rows))].get("batch")
    return {key: row for key, row in rows.items() if row.get("batch") == batch}


def payload(items):
    if not items:
        return None
    public = json.dumps(items, sort_keys=True, separators=(",", ":")).encode()
    return dict(revision=hashlib.sha256(public).hexdigest(), items=items)
