"""직할 갈래의 앱 표시값. 조회 권한을 확인한 한 주제의 등록 순서와 Paseo 관측값만 받는다."""

from __future__ import annotations

import hashlib
import json
import re
import time
from dataclasses import dataclass
from datetime import datetime, timezone

from ..paseo.connector import PaseoConnector, PaseoUnavailable, message_origin
from ..paseo.hub import Unreadable, has_active_turn
from ..paseo.policy import is_agent_id
from .material import veil

INSTRUCTION_TAIL_LIMIT = 40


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
    next_turn_pending: bool = False
    instruction_source: str | None = None
    instructions_confirmed: bool = False
    instruction_history: tuple[tuple[str, str | None, bool], ...] = ()


@dataclass(frozen=True)
class SnapshotEvidence:
    """조회 순서와 공간을 대조하는 내부 근거. 공개 항목에는 쓰지 않는다."""

    server: str | None
    workspace: str | None
    updated: datetime | None
    matches: bool


def _utc(value):
    at = _instant(value)
    if at:
        return at.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")
    return None


def _instruction_history(conn, session, instructed_at, deadline):
    remaining = None if deadline is None else deadline - time.monotonic()
    if remaining is not None and remaining <= 0:
        return None
    try:
        entries = PaseoConnector._parent_entries(
            conn, session, INSTRUCTION_TAIL_LIMIT, strict=True, timeout=remaining,
            require_complete_tail=True)
    except (PaseoUnavailable, Unreadable):
        return None
    users = {}
    for entry in entries:
        item = entry.get("item")
        if not isinstance(item, dict) or item.get("type") != "user_message":
            continue
        seq, stamp = entry.get("seqStart"), _utc(entry.get("timestamp"))
        if type(seq) is not int or seq < 0 or seq in users or stamp is None:
            return None
        source = next((value for key in ("clientMessageId", "messageId")
                       if isinstance(value := item.get(key), str) and re.fullmatch(r"[A-Za-z0-9_.:-]{1,512}", value)), None)
        users[seq] = (stamp, source, message_origin(item) == "paseo")
    if not users or users[max(users)][0] != instructed_at:
        return None  # 해당 스냅숏의 마지막 사용자 글까지 읽었다는 근거가 없다.
    history, seen = [], set()
    for _, (stamp, source, direct) in sorted(users.items()):
        if source not in seen:
            history.append((stamp, source, direct))
            if source:
                seen.add(source)
    return tuple(history)


def observe(port, session, root, *, evidence=None, deadline=None, may_read_history=None):
    """담당 번호와 폴더를 대조한 뒤 지시 번호에 필요한 최근 상위 기록만 확인한다."""
    if not is_agent_id(session):
        return None

    def read(conn):
        agent = PaseoConnector._fetch_agent(conn, session)
        if not agent:
            return None, None, None
        info = getattr(conn, "server_info", None)
        workspace = agent.get("workspaceId")
        server = info.get("serverId") if isinstance(info, dict) else None
        proof = SnapshotEvidence(
            server if isinstance(server, str) and server.strip() else None,
            workspace if isinstance(workspace, str) and workspace.strip() else None,
            _instant(agent.get("updatedAt")), agent.get("id") == session and agent.get("cwd") == root)
        history = None
        if (proof.matches and not agent.get("archivedAt") and not agent.get("providerUnavailable")
                and agent.get("status") in ("running", "idle", "error", "initializing")
                and (stamp := _utc(agent.get("lastUserMessageAt")))
                and (may_read_history is None or may_read_history(proof))):
            history = _instruction_history(conn, session, stamp, deadline)
        return agent, proof, history

    try:
        agent, proof, history = port._read(read)
    except PaseoUnavailable:
        return None
    if not agent:
        return None
    if evidence is not None:
        evidence[session, root] = proof
    if not proof.matches or agent.get("archivedAt") or agent.get("providerUnavailable"):
        return None
    status, pending = agent.get("status"), agent.get("pendingPermissions")
    if status not in ("running", "idle", "error", "initializing") or not isinstance(pending, list):
        return None
    turn = agent.get("activeTurn")
    if turn is not None and not isinstance(turn, dict):
        return None
    active = has_active_turn(turn)
    queued = agent.get("nextTurnPending", False)
    if type(queued) is not bool:
        return None
    finished = (status == "idle" and turn is None and not queued
                and agent.get("requiresAttention") is True and agent.get("attentionReason") == "finished")
    if history is None:
        instructed, source = _utc(agent.get("lastUserMessageAt")), None
    else:
        instructed, source = next(((stamp, number) for stamp, number, direct in reversed(history) if direct), (None, None))
    return Observation(status, pending=bool(pending), model=agent.get("model"),
                       reasoning=agent.get("effectiveThinkingOptionId") or agent.get("thinkingOptionId"),
                       started_at=_utc(turn.get("startedAt")) if active else None,
                       has_active_turn=active, next_turn_pending=queued,
                       finished_at=_utc(agent.get("attentionTimestamp")) if finished else None,
                       instructed_at=instructed, instruction_source=source, instructions_confirmed=history is not None,
                       instruction_history=history or ())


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


def instruction_id(key, session, source):
    scope = json.dumps([key, session, source], separators=(",", ":")).encode()
    return "ins_" + hashlib.sha256(scope).hexdigest()


def _instruction_fields(key, row, observations, previous):
    observed = []
    for session in (row["implementation"], row.get("verification")):
        agent = observations.get(session)
        if agent and (at := _instant(agent.instructed_at)):
            observed.append((at, session, agent))
    if not observed:
        return {}

    instant = max(at for at, _, _ in observed)
    current = [(session, agent) for at, session, agent in observed if at == instant]
    earlier = _instant(previous.get("instructed_at")) if previous else None
    if earlier and instant < earlier and (previous.get("instruction_id") or not all(
            agent.instructions_confirmed for _, agent in current)):
        return {name: previous[name] for name in ("instructed_at", "instruction_id") if name in previous}

    fields = {"instructed_at": instant.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")}
    if len(current) == 1:
        session, agent = current[0]
        if agent.instruction_source:
            fields["instruction_id"] = instruction_id(key, session, agent.instruction_source)
    return fields


def public_item(key, row, observations, previous=None):
    build = observations.get(row["implementation"])
    review = observations.get(row["verification"]) if row.get("verification") else None
    if row["state"] not in ("open", "closed"):
        return None
    agents = [agent for agent in (review, build) if agent is not None]
    active = next((agent for agent in agents if agent.status == "running" and agent.has_active_turn), None)
    result = dict(id=key, title=_public(row, row["title"]))
    if row["state"] == "closed":
        result["state"] = "done"
    elif any(agent.pending or agent.status == "error" for agent in agents):
        result["state"] = "blocked"
    elif active:
        result["state"] = "working"
        if active is review:
            result["phase"] = "reviewing"
        elif not row.get("verification"):
            result["phase"] = "building"
        if _instant(active.started_at):
            result["started_at"] = active.started_at
    elif build and (not row.get("verification") or review) and all(
        a.status in ("idle", "initializing") or (a.status == "running" and a.next_turn_pending)
        for a in agents
    ):
        result["state"] = "waiting"
    else:
        return None

    result.update(_instruction_fields(key, row, observations, previous))

    if not active and previous and all(result.get(k) == previous.get(k) for k in ("instructed_at", "instruction_id")):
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
