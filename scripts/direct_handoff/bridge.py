"""Validate Paseo-shaped source records supplied by an isolated session double.

The caller supplies a session factory. This module has no transport or
environment discovery. The runner owns plan authorization and durable claims.
"""
from __future__ import annotations

from contextlib import contextmanager
from datetime import datetime, timedelta
import hashlib
import json
import math
import os
from pathlib import Path
import re
import stat
import threading
import time
import uuid


_IDS = ("task", "lane", "stage", "revision", "agent", "workspace", "cwd", "request_id")
_LIMIT = 1000
_RPC_SECONDS = 5
_OTHER_TRIGGERS = {"heartbeat", "agent_message", "agent_finished", "agent_errored",
                   "agent_needs_permission", "agent_closed"}
# Free text can veto a handoff, never authorize one or supply the next prompt.
_CONTROL = re.compile(
    r"[?？]|<paseo-workflow>|(?:승인|답변|확인|입력)\s*(?:요청|필요|대기|을 기다)"
    r"|(?:^|\n)\s*(?:질문|중지|중단|이관|종료|보류|취소|stop|cancel|transfer|terminate|question)\b"
    r"|\b(?:needs? input|awaiting approval|approval (?:required|pending|requested))\b", re.I)


class _Rejected(ValueError):
    """Only bridge-defined checks may select a public diagnostic."""

    def __init__(self, reason):
        super().__init__(reason)
        self.code = {
            "control item": "control_item", "old attention": "old_attention",
            "busy or pending": "busy_or_pending", "attention": "attention",
            "queue": "queue", "permissions": "permissions", "control": "control",
            "history": "history", "order": "history_order", "command": "command",
            "new command": "new_command", "command changed": "command_changed",
            "mixed turns": "mixed_turns", "another turn": "another_turn",
            "unbound clock skew": "unbound_clock_skew", "timeline epoch": "timeline_epoch",
            "previous snapshot": "previous_snapshot",
        }.get(reason, "check_failed")


def _require(ok, reason):
    if not ok:
        raise _Rejected(reason)


def _object(pairs):
    value = dict(pairs)
    _require(len(value) == len(pairs), "duplicate field")
    return value


def _remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise TimeoutError
    return seconds


def _identity(plan):
    ids = {k: plan[k] for k in _IDS}
    _require(all(isinstance(v, str) and v.strip() for v in ids.values())
             and plan["enabled"] is True and len(ids["request_id"]) <= 512
             and str(uuid.UUID(ids["agent"])) == ids["agent"]
             and Path(ids["cwd"]).is_absolute() and Path(ids["cwd"]).is_dir(), "plan")
    if "previous_snapshot_sha256" in plan:
        pin = plan["previous_snapshot_sha256"]
        prior = plan.get("previous_request_id")
        _require(isinstance(pin, str) and re.fullmatch(r"[0-9a-f]{64}", pin)
                 and isinstance(prior, str) and prior.strip() and prior != ids["request_id"]
                 and "assigned" not in plan, "previous snapshot")
    for flag in ("blocked", "approval", "question", "stop", "transfer", "closed",
                 "paused", "cancelled", "needs_input", "requires_approval", "handoff",
                 "stopped", "terminate", "ended"):
        _require(plan.get(flag, False) is False, "control")
    return ids


def _instant(value):
    stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
    _require(stamp.tzinfo is not None, "timestamp")
    return stamp


def _time(value):
    return _instant(value).timestamp()


def _agent_state(agent, plan):
    _require(agent["id"] == plan["agent"] and agent["workspaceId"] == plan["workspace"]
             and agent["cwd"] == plan["cwd"] and agent.get("archivedAt") is None
             and agent.get("providerUnavailable", False) is False, "agent")
    idle = agent["status"] == "idle"
    background = agent.get("backgroundWork", {"count": 0})
    running = background.get("runningCount", background["count"])
    _require(agent["status"] in ("idle", "running") and agent["pendingPermissions"] == []
             and agent.get("nextTurnPending", False) is False and type(agent["waitingOn"]) is int
             and agent["waitingOn"] == 0 and agent.get("localWaitingOn", 0) == 0
             and type(running) is int and running == 0
             and agent.get("lastError") is None, "busy or pending")
    attention = agent["requiresAttention"]
    _require((attention is False and agent["attentionReason"] is None)
             or (idle and attention is True and agent["attentionReason"] == "finished"),
             "attention")
    turn = agent["activeTurn"]
    if idle:
        _require(turn is None, "still active")
    else:
        _require(isinstance(turn["turnId"], str) and turn["turnId"].strip(), "no active turn")
    return idle, attention, turn


def _inspect(session, plan):
    """Check queue separately. waitingOn counts background work and subscriptions."""
    aid, workspace = plan["agent"], plan["workspace"]
    origin = {}
    if "origin" in plan:
        scope = session.assignment(aid)
        origin = {key: scope[key] for key in ("session_id", "generation")}
        _require(dict(origin, server_id=session.server) == plan["origin"], "assignment")
    ws = session.request("fetch_workspace", workspaceId=workspace)["workspace"]
    _require(ws["id"] == workspace and ws["workspaceDirectory"] == plan["cwd"]
             and ws["status"] in ("running", "attention", "done")
             and ws.get("setupStatus") in (None, "completed")
             and ws.get("archivedAt") is None and ws.get("archivingAt") is None, "workspace")
    queue = session.request("agent.queue.sync", args={"agentId": aid})
    sync = queue["sync"]
    _require(sync["mode"] == "snapshot" and sync.get("hasOlder", False) is False
             and sync.get("hasNewer", False) is False and queue.get("delta") is None
             and queue["snapshot"]["items"] == [] and queue["snapshot"]["meta"]["held"] is False,
             "queue")
    reply = session.request("fetch_agent_timeline", agentId=aid, direction="tail", limit=_LIMIT)
    # Synthetic observations also use nonnegative integers. Preserve identity and type.
    epoch = reply["epoch"]
    _require((type(epoch) is str and epoch.strip()) or (type(epoch) is int and epoch >= 0),
             "timeline epoch")
    agent = reply["agent"]
    idle, attention, turn = _agent_state(agent, plan)
    rows = reply["entries"]
    _require(reply["agentId"] == aid and reply["direction"] == "tail"
             and isinstance(rows, list) and len(rows) <= _LIMIT
             and reply["gap"] is False and reply["reset"] is False
             and reply["staleCursor"] is False and reply["hasNewer"] is False,
             "history")
    seq, stamp, command = -1, 0, None
    commands = set()
    for i, row in enumerate(rows):
        current = _time(row["timestamp"])
        _require(type(row["seqStart"]) is int and type(row["seqEnd"]) is int
                 and seq < row["seqStart"] <= row["seqEnd"] and current >= stamp, "order")
        seq, stamp = row["seqEnd"], current
        if row["item"]["type"] == "user_message":
            item = row["item"]
            rid = item.get("clientMessageId") or item["messageId"]
            _require(item.get("messageId", rid) == rid, "conflicting message ids")
            _require(isinstance(rid, str) and rid.strip() and rid not in commands, "ambiguous id")
            commands.add(rid)
            command = i
    if command is None:
        _require("previous_snapshot_sha256" not in plan, "previous snapshot")
        _require(idle and not attention and not rows and reply["hasOlder"] is False
                 and agent["lastUserMessageAt"] is None,
                 "no command")
        return dict(idle=True, request_id=None, executed=False, finished=False,
                    server_id=session.server, **origin)

    entry = rows[command]
    user = entry["item"]
    rid = user.get("clientMessageId") or user["messageId"]
    _require(isinstance(user["text"], str) and user["text"].strip() and not user.get("images")
             and (rid == plan["request_id"] or plan["request_id"] not in commands), "command")
    # Cards may carry no turn ID and arrive after the completion attention.
    finished = False
    for row in rows[command + 1:]:
        item = row["item"]
        kind = item["type"]
        # Never classify a question, plugin card, interruption or unknown row as completion.
        _require(kind in ("assistant_message", "reasoning", "tool_call"), "control item")
        if kind == "tool_call":
            _require(item["name"] not in _OTHER_TRIGGERS, "another trigger")
            _require(item["status"] == "completed" or
                     (not idle and item["status"] == "running"), "tool status")
        else:
            _require(isinstance(item["text"], str) and item["text"].strip(), "empty output")
            if kind == "assistant_message":
                _require(not _CONTROL.search(item["text"]), "control item")
        finished = idle and kind == "assistant_message"

    command_at = _instant(entry["timestamp"])
    last = _instant(agent["lastUserMessageAt"])
    turn_ids = {row["turnId"] for row in rows[command:] if "turnId" in row}
    _require(len(turn_ids) <= 1 and all(isinstance(t, str) and t.strip() for t in turn_ids),
             "mixed turns")
    turn_id = next(iter(turn_ids), None)
    start = None
    if not idle:
        _require(turn_id is None or turn_id == turn["turnId"], "another turn")
        if turn["startedAt"] is None:
            _require(entry.get("turnId") == turn["turnId"], "unbound turn")
        else:
            start = _instant(turn["startedAt"])
        turn_id = turn["turnId"]
    pinned = "previous_snapshot_sha256" in plan and rid != plan["request_id"]
    skew = last != command_at or (start is not None and start < command_at)
    if skew:
        # Only the observed adjacent millisecond ticks, with explicit binding.
        tick = timedelta(milliseconds=1)
        _require(last - command_at in (timedelta(0), tick)
                 or (pinned and last - command_at == 4 * tick), "new command")
        _require(idle or (start is not None and (start >= command_at or start - command_at == -tick)),
                 "another turn")
        # A different request must match a verified completion in _target.
        _require((idle and rid != plan["request_id"]) or
                 (rid == plan["request_id"] and user["text"] == plan["prompt"]), "command")
    # Keep the same evidence on idle, when startedAt is no longer available.
    tail = rows[command:]
    bound = (user.get("clientMessageId", rid) == rid
             and turn_id is not None and (not idle or len(tail) > 1)
             and all(row.get("turnId") != turn_id for row in rows[:command])
             and all(row.get("turnId") == turn_id for row in tail)
             and all(b["seqStart"] == a["seqEnd"] + 1 for a, b in zip(tail, tail[1:])))
    if rid == plan["request_id"] and "prompt" in plan:
        _require(user["text"] == plan["prompt"], "command changed")

    if attention:
        _require(_time(agent["attentionTimestamp"]) >= stamp, "old attention")
    # Retain the same evidence for an earlier verified completion so a new
    # pin cannot override a conflicting in-memory observation.
    digest = None
    if (finished and attention and bound and command == 0 and len(rows) == 2
            and reply.get("hasOlder") is False):
        data = [session.server, aid, workspace, plan["cwd"], epoch, agent["lastUserMessageAt"],
                agent["attentionTimestamp"], rows]
        digest = hashlib.sha256(json.dumps(data, sort_keys=True, separators=(",", ":"),
                                           ensure_ascii=False, allow_nan=False).encode()).hexdigest()
    if pinned:
        _require(rid == plan["previous_request_id"] and digest is not None
                 and digest == plan["previous_snapshot_sha256"], "previous snapshot")
    state = dict(idle=idle, request_id=rid, executed=not idle, finished=finished,
                 server_id=session.server, epoch=epoch, turn_id=turn_id,
                 command_at=entry["timestamp"], last_at=rows[-1]["timestamp"], seq=seq, **origin)
    _require(not skew or bound, "unbound clock skew")
    if bound:
        state["_binding"] = (last, turn_id, user["text"], user.get("clientMessageId"),
                             user.get("messageId"), plan["workspace"], plan["cwd"])
        state["_sequence"] = tuple((r["seqStart"], r["seqEnd"], r["timestamp"],
                                    r["item"]["type"]) for r in tail)
        if "origin" in plan and entry.get("turnId") == turn_id:
            state["source_entry"] = dict(
                turnId=turn_id, timestamp=entry["timestamp"],
                item={name: user[name] for name in ("type", "messageId", "clientMessageId")
                      if name in user},
            )
    if skew:
        state["_clock"] = True
    if digest is not None:
        state["_snapshot"] = digest
    return state


@contextmanager
def _file(name):
    """Pin an approved regular file while reading it, rejecting links and replacements."""
    path = Path(name)
    _require(path.is_absolute() and path.resolve(strict=True) == path, "path")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
        before = os.fstat(stream.fileno())
        _require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1, "not a regular file")
        yield stream, before
        after = path.lstat()
        _require(os.path.samestat(before, after) and before.st_ctime_ns == after.st_ctime_ns
                 and before.st_mtime_ns == after.st_mtime_ns, "file changed")


def _result(plan, state, deadline):
    ids = _identity(plan)
    _require(plan["result_path"] != plan["artifact_path"], "same path")
    with _file(plan["result_path"]) as (stream, info):
        # The daemon timestamps timeline rows at millisecond precision.
        _require(info.st_size <= 65536 and _time(state["command_at"]) <= info.st_mtime
                 <= _time(state["last_at"]) + 0.001, "result outside turn")
        data = json.loads(stream.read(65537).decode(), object_pairs_hook=_object)
        _require(set(ids) <= data.keys() <= set(ids) | {"finished", "outcome", "digest",
                                                        "blocked", "verified"}
                 and all(data[k] == v for k, v in ids.items())
                 and data["finished"] is True and data["blocked"] is False
                 and data.get("verified", True) is True
                 and data["outcome"] in ("done", "pass", "fail"), "result")
        digest = hashlib.sha256()
        with _file(plan["artifact_path"]) as (artifact, meta):
            left = meta.st_size
            while left:
                _remaining(deadline)
                chunk = artifact.read(min(left, 1024 * 1024))
                _require(chunk, "artifact truncated")
                digest.update(chunk)
                left -= len(chunk)
        _require(digest.hexdigest() == data["digest"], "digest")
    return dict(data, verified=True)


_INVALID = (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError, RuntimeError)


class Paseo:
    """A single runner's local bridge. Across restarts the runner must use Ledger."""

    def __init__(self, session_factory):
        self._connect = session_factory
        self._attempts = set()
        self._lock = threading.Lock()
        self._completed = {}
        self._sources = {}

    def _target(self, plan, state):
        if not state["idle"]:
            return False
        rid = state["request_id"]
        previous = self._completed.get((plan["task"], plan["agent"]))
        if "previous_snapshot_sha256" in plan:
            return (rid is not None and rid != plan["request_id"] and state["finished"]
                    and rid == plan["previous_request_id"]
                    and state.get("_snapshot") == plan["previous_snapshot_sha256"]
                    and (previous is None or previous == state))
        if rid is None:
            # Empty history cannot establish a first assignment when a prior turn is known.
            return previous is None and plan.get("previous_request_id") is None
        if state.get("_clock") or (previous and previous.get("_clock")):
            return (state["finished"] and rid != plan["request_id"] and state == previous
                    and plan.get("previous_request_id", rid) == rid)
        return (state["finished"] and rid != plan["request_id"]
                and (rid == plan.get("previous_request_id") or state == previous))

    def snapshot(self, plan):
        try:
            _identity(plan)
            with self._connect(time.monotonic() + _RPC_SECONDS) as session:
                state = _inspect(session, plan)
            matched = state["request_id"] == plan["request_id"] or self._target(plan, state)
            _require(matched, "command")
            public = {k: v for k, v in state.items() if not k.startswith("_")}
            return dict(public, matched=True, blocked=False)
        except _Rejected as exc:
            return dict(idle=False, matched=False, blocked=True, reason=exc.code)
        except _INVALID:
            return dict(idle=False, matched=False, blocked=True, reason="invalid_response")

    def wait(self, plan, timeout):
        """Replay the current turn even if its idle notification was already consumed."""
        try:
            _identity(plan)
            _require(type(timeout) in (float, int) and math.isfinite(timeout)
                     and 0 < timeout <= 86400, "timeout")
            deadline = time.monotonic() + timeout
            with self._connect(min(deadline, time.monotonic() + _RPC_SECONDS)) as session:
                state = _inspect(session, plan)
                if state["request_id"] != plan["request_id"]:
                    return None
                if not state["idle"]:
                    # One bounded registration per running turn. The daemon's
                    # lastMessage is never used as an instruction or a verdict.
                    session.deadline = deadline
                    wake = session.request("wait_for_finish", agentId=plan["agent"],
                                           timeoutMs=max(1, int(_remaining(deadline) * 1000)))
                    _require(wake["status"] == "idle" and _agent_state(wake["final"], plan)[0],
                             "no idle event")
                    active = state
                    session.deadline = min(deadline, time.monotonic() + _RPC_SECONDS)
                    state = _inspect(session, plan)
                    if "_clock" in active or "_clock" in state:
                        prefix = active["_sequence"]
                        _require(state["_binding"] == active["_binding"]
                                 and state["_sequence"][:len(prefix)] == prefix, "clock changed")
                    _require(all(state[k] == active[k] for k in ("request_id", "epoch", "command_at"))
                             and state["turn_id"] in (None, active["turn_id"]), "turn changed")
                if not state["finished"]:
                    return None
                event = _result(plan, state, deadline)
                _require(_inspect(session, plan) == state, "turn changed")
                self._completed[plan["task"], plan["agent"]] = state
                self._sources[plan["task"]] = (plan.copy(), state, event.copy())
                return event
        except _INVALID:
            return None

    def send(self, plan, *, verify_reservation=None):
        """Send the pinned prompt through the synthetic session's guarded effect."""
        result = dict(state="unsent", request_id=None)
        try:
            ids = _identity(plan)
            prompt = plan["prompt"]
            _require(isinstance(prompt, str) and prompt.strip() and len(prompt) <= 65536, "prompt")
            rid = ids["request_id"]
            deadline = time.monotonic() + _RPC_SECONDS
            with self._connect(deadline, sending=True) as session:
                source = self._sources.get(ids["task"])
                if source is not None:
                    prior, state, event = source
                    _require(_result(prior, state, deadline) == event
                             and _inspect(session, prior) == state, "source changed")
                if not self._target(plan, _inspect(session, plan)):
                    return result
                with self._lock:
                    key = (ids["agent"], rid)
                    if key in self._attempts:
                        return dict(state="unknown", request_id=rid)
                    self._attempts.add(key)
                result.update(state="unknown", request_id=rid)
                args = dict(agentId=ids["agent"], text=prompt, messageId=rid,
                            activeTurnBehavior="queue")
                if "origin" in plan:
                    guarded_send = getattr(session, "send_if_current", None)
                    if not callable(guarded_send) or not callable(verify_reservation):
                        return dict(state="unsent", request_id=None)
                    # The synthetic recipient compares its current assignment at
                    # the effect boundary and checks the runner's reservation there.
                    receipt = guarded_send(plan["origin"], verify_reservation, **args)
                    if receipt is None:
                        return dict(state="unsent", request_id=None)
                else:
                    receipt = session.request("send_agent_message", **args)
                if (receipt["agentId"] == ids["agent"] and receipt["accepted"] is True
                        and receipt["error"] is None and receipt["messageId"] == rid
                        and receipt.get("activeTurnBehavior", "queue") == "queue"):
                    result.update(state="accepted", native_receipt={
                        key: receipt[key] for key in
                        ("agentId", "messageId", "accepted", "error", "activeTurnBehavior")
                        if key in receipt
                    })
        except _INVALID:
            return result
        return result

    def started(self, plan):
        state = self.snapshot(plan)
        if state["blocked"] or state["request_id"] != plan["request_id"]:
            return False
        return state["executed"] or (state["finished"] and self.wait(plan, _RPC_SECONDS) is not None)
