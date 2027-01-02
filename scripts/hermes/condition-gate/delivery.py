"""사건의 회차, 외부 접수, 관문 상태 전이를 계산한다."""

import hashlib
import json
from collections import defaultdict
from copy import deepcopy
from dataclasses import dataclass
from typing import Sequence

from decision import (
    ABNORMAL, FAILED, IDENTITY_FIELDS, NORMAL, NUMERIC_KINDS, UNSUPPORTED, acknowledge_handoff, assess, duration,
    evidence_location, handoff_receipt_matches, identity, identifier, observation, slot, timestamp,
)

PENDING = "대기"
ACKNOWLEDGED = "접수 확인"
CONFIRMED_FAILED = "확정 실패"
UNKNOWN = "불명"
DELIVERY_STATES = {PENDING, ACKNOWLEDGED, CONFIRMED_FAILED, UNKNOWN}
EVENT_TYPES = {"condition", "recovered", "ongoing", "delivery_check", "state_lost"}


@dataclass(frozen=True)
class ReceiptSource:
    handoffs: Sequence[dict] = ()
    deliveries: Sequence[dict] = ()
    handoffs_available: bool = True
    deliveries_available: bool = True


def new_state(generation):
    return {
        "schema": 1, "generation": generation, "items": {}, "occurrences": {},
        "active": {}, "events": {}, "unseen": {"sources": [], "targets": []},
    }


def validate_state(state):
    """A broken reference or nested record requires the same recovery as broken JSON."""
    if not isinstance(state, dict) or type(state.get("schema")) is not int or state["schema"] != 1:
        raise ValueError("관문 상태 schema가 1이어야 합니다")
    identifier(state["generation"])
    for field in ("items", "occurrences", "active", "events"):
        if not isinstance(state[field], dict):
            raise ValueError("관문 상태 형식 오류")
    unseen = state.get("unseen", {"sources": [], "targets": []})
    if not isinstance(unseen, dict) or any(not isinstance(unseen.get(field), list) for field in ("sources", "targets")):
        raise ValueError("유실 뒤 관측 대기 항목 형식 오류")
    items, occurrences, active, events = (state[field] for field in ("items", "occurrences", "active", "events"))
    for item_slot, item in items.items():
        _receipt_metadata({"item": dict(item, occurrence=0)})
        evidence_location(item["evidence"])
        item["value"]
        if slot(item) != item_slot:
            raise ValueError("관측 항목의 식별자가 다릅니다")
        if item["state"] in ABNORMAL and item_slot not in active:
            raise ValueError("이상 관측 항목의 활성 사건이 없습니다")
        if "ended_at" in item:
            timestamp(item["ended_at"])
    for item_slot, occurrence in occurrences.items():
        duration(occurrence)
        if item_slot not in items:
            raise ValueError("회차가 가리키는 항목이 없습니다")
    for item_slot, active_id in active.items():
        event = events[active_id]
        if (event["type"] != "condition" or event["superseded"] or slot(event["item"]) != item_slot
                or event["item"]["occurrence"] != occurrences.get(item_slot)):
            raise ValueError("활성 사건의 참조가 다릅니다")
        current = items[item_slot]
        if current["state"] in ABNORMAL and any(current[key] != event["item"][key] for key in ("state", "reason")):
            raise ValueError("활성 사건의 판정이 다릅니다")
    for identifier_value, event in events.items():
        identifier(identifier_value)
        if event["event_id"] != identifier_value or event["delivery"] not in DELIVERY_STATES:
            raise ValueError("사건 번호 또는 전달 상태 형식 오류")
        if event["type"] not in EVENT_TYPES:
            raise ValueError("사건 종류 형식 오류")
        _receipt_metadata(event)
        if event["item"] is None:
            raise ValueError("사건 항목이 없습니다")
        if event["item"].get("event_type", event["type"]) != event["type"]:
            raise ValueError("사건 항목의 종류가 사건 종류와 다릅니다")
        evidence_location(event["evidence"])
        if duration(event["attempt"]):
            timestamp(event["last_at"])
        elif (event["last_at"] is not None or event["type"] != "condition"
              or event["delivery"] not in (ACKNOWLEDGED, UNKNOWN)):
            raise ValueError("발행되지 않은 사건의 시각 또는 전달 상태가 다릅니다")
        if type(event["superseded"]) is not bool:
            raise ValueError("사건 대체 표시 형식 오류")
        duration(event["confirmed_failures"])
        repeat = duration(event["repeat"])
        if repeat and event_id("ongoing", identifier_value, repeat) not in events:
            raise ValueError("계속 중인 사건의 참조가 없습니다")
        if not isinstance(event["successful_attempts"], list):
            raise ValueError("접수된 시도 목록 형식 오류")
        for attempt in event["successful_attempts"]:
            duration(attempt)
        for field in ("value", "before"):
            if field not in event:
                raise ValueError("사건 값이 없습니다")
    return state


def event_id(*parts):
    encoded = json.dumps(parts, sort_keys=True, separators=(",", ":")).encode("ascii")
    return hashlib.sha256(encoded).hexdigest()


def _condition_id(state, item, occurrence):
    return event_id(state["generation"], slot(item), item["state"], item["reason"], occurrence)


def _receipt_metadata(row):
    item = row.get("item")
    if item is None:
        return
    if not isinstance(item, dict):
        raise ValueError("접수 항목 형식 오류")
    for field in ("key", "kind", "reason"):
        identifier(item[field])
    if item.get("state") not in ABNORMAL | {NORMAL, UNSUPPORTED}:
        raise ValueError("접수 항목 상태 형식 오류")
    if "event_type" in item and item["event_type"] not in EVENT_TYPES:
        raise ValueError("접수 항목 사건 종류 형식 오류")
    if item.get("generation") is not None:
        identifier(item["generation"])
    identity(item)
    duration(item["occurrence"])


def _validate_receipt(row, now):
    if not isinstance(row, dict) or timestamp(row["at"]) > now:
        raise ValueError("접수 시각 형식 오류")
    if "event_id" in row:
        identifier(row["event_id"])
    _receipt_metadata(row)


def _read_handoff_rows(rows, now):
    valid = []
    if not isinstance(rows, list):
        return valid, False
    for row in rows:
        try:
            _validate_receipt(row, now)
            identifier(row["key"])
            if set(identity(row)) != set(IDENTITY_FIELDS):
                raise ValueError("종료 인계 접수 식별자 형식 오류")
        except (ValueError, KeyError, TypeError, OverflowError):
            continue
        valid.append(row)
    return valid, len(valid) == len(rows)


def _read_delivery_rows(rows, now):
    valid = []
    if not isinstance(rows, list):
        return valid, False
    for row in rows:
        try:
            _validate_receipt(row, now)
            if "event_id" not in row or row["result"] not in ("success", "failure"):
                raise ValueError("시도 결과 형식 오류")
            if row.get("attempt") is not None and duration(row["attempt"]) == 0:
                raise ValueError("시도는 1부터 셉니다")
        except (ValueError, KeyError, TypeError, OverflowError):
            continue
        valid.append(row)
    return valid, len(valid) == len(rows)


def parse_receipts(document, now):
    if not isinstance(document, dict) or type(document.get("schema")) is not int or document["schema"] != 1:
        raise ValueError("접수 schema가 1이어야 합니다")
    handoffs, handoffs_complete = _read_handoff_rows(document.get("handoffs"), now)
    deliveries, deliveries_complete = _read_delivery_rows(document.get("deliveries"), now)
    return ReceiptSource(
        handoffs, deliveries,
        handoffs_available=handoffs_complete and document.get("handoffs_available", True) is True,
        deliveries_available=deliveries_complete and document.get("deliveries_available", True) is True,
    )


def _item_metadata(item, occurrence):
    return {key: item[key] for key in ("key", "kind", "identity", "state", "reason")} | {"occurrence": occurrence}


def _new_event(state, identifier, item, occurrence, event_type, before=None):
    event = {
        "event_id": identifier,
        "type": event_type,
        "item": dict(_item_metadata(item, occurrence), event_type=event_type, generation=state["generation"]),
        "before": {key: before[key] for key in ("state", "reason", "value")} if before else None,
        "value": item["value"],
        "evidence": item["evidence"],
        "attempt": 0,
        "last_at": None,
        "delivery": PENDING,
        "confirmed_failures": 0,
        "successful_attempts": [],
        "repeat": 0,
        "superseded": False,
    }
    state["events"][identifier] = event
    return event


def _send(event, now, emitted):
    event["attempt"] += 1
    event["last_at"] = now.isoformat()
    event["delivery"] = PENDING
    fields = ("event_id", "type", "item", "before", "value", "evidence", "attempt")
    alert = {key: event[key] for key in fields}
    if event["type"] == "delivery_check":
        alert["message"] = "전달 확인 필요"
    elif event["type"] == "state_lost":
        alert["message"] = "감시 상태를 잃음, 전달 확인 필요"
    emitted.append(alert)


def _confirm_delivery(event, records):
    successes = [row for row in records if row["result"] == "success"]
    if not successes:
        return False
    attempts = {row["attempt"] for row in successes if row.get("attempt") is not None}
    event["successful_attempts"] = sorted(attempts | set(event["successful_attempts"]))
    event["delivery"] = ACKNOWLEDGED
    return True


def _process_delivery(event, records, available, now, grace_seconds):
    if _confirm_delivery(event, records):
        return
    if event["delivery"] in (ACKNOWLEDGED, UNKNOWN):
        return
    if not available or any(row["result"] == "failure" and row.get("attempt") is None for row in records):
        event["delivery"] = UNKNOWN
        return
    if any(row["result"] == "failure" and row.get("attempt") == event["attempt"] for row in records):
        if event["delivery"] != CONFIRMED_FAILED:
            event["confirmed_failures"] += 1
        event["delivery"] = CONFIRMED_FAILED
        return
    if event["delivery"] == PENDING and (now - timestamp(event["last_at"])).total_seconds() >= grace_seconds:
        event["delivery"] = UNKNOWN


def _update_superseded(state, event):
    item = event["item"]
    if item["kind"] == "handoff":
        current = state["items"].get(slot(item), {})
        if current.get("reason") == "handoff_acknowledged":
            event["superseded"] = True
    elif event["type"] == "recovered" and state["occurrences"].get(slot(item), 0) > item["occurrence"]:
        event["superseded"] = True


def _delivery_notices(state, policy, now, source, emitted, prior_events):
    by_event = defaultdict(list)
    for row in source.deliveries:
        by_event[row["event_id"]].append(row)
    for identifier in prior_events:
        event = state["events"][identifier]
        _update_superseded(state, event)
        records = by_event[identifier]
        if event["attempt"] == 0:
            # A new local number from recovery does not identify a prior emission.
            if identifier != _condition_id(state, event["item"], event["item"]["occurrence"]):
                _confirm_delivery(event, records)
            continue
        _process_delivery(event, records, source.deliveries_available, now, policy["delivery_grace_seconds"])
        if event["item"]["kind"] == "handoff" and (event["superseded"] or not source.handoffs_available):
            continue
        if event["delivery"] == CONFIRMED_FAILED:
            if event["superseded"]:
                continue
            if event["type"] not in ("delivery_check", "state_lost") and event["attempt"] <= policy["max_retries"]:
                _send(event, now, emitted)
                continue
            event["delivery"] = UNKNOWN
        if event["delivery"] == UNKNOWN and event["type"] not in ("delivery_check", "state_lost"):
            notice_id = event_id("delivery_check", identifier)
            if notice_id in state["events"] or notice_id in by_event:
                continue
            item = dict(event["item"], value={"event_id": identifier}, evidence=event["evidence"])
            notice = _new_event(state, notice_id, item, event["item"]["occurrence"], "delivery_check")
            _send(notice, now, emitted)


def _expire_collection_items(state, assessed):
    present = {slot(item) for item in assessed}
    failed_keys = {item["key"] for item in assessed if item["kind"] == "collection"}
    if "collection" in failed_keys:
        return
    for item_slot, old_item in state["items"].items():
        if old_item["kind"] == "collection" and item_slot not in present and old_item["key"] not in failed_keys:
            yield dict(old_item, state=NORMAL, reason="ok")


def _active_item(state, item, previous, now, emitted):
    item_slot = slot(item)
    prior_id = state["active"].get(item_slot)
    prior = state["events"].get(prior_id)
    if prior and all(prior["item"][field] == item[field] for field in ("state", "reason")):
        return
    occurrence = state["occurrences"].get(item_slot, 0) + 1
    state["occurrences"][item_slot] = occurrence
    identifier = _condition_id(state, item, occurrence)
    event = _new_event(state, identifier, item, occurrence, "condition", previous)
    state["active"][item_slot] = identifier
    _send(event, now, emitted)


def _is_resolved(item):
    return item["state"] == NORMAL and item["reason"] not in ("insufficient_baseline", "handoff_waiting")


def _resolved_item(state, item, previous, now, emitted):
    if not _is_resolved(item):
        return
    item_slot = slot(item)
    active_id = state["active"].pop(item_slot, None)
    if active_id is None or item["kind"] in ("handoff", "tokens"):
        return
    for prior in state["events"].values():
        if prior["type"] in ("condition", "ongoing") and slot(prior["item"]) == item_slot:
            prior["superseded"] = True
    occurrence = state["occurrences"][item_slot]
    identifier = event_id("recovered", state["generation"], active_id)
    event = _new_event(state, identifier, item, occurrence, "recovered", previous)
    _send(event, now, emitted)


def _apply_handoff_receipts(state, handoffs, now, emitted):
    for receipt in handoffs:
        item_slot = slot(dict(receipt, kind="handoff"))
        previous = state["items"].get(item_slot)
        if previous is None or previous["reason"] == "handoff_acknowledged":
            continue
        if not handoff_receipt_matches(previous, receipt):
            continue
        item = acknowledge_handoff(previous)
        state["items"][item_slot] = item
        _resolved_item(state, item, previous, now, emitted)


def _repeat_notices(state, interval, now, emitted, handoffs_available):
    if interval is None:
        return
    for identifier in state["active"].values():
        event = state["events"][identifier]
        if event["item"]["kind"] == "handoff" and not handoffs_available:
            continue
        if event["delivery"] != ACKNOWLEDGED or event["attempt"] == 0:
            continue
        repeat = event["repeat"]
        last = state["events"][event_id("ongoing", identifier, repeat)] if repeat else event
        if last["delivery"] != ACKNOWLEDGED or (now - timestamp(last["last_at"])).total_seconds() < interval:
            continue
        item = dict(event["item"], value=event["value"], evidence=event["evidence"])
        event["repeat"] += 1
        notice = _new_event(state, event_id("ongoing", identifier, repeat + 1), item, item["occurrence"], "ongoing")
        _send(notice, now, emitted)


def _matching_records(item, handoffs, deliveries):
    fields = _item_metadata(item, 0)
    fields.pop("occurrence")
    i4 = [row for row in handoffs if handoff_receipt_matches(item, row)]
    i6 = [row for row in deliveries if (row.get("item") or {}).get("event_type") == "condition"
          and all(row["item"].get(key, {} if key == "identity" else None) == value for key, value in fields.items())]
    result = [("handoff", row) for row in i4]
    result.extend((row["result"], row) for row in i6)
    return sorted(result, key=lambda match: timestamp(match[1]["at"]), reverse=True)


def _recovery_history(deliveries):
    """Index the last condition or recovery per source and target."""
    histories = defaultdict(lambda: defaultdict(list))
    successful = {row["event_id"] for row in deliveries if row["result"] == "success"}
    for row in deliveries:
        item = row.get("item") or {}
        role = item.get("event_type")
        is_condition = role == "condition" and item["state"] in ABNORMAL
        is_recovery = role == "recovered" and item["state"] == NORMAL
        if not (is_condition or is_recovery):
            continue
        item = dict(item, identity=identity(item))
        histories[slot(item)][item.get("generation")].append((item, row))

    latest = {}
    for item_slot, generations in histories.items():
        if len(generations) > 1 and None not in generations:
            records = max(generations.values(), key=lambda group: max(timestamp(row["at"]) for _, row in group))
        else:
            records = [entry for group in generations.values() for entry in group]
        item, row = max(records, key=lambda entry: (entry[0]["occurrence"], entry[0]["event_type"] == "recovered"))
        latest[item_slot] = {
            "event_id": row["event_id"], "item": item, "acknowledged": row["event_id"] in successful,
        }
    return latest


def _same_condition(record, item):
    return (record is not None and record["item"]["event_type"] == "condition"
            and all(record["item"][field] == item[field] for field in ("state", "reason")))


def _restore_condition(state, item, record, *, acknowledged=None):
    item_slot = slot(item)
    occurrence = (record.get("item") or {}).get("occurrence") if record else None
    if occurrence is None:
        occurrence = state["occurrences"].get(item_slot, 1)
    state["occurrences"][item_slot] = occurrence
    identifier = record.get("event_id") if record else None
    identifier = identifier or _condition_id(state, item, occurrence)
    event = _new_event(state, identifier, item, occurrence, "condition")
    if record:
        generation = (record.get("item") or {}).get("generation")
        if generation is None:
            event["item"].pop("generation")
        else:
            event["item"]["generation"] = generation
    confirmed = bool(record) if acknowledged is None else acknowledged
    event["delivery"] = ACKNOWLEDGED if confirmed else UNKNOWN
    state["active"][item_slot] = identifier
    return event


def _warn_about_state_loss(state, assessed, collection, source, now, emitted):
    affected, group = [], []
    for item in sorted(assessed, key=slot):
        item_slot = slot(item)
        if item["kind"] != "collection":
            group.append([item_slot, item["state"]])
        records = _matching_records(item, source.handoffs, source.deliveries)
        affected.append({
            "key": item["key"], "identity": item["identity"], "state": item["state"],
            "delivery": state["events"][state["active"][item_slot]]["delivery"],
            "evidence": item["evidence"],
            "records": [{"kind": kind, "at": row["at"]} for kind, row in records],
        })
    identifier = (event_id("state_lost", group) if group
                  else event_id("state_lost", "sources", sorted({item["key"] for item in collection})))
    if identifier in state["events"] or any(row["event_id"] == identifier for row in source.deliveries):
        return
    unreadable = [{field: item[field] for field in ("key", "identity", "reason")} for item in sorted(collection, key=slot)]
    if not source.deliveries_available:
        unreadable.append({"key": "delivery_receipts", "identity": {}, "reason": "delivery_receipts_unreadable"})
    summary = observation("state", "state", FAILED if unreadable else NORMAL, "state_lost", value={
        "items": affected, "receipts_available": source.deliveries_available, "unreadable": unreadable,
    })
    _send(_new_event(state, identifier, summary, 0, "state_lost"), now, emitted)


def _unseen_sources_and_targets(state, policy, state_lost):
    unseen = state.get("unseen", {"sources": [], "targets": []})
    sources = set(policy["items"]) if state_lost else set(unseen["sources"])
    return sources, set(unseen["targets"])


def _take_first_observations(state, assessed, policy, history, *, state_lost):
    sources, targets = _unseen_sources_and_targets(state, policy, state_lost)
    readable = [item for item in assessed if item["kind"] != "collection"]
    read_sources = sources & ({item["key"] for item in readable}
                              | {item["key"] for item in assessed if item["kind"] == "collection"
                                 and item["reason"] == "stale" and item["identity"]})
    first = {slot(item) for item in readable if item["key"] in read_sources or slot(item) in targets}

    for issue in assessed:
        key = issue["key"]
        if issue["kind"] == "collection" and key in read_sources:
            targets.add(slot(dict(issue, kind=policy["items"][key]["kind"])))
    for item_slot, record in history.items():
        item = record["item"]
        key = item["key"]
        if key in read_sources and item["kind"] == policy["items"][key]["kind"]:
            targets.add(item_slot)
    state["unseen"] = {"sources": sorted(sources - read_sources), "targets": sorted(targets - first)}
    return first


def evaluate_snapshot(state, document, policy, source, now, *, state_lost=False, input_issue=None):
    """Classify the input and apply one tick using the same I6 history for both steps."""
    sources, targets = _unseen_sources_and_targets(state, policy, state_lost)
    history = _recovery_history(source.deliveries) if state_lost or sources or targets else {}
    recovered_previous = {
        item_slot: record["item"] for item_slot, record in history.items()
        if record["item"]["kind"] in NUMERIC_KINDS and (record["item"]["key"] in sources or item_slot in targets)
    }
    previous = state["items"]
    if recovered_previous:
        previous = recovered_previous | previous
    assessed = assess(
        document, policy, now, previous, source.handoffs,
        handoffs_available=source.handoffs_available, input_issue=input_issue,
    )
    return evaluate(state, assessed, policy, source, now, state_lost=state_lost, recovery_history=history)


def evaluate(state, assessed, policy, source, now, *, state_lost=False, recovery_history=None):
    """Apply exactly one tick to a copy of previously committed state."""
    state = deepcopy(state)
    unseen = state.get("unseen", {})
    history, first = {}, set()
    if state_lost or any(unseen.values()):
        history = _recovery_history(source.deliveries) if recovery_history is None else recovery_history
        first = _take_first_observations(state, assessed, policy, history, state_lost=state_lost)
    prior_events = list(state["events"])
    emitted, restored = [], []
    collection = [item for item in assessed if item["kind"] == "collection"]
    for item in assessed + list(_expire_collection_items(state, assessed)):
        item_slot = slot(item)
        previous = state["items"].get(item_slot)
        state["items"][item_slot] = item
        if item_slot in first or (state_lost and item["kind"] == "collection"):
            prior = history.get(item_slot)
            if prior:
                state["occurrences"][item_slot] = prior["item"]["occurrence"]
            if item["state"] in ABNORMAL:
                same = _same_condition(prior, item)
                if prior and not same:
                    state["occurrences"][item_slot] += 1
                _restore_condition(state, item, prior if same else None, acknowledged=same and prior["acknowledged"])
                restored.append(item)
        elif item["state"] in ABNORMAL:
            _active_item(state, item, previous, now, emitted)
        else:
            _resolved_item(state, item, previous, now, emitted)
    _apply_handoff_receipts(state, source.handoffs, now, emitted)
    _delivery_notices(state, policy, now, source, emitted, prior_events)
    _repeat_notices(state, policy.get("repeat_seconds"), now, emitted, source.handoffs_available)
    if state_lost or restored:
        _warn_about_state_loss(state, restored, collection, source, now, emitted)
    return state, emitted


def output_line(events):
    if not events:
        return '{"wakeAgent": false}'
    return json.dumps({"wakeAgent": True, "events": events}, ensure_ascii=False, allow_nan=False)


def status_view(state):
    counters = defaultdict(lambda: {"emitted": 0, "acknowledged": 0, "confirmed_failed": 0, "unknown": 0, "duplicates": 0})
    events = []
    for event in state["events"].values():
        counts = counters[event["item"]["reason"] if event["type"] == "condition" else event["type"]]
        counts["emitted"] += int(event["attempt"] > 0)
        counts["acknowledged"] += int(event["delivery"] == ACKNOWLEDGED)
        counts["confirmed_failed"] += int(event["confirmed_failures"] > 0)
        counts["unknown"] += int(event["delivery"] == UNKNOWN)
        counts["duplicates"] += int(len(event["successful_attempts"]) > 1)
        events.append({key: event[key] for key in ("event_id", "type", "item", "attempt", "last_at", "delivery", "superseded")})
    items = list(state["items"].values())
    collection_issues = [item for item in items if item["kind"] == "collection" and item["state"] in ABNORMAL]
    unavailable_sources = {item["key"] for item in collection_issues if not item["identity"]}
    unavailable_limits = {slot(dict(item, kind="limit")) for item in collection_issues if item["identity"]}
    visible_items = [
        item for item in items
        if item["kind"] != "limit" or (
            "collection" not in unavailable_sources and item["key"] not in unavailable_sources
            and slot(item) not in unavailable_limits
        )
    ]
    return {
        "schema": 1, "generation": state["generation"], "items": visible_items,
        "deliveries": events, "counters": counters, "unseen": state.get("unseen"),
    }
