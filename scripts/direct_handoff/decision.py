"""Pure decisions over supplied N10 evidence, with no runtime dependencies."""

from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass
from typing import Literal


@dataclass(frozen=True)
class WorkKey:
    """Keep the logical key across retries and changes of recipient."""

    server: str
    lane: str
    source_id: str


@dataclass(frozen=True)
class Assignment:
    key: WorkKey
    recipient: str
    generation: str
    request_id: str
    session_id: str | None = None


@dataclass(frozen=True)
class EventOrder:
    """Provenance of a position supplied by the caller."""

    timeline: str
    basis: Literal["causal", "read_order", "receipt_sequence", "event_seq"]


@dataclass(frozen=True)
class Origin:
    """Identity from the source receipt or start and its request binding."""

    admission_id: str
    session_id: str
    recipient: str
    generation: str
    request_id: str
    turn_id: str | None = None
    execution_generation: int | None = None


@dataclass(frozen=True)
class Evidence:
    """A canonical observation, ordered by event position rather than read order."""

    kind: Literal["accepted", "started", "not_received", "unknown"]
    assignment: Assignment
    seq: int
    order: EventOrder | None = None
    origin: Origin | None = None


@dataclass(frozen=True)
class Work:
    """One lane's frontier, with a verified completion or independent readiness."""

    key: WorkKey
    ready_seq: int | None
    successor: Assignment | None
    retry_limit: int
    last_attempt_seq: int | None = None
    retries: int = 0
    terminal: bool = False
    approval_seq: int | None = None
    stopped: bool = False
    hold_reason: str = ""
    records_pending: bool = False
    idle: bool = False
    question_pending: bool = False
    order: EventOrder | None = None


@dataclass(frozen=True)
class Assessment:
    states: dict[WorkKey, str]
    all_waiting_without_reason: bool


_FINAL = {"stopped", "completed", "completed_with_late_card"}
_UNEXPLAINED_IDLE = {"awaiting_predecessor", "missing_successor", "unassigned",
                     "awaiting_start", "retry_possible", "redesign"}
_EVIDENCE_KINDS = {"accepted", "started", "not_received", "unknown"}


def _identifiers_present(*values: str | None) -> bool:
    return all(isinstance(value, str) and value.strip() for value in values)


def _valid_seq(value: int) -> bool:
    return type(value) is int and value > 0


def _consistent_work(work: Work) -> bool:
    key = work.key
    if not _identifiers_present(key.server, key.lane, key.source_id):
        return False
    if any(seq is not None and not _valid_seq(seq)
           for seq in (work.ready_seq, work.last_attempt_seq, work.approval_seq)):
        return False
    if (type(work.retries) is not int or type(work.retry_limit) is not int
            or not 0 <= work.retries <= work.retry_limit):
        return False
    if work.last_attempt_seq is None:
        if work.retries:
            return False
    elif work.ready_seq is None or work.last_attempt_seq <= work.ready_seq:
        return False
    target = work.successor
    if target is None:
        return work.last_attempt_seq is None
    return (not work.terminal and target.key == key
            and _identifiers_present(target.recipient, target.generation, target.request_id))


def _origin_issue(record: Evidence) -> str | None:
    origin, target = record.origin, record.assignment
    if origin is None or not _identifiers_present(target.session_id, origin.admission_id,
                                                   origin.session_id, origin.recipient,
                                                   origin.generation, origin.request_id):
        return "evidence_unverified"
    started = record.kind == "started"
    if (started or origin.turn_id is not None) and not _identifiers_present(origin.turn_id):
        return "evidence_unverified"
    generation = origin.execution_generation
    if (started or generation is not None) and (type(generation) is not int or generation < 0):
        return "evidence_unverified"
    if (origin.session_id, origin.recipient, origin.generation, origin.request_id) != (
        target.session_id, target.recipient, target.generation, target.request_id
    ):
        return "evidence_conflict"
    return None


def _admitted_turn_issue(receipt: Evidence, start: Evidence) -> str | None:
    accepted, started = receipt.origin, start.origin
    if accepted is None or started is None:
        return "evidence_unverified"
    if accepted.admission_id != started.admission_id or (
        accepted.execution_generation is not None
        and accepted.execution_generation != started.execution_generation
    ):
        return "evidence_conflict"
    if accepted.turn_id is None:
        return "evidence_unverified"
    return "evidence_conflict" if accepted.turn_id != started.turn_id else None


def _select_receipt(receipts: list[Evidence]) -> tuple[Evidence | None, str | None]:
    """Select an existing row that covers all proven fields of the same event."""
    if len(receipts) < 2:
        return (receipts[0] if receipts else None), None

    # The caller has already verified each origin and the common causal order.
    observations = [(row, row.origin) for row in receipts if row.origin is not None]
    if len({(row.seq, row.assignment, origin.admission_id) for row, origin in observations}) > 1:
        return None, "duplicate_acceptance"
    turns = {origin.turn_id for _, origin in observations if origin.turn_id is not None}
    generations = {origin.execution_generation for _, origin in observations
                   if origin.execution_generation is not None}
    if len(turns) > 1 or len(generations) > 1:
        return None, "evidence_conflict"

    turn = next(iter(turns), None)
    generation = next(iter(generations), None)
    for row, origin in observations:
        if (origin.turn_id, origin.execution_generation) == (turn, generation):
            return row, None
    return None, "evidence_unverified"


def _handoff_state(work: Work, records: set[Evidence], ready_seq: int) -> str:
    if any(record.kind not in _EVIDENCE_KINDS or not _valid_seq(record.seq) for record in records):
        return "evidence_conflict"
    order = work.order
    if records and (order is None or order.basis != "causal" or not _identifiers_present(order.timeline)
                    or any(record.order != order for record in records)):
        return "evidence_unverified"
    if any(record.seq <= ready_seq for record in records):
        return "evidence_conflict"
    attempt = work.last_attempt_seq
    if attempt is not None and any(record.seq <= attempt for record in records
                                   if record.kind in {"accepted", "started"}):
        return "evidence_conflict"
    receipts = [record for record in records if record.kind == "accepted"]
    starts = [record for record in records if record.kind == "started"]
    origin_issues = {_origin_issue(record) for record in (*receipts, *starts)}
    if "evidence_conflict" in origin_issues:
        return "evidence_conflict"
    if "evidence_unverified" in origin_issues:
        return "evidence_unverified"
    receipt, receipt_issue = _select_receipt(receipts)
    if receipt_issue is not None:
        return receipt_issue
    if any(record.assignment != work.successor for record in records):
        return "evidence_conflict"

    if len(starts) > 1:
        return "duplicate_start"
    absences = [record.seq for record in records if record.kind == "not_received"]
    if receipt is not None:
        if any(seq >= receipt.seq for seq in absences):
            return "evidence_conflict"
        if starts:
            start = starts[0]
            if start.seq <= receipt.seq:
                return "evidence_conflict"
            return _admitted_turn_issue(receipt, start) or "started"
        return "record_delay" if work.records_pending else "awaiting_start"

    latest_unknown = max((record.seq for record in records if record.kind == "unknown"), default=0)
    if work.records_pending:
        return "receipt_unknown" if latest_unknown else "record_delay"
    if (attempt is not None and not starts
            and max(absences, default=0) > max(attempt, latest_unknown)):
        return "redesign" if work.retries == work.retry_limit else "retry_possible"
    if starts or latest_unknown or attempt is not None:
        return "receipt_unknown"
    return "evidence_conflict" if absences else "unassigned"


def _decide(work: Work, records: set[Evidence]) -> str:
    if work.stopped:
        return "stopped"
    if not _consistent_work(work):
        return "evidence_conflict"
    if work.question_pending:
        return "question_pending"
    ready_seq = work.ready_seq
    if work.approval_seq is not None and (
        not work.terminal or ready_seq is None or work.approval_seq <= ready_seq
    ):
        return "approval_pending"
    if work.hold_reason.strip():
        return "on_hold"
    if ready_seq is None:
        if records:
            return "evidence_conflict"
        return "record_delay" if work.records_pending else "awaiting_predecessor"
    if work.successor is None:
        if records:
            return "evidence_conflict"
        if not work.terminal:
            return "missing_successor"
        return "completed_with_late_card" if work.approval_seq is not None else "completed"
    return _handoff_state(work, records, ready_seq)


def assess(work: Iterable[Work], evidence: Iterable[Evidence] = ()) -> Assessment:
    """Assess every lane independently, including unassigned independent work."""
    records_by_key: dict[WorkKey, set[Evidence]] = defaultdict(set)
    for record in evidence:
        records_by_key[record.assignment.key].add(record)

    states: dict[WorkKey, str] = {}
    waiting: list[Work] = []
    for item in work:
        if item.key in states:
            raise ValueError("duplicate work key")
        state = _decide(item, records_by_key.get(item.key, set()))
        states[item.key] = state
        if state not in _FINAL:
            waiting.append(item)

    unexplained = (all(item.idle for item in waiting)
                   and any(states[item.key] in _UNEXPLAINED_IDLE
                           or (states[item.key] == "started" and not item.records_pending)
                           for item in waiting))
    return Assessment(states, unexplained)
