"""Read already collected Paseo and runner records into N10 evidence."""

import json
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Literal

if __package__:
    from .decision import Assignment, EventOrder, Evidence, Origin, Work, WorkKey, assess
else:
    from decision import Assignment, EventOrder, Evidence, Origin, Work, WorkKey, assess


@dataclass(frozen=True)
class PaseoBinding:
    """Independently verified scope of the supplied records.

    The resolver must bind the native records to this runner reservation and
    pinned plan, including the observed session and assignment generation.
    The runner rows do not by themselves establish that scope.
    """

    ledger_key: str
    plan_sha256: str
    server_id: str
    agent_id: str
    session_id: str
    generation: str


@dataclass(frozen=True)
class PaseoOrigin(Origin):
    epoch: str | int | None = None
    command_at: str | None = None


class PaseoEvidenceError(ValueError):
    """Unusable source evidence. Report its state without dropping the record."""

    def __init__(self, state: Literal["evidence_unverified", "evidence_conflict"]):
        super().__init__(state)
        self.state = state


def _object(value: object) -> Mapping[str, object]:
    if not isinstance(value, Mapping):
        raise PaseoEvidenceError("evidence_unverified")
    return value


def _identifier(value: object) -> str:
    if not isinstance(value, str) or not value.strip() or "\x00" in value:
        raise PaseoEvidenceError("evidence_unverified")
    return value


def _match_id(actual: object, expected: object) -> str:
    actual_id = _identifier(actual)
    if actual_id != _identifier(expected):
        raise PaseoEvidenceError("evidence_conflict")
    return actual_id


def _assignment(work: Work, binding: PaseoBinding) -> Assignment:
    target = work.successor
    if target is None:
        raise PaseoEvidenceError("evidence_unverified")
    _match_id(binding.server_id, target.key.server)
    _match_id(binding.agent_id, target.recipient)
    _match_id(binding.session_id, target.session_id)
    _match_id(binding.generation, target.generation)
    return target


def _receipt_turn(receipt: object, user_entry: object, agent_id: str,
                  request_id: str) -> tuple[str | None, str | None]:
    reply = _object(receipt)
    _match_id(reply.get("agentId"), agent_id)
    _match_id(reply.get("messageId"), request_id)
    if "accepted" not in reply or "error" not in reply:
        raise PaseoEvidenceError("evidence_unverified")
    if (reply["accepted"] is not True or reply["error"] is not None
            or reply.get("activeTurnBehavior", "queue") != "queue"):
        raise PaseoEvidenceError("evidence_conflict")
    if user_entry is None:
        return None, None

    entry = _object(user_entry)
    item = _object(entry.get("item"))
    _match_id(item.get("type"), "user_message")
    ids = [item[name] for name in ("messageId", "clientMessageId") if item.get(name) is not None]
    if not ids:
        raise PaseoEvidenceError("evidence_unverified")
    for value in ids:
        _match_id(value, request_id)
    turn = entry.get("turnId")
    if turn is None:
        return None, None
    return _identifier(turn), _identifier(entry.get("timestamp"))


def _epoch(value: object) -> str | int:
    if type(value) is int and value >= 0:
        return value
    return _identifier(value)


def _start_turn(detail: Mapping[str, object], snapshot: object,
                server_id: str, request_id: str) -> tuple[str, str | int, str]:
    view = _object(snapshot)
    _match_id(view.get("server_id"), server_id)
    _match_id(view.get("request_id"), request_id)
    flags = (view.get("idle"), view.get("executed"), view.get("finished"))
    if (view.get("matched") is not True or view.get("blocked") is not False
            or not all(type(flag) is bool for flag in flags)
            or flags not in ((False, True, False), (True, False, True))):
        raise PaseoEvidenceError("evidence_unverified")

    epoch = _epoch(view.get("epoch"))
    turn = _identifier(view.get("turn_id"))
    command_at = _identifier(view.get("command_at"))
    if "v1_turn_id" not in detail and "observation" not in detail:
        raise PaseoEvidenceError("evidence_unverified")
    if "v1_turn_id" in detail:
        _match_id(detail["v1_turn_id"], turn)
    if "observation" in detail:
        observed = _object(detail["observation"])
        if type(observed.get("version")) is not int or observed["version"] != 1:
            raise PaseoEvidenceError("evidence_unverified")
        _match_id(observed.get("turn_id"), turn)
        _match_id(observed.get("command_at"), command_at)
        recorded_epoch = observed.get("epoch")
        if type(recorded_epoch) is not int or recorded_epoch < 0:
            raise PaseoEvidenceError("evidence_unverified")
        if recorded_epoch != epoch:
            raise PaseoEvidenceError("evidence_conflict")
    return turn, epoch, command_at


def adapt(work: Work, *, row: Mapping[str, object], binding: PaseoBinding | None,
          seq: int | None, order: EventOrder | None, receipt: Mapping[str, object] | None = None,
          user_entry: Mapping[str, object] | None = None, entry_epoch: int | str | None = None,
          snapshot: Mapping[str, object] | None = None) -> Evidence:
    """Convert one provenance-bound accepted or started runner row for assess.

    Supply seq and order from an independently correlated common causal ledger.
    A runner trace counter, bridge timeline sequence, timestamp or read order
    cannot supply that position. Use the same work for assess. The reservation
    and pinned plan identify the admission after checking the native request.
    Supply the native RPC acknowledgement and its user entry with the original
    timeline epoch. Start uses the separately recorded turn and requires the
    work's recorded attempt position.
    """
    if binding is None or type(seq) is not int or seq <= 0:
        raise PaseoEvidenceError("evidence_unverified")
    assignment = _assignment(work, binding)
    row = _object(row)
    ledger_key = _match_id(row.get("key"), binding.ledger_key)
    detail = _object(row.get("detail"))
    pin = _match_id(detail.get("plan_sha256"), binding.plan_sha256)
    request = _match_id(detail.get("request_id"), assignment.request_id)
    state = row.get("state")
    if state == "accepted":
        turn, command_at = _receipt_turn(receipt, user_entry, binding.agent_id, request)
        epoch = _epoch(entry_epoch) if turn is not None else None
    elif state == "started":
        attempt = work.last_attempt_seq
        if type(attempt) is not int or attempt <= 0:
            raise PaseoEvidenceError("evidence_unverified")
        turn, epoch, command_at = _start_turn(detail, snapshot, binding.server_id, request)
    else:
        raise PaseoEvidenceError("evidence_unverified")

    # The common decision compares an integer for equality. Encode the native
    # epoch and command timestamp losslessly, keeping their raw values as well.
    execution = None
    if epoch is not None:
        execution = int.from_bytes(json.dumps([epoch, command_at]).encode("ascii"), "big")
    origin = PaseoOrigin(json.dumps([ledger_key, pin]), binding.session_id, binding.agent_id,
                         binding.generation, request, turn, execution, epoch, command_at)
    return Evidence(state, assignment, seq, order, origin)


@dataclass(frozen=True)
class _Scope:
    binding: PaseoBinding
    target: Assignment
    ready: int
    attempt: int
    order: EventOrder

    @classmethod
    def from_work(cls, work: Work, binding: PaseoBinding) -> "_Scope":
        target = _assignment(work, binding)
        ready, attempt, order = work.ready_seq, work.last_attempt_seq, work.order
        if (type(ready) is not int or type(attempt) is not int or not 0 < ready < attempt
                or order is None or order.basis != "causal"):
            raise PaseoEvidenceError("evidence_unverified")
        if target.key != work.key:
            raise PaseoEvidenceError("evidence_conflict")
        _identifier(order.timeline)
        _identifier(binding.ledger_key)
        _identifier(binding.plan_sha256)
        return cls(binding, target, ready, attempt, order)

    def check_position(self, seq: int | None, order: EventOrder | None) -> None:
        if type(seq) is not int or order != self.order:
            raise PaseoEvidenceError("evidence_unverified")
        if seq <= self.attempt:
            raise PaseoEvidenceError("evidence_conflict")


@dataclass(frozen=True)
class _Capture:
    scope: _Scope
    fields: Mapping[str, object]


def _fields(value: object, *names: str) -> dict[str, object]:
    source = _object(value)
    return {name: source[name] for name in names if name in source}


def _runner_fields(row: Mapping[str, object], state: str) -> dict[str, object]:
    if row.get("state") != state:
        raise PaseoEvidenceError("evidence_unverified")
    source = _object(row.get("detail"))
    detail = _fields(source, "request_id", "plan_sha256")
    if state == "started":
        detail.update(_fields(source, "v1_turn_id"))
        if "observation" in source:
            detail["observation"] = _fields(source["observation"], "version", "turn_id", "epoch", "command_at")
    return {**_fields(row, "key", "state"), "detail": detail}


class PaseoHistory:
    """Adapter for injected history storage, with no runner or transport calls.

    Capture the correlated session.request("send_agent_message") reply inside
    Paseo.send before it becomes a state/request summary. Capture the accepted
    row after the ledger mark in _Lane.dispatch and the started row after
    _Lane.record_start. Join the observed snapshot and the original user entry
    from the validated timeline read used by _inspect. The caller supplies
    verified scope and common positions for the runner transitions.

    Storage is keyed by reservation and capture kind. write_once must atomically
    accept identical replays or reject a different record at that key. read must
    return the stored capture or None. Both callbacks must preserve values.
    """

    def __init__(self, read: Callable[[tuple[str, str]], _Capture | None],
                 write_once: Callable[[tuple[str, str], _Capture], None]):
        self._read = read
        self._write_once = write_once

    def _load(self, scope: _Scope, kind: str) -> Mapping[str, object] | None:
        record = self._read((scope.binding.ledger_key, kind))
        if record is None:
            return None
        if record.scope != scope:
            raise PaseoEvidenceError("evidence_conflict")
        return record.fields

    def _save(self, scope: _Scope, kind: str, fields: Mapping[str, object]) -> None:
        self._write_once((scope.binding.ledger_key, kind), _Capture(scope, fields))

    def capture_receipt(self, work: Work, binding: PaseoBinding, receipt: Mapping[str, object]) -> None:
        scope = _Scope.from_work(work, binding)
        fields = _fields(receipt, "agentId", "messageId", "accepted", "error", "activeTurnBehavior")
        _receipt_turn(fields, None, binding.agent_id, scope.target.request_id)
        self._save(scope, "receipt", fields)

    def capture_acceptance(self, work: Work, binding: PaseoBinding, row: Mapping[str, object], *,
                           seq: int | None, order: EventOrder | None) -> None:
        scope = _Scope.from_work(work, binding)
        scope.check_position(seq, order)
        accepted = _runner_fields(row, "accepted")
        adapt(work, row=accepted, binding=binding, seq=seq, order=order,
              receipt=self._load(scope, "receipt"))
        self._save(scope, "accepted", dict(row=accepted, seq=seq, order=order))

    def capture_start(self, work: Work, binding: PaseoBinding, row: Mapping[str, object], *,
                      seq: int | None, order: EventOrder | None, snapshot: Mapping[str, object],
                      user_entry: Mapping[str, object], entry_epoch: int | str | None) -> None:
        scope = _Scope.from_work(work, binding)
        scope.check_position(seq, order)
        accepted = self._load(scope, "accepted")
        receipt = self._load(scope, "receipt")
        if accepted is None or receipt is None:
            raise PaseoEvidenceError("evidence_unverified")
        entry = _fields(user_entry, "turnId", "timestamp")
        _identifier(entry.get("turnId"))
        entry["item"] = _fields(user_entry.get("item"), "type", "messageId", "clientMessageId")
        adapt(work, binding=binding, **accepted, receipt=receipt, user_entry=entry, entry_epoch=entry_epoch)
        started = _runner_fields(row, "started")
        view = _fields(snapshot, "server_id", "request_id", "matched", "blocked", "idle", "executed",
                       "finished", "epoch", "turn_id", "command_at")
        adapt(work, row=started, binding=binding, seq=seq, order=order, snapshot=view)
        self._save(scope, "started", dict(row=started, seq=seq, order=order, snapshot=view,
                                          user_entry=entry, entry_epoch=entry_epoch))

    def recover(self, work: Work, binding: PaseoBinding) -> tuple[Evidence, ...]:
        scope = _Scope.from_work(work, binding)
        # The capture stages append in dependency order. Read dependents first.
        started = self._load(scope, "started")
        accepted = self._load(scope, "accepted")
        receipt = self._load(scope, "receipt")
        if accepted is None:
            if started is not None:
                raise PaseoEvidenceError("evidence_unverified")
            return ()
        if started is None:
            return (adapt(work, binding=binding, **accepted, receipt=receipt),)
        start_fields = dict(started)
        entry, epoch = start_fields.pop("user_entry"), start_fields.pop("entry_epoch")
        return (adapt(work, binding=binding, **accepted, receipt=receipt, user_entry=entry, entry_epoch=epoch),
                adapt(work, binding=binding, **start_fields))


def runner_receipt(plan, receipt):
    """Validate and retain only the native acknowledgement's proof fields."""
    fields = _fields(receipt, "agentId", "messageId", "accepted", "error", "activeTurnBehavior")
    _receipt_turn(fields, None, plan["agent"], plan["request_id"])
    return fields


def runner_start(plan, receipt, snapshot):
    """Bind the received request to the timeline's own user entry and turn."""
    view = _fields(snapshot, "server_id", "session_id", "generation", "request_id", "matched",
                   "blocked", "idle", "executed", "finished", "epoch", "turn_id", "command_at")
    for name, expected in plan["origin"].items():
        _match_id(view.get(name), expected)
    entry = _fields(snapshot.get("source_entry"), "turnId", "timestamp")
    entry["item"] = _fields(snapshot["source_entry"].get("item"), "type", "messageId", "clientMessageId")
    turn, command_at = _receipt_turn(receipt, entry, plan["agent"], plan["request_id"])
    _match_id(turn, view.get("turn_id"))
    _match_id(command_at, view.get("command_at"))
    _start_turn({"v1_turn_id": turn}, view, plan["origin"]["server_id"], plan["request_id"])
    return dict(view, source_entry=entry)


def assess_runner_start(ledger, plan, started):
    """Rebuild the decision using the runner's atomic rows and single causal order."""
    key, detail = started["key"], started["detail"]
    accepted = ledger.observation(key, "accepted")
    if accepted is None:
        return "evidence_unverified"
    source_key = detail.get("source_key")
    positions = ledger.transitions(key, "ready", "claimed", "accepted", "started")
    readiness = (ledger.transitions("result:" + source_key, "started").get("started")
                 if source_key else positions.get("ready"))
    scope = PaseoBinding(key, detail["plan_sha256"], agent_id=plan["agent"], **plan["origin"])
    work_key = WorkKey(scope.server_id, plan["lane"], source_key or key)
    target = Assignment(work_key, scope.agent_id, scope.generation, plan["request_id"], scope.session_id)
    order = EventOrder(plan["task"], "causal")
    work = Work(work_key, readiness, target, retry_limit=0,
                last_attempt_seq=positions.get("claimed"), order=order)
    receipt = accepted["detail"].get("native_receipt")
    try:
        view = runner_start(plan, receipt, detail.get("native_start"))
        records = (
            adapt(work, row=accepted, binding=scope, seq=positions.get("accepted"), order=order,
                  receipt=receipt, user_entry=view["source_entry"], entry_epoch=view["epoch"]),
            adapt(work, row=started, binding=scope, seq=positions.get("started"), order=order, snapshot=view),
        )
    except PaseoEvidenceError as exc:
        return exc.state
    return assess((work,), records).states[work_key]
