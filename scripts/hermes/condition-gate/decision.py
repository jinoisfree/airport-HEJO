"""수집기와 파일에 의존하지 않는 관측 판정."""

import json
import math
import re
from datetime import datetime, timezone

NORMAL = "정상"
WARNING = "경고"
FAILED = "수집 실패"
STALE = "오래됨"
UNSUPPORTED = "지원 안 함"
ABNORMAL = {WARNING, FAILED, STALE}
NUMERIC_KINDS = {"limit", "disk", "memory", "errors"}
KINDS = NUMERIC_KINDS | {"development", "handoff", "tokens"}
IDENTITY_FIELDS = ("task", "stage", "version", "request_id")
ERROR_REASONS = {"missing", "malformed", "missing_item", "stale", "timeout", "unreadable"}
WINDOW_METRICS = ("usedPct", "remainingPct")
BALANCE_METRICS = ("used", "remaining", "limit")


def timestamp(value):
    if not isinstance(value, str):
        raise ValueError("시각에 UTC 오프셋이 필요합니다")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("시각에 UTC 오프셋이 필요합니다")
    return parsed.astimezone(timezone.utc)


def number(value, *, integer=False):
    if type(value) not in (int, float) or (integer and type(value) is not int):
        raise ValueError("숫자가 필요합니다")
    if type(value) is float and not math.isfinite(value):
        raise ValueError("유한한 숫자가 필요합니다")
    return value


def duration(value):
    value = number(value, integer=True)
    if value < 0:
        raise ValueError("음수가 아닌 초가 필요합니다")
    return value


def identifier(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", value):
        raise ValueError("식별자 형식 오류")
    return value


def evidence_location(value):
    if not isinstance(value, str) or len(value) > 256 or not all(c.isprintable() for c in value):
        raise ValueError("근거 위치 형식 오류")
    return value


def identity(row):
    fields = row.get("identity")
    if fields is None:
        return {}
    if not isinstance(fields, dict) or set(fields) - set(IDENTITY_FIELDS):
        raise ValueError("작업 식별자 형식 오류")
    return {field: identifier(value) for field, value in fields.items()}


def parse_policy(document):
    if not isinstance(document, dict) or type(document.get("schema")) is not int or document["schema"] != 1:
        raise ValueError("정책 schema가 1이어야 합니다")
    for field in ("max_age_seconds", "delivery_grace_seconds", "max_retries"):
        duration(document[field])
    if "repeat_seconds" in document and duration(document["repeat_seconds"]) == 0:
        raise ValueError("반복 간격은 양수여야 합니다")
    rules = document["items"]
    if not isinstance(rules, dict) or not rules:
        raise ValueError("정책에 점검 항목이 필요합니다")
    for key, rule in rules.items():
        identifier(key)
        if key == "collection":
            raise ValueError("collection은 전체 수집 상태에 쓰는 키입니다")
        if not isinstance(rule, dict) or rule.get("kind") not in KINDS:
            raise ValueError("지원하지 않는 점검 종류")
        kind = rule["kind"]
        if kind in NUMERIC_KINDS:
            if rule.get("direction") not in ("above", "below"):
                raise ValueError("수치 정책에는 direction이 필요합니다")
            number(rule["threshold"])
            if number(rule["recovery_margin"]) < 0:
                raise ValueError("회복 여유값에 음수를 쓸 수 없습니다")
            identifier(rule["unit"])
        if kind == "development":
            duration(rule["idle_seconds"])
        if kind == "handoff":
            duration(rule["grace_seconds"])
    return document


def observation(key, kind, state=NORMAL, reason="ok", *, item_identity=None, value=None, evidence=""):
    return {
        "key": key,
        "kind": kind,
        "identity": item_identity or {},
        "state": state,
        "reason": reason,
        "value": value,
        "evidence": evidence,
    }


def slot(item):
    return json.dumps([item["kind"], item["key"], item["identity"]], sort_keys=True, separators=(",", ":"))


def collect_issue(key, reason, *, item_identity=None, evidence=""):
    state = STALE if reason == "stale" else FAILED
    return observation(key, "collection", state, reason, item_identity=item_identity, evidence=evidence)


def acknowledge_handoff(item):
    return dict(item, state=NORMAL, reason="handoff_acknowledged", value="acknowledged")


def handoff_receipt_matches(item, receipt):
    if item["kind"] != "handoff" or receipt["key"] != item["key"] or receipt["identity"] != item["identity"]:
        return False
    ended_at = item.get("ended_at")
    return ended_at is None or timestamp(receipt["at"]) >= timestamp(ended_at)


def too_old(value, now, seconds):
    elapsed = (now - timestamp(value)).total_seconds()
    if elapsed < 0:
        raise ValueError("미래 시각")
    return elapsed > seconds


def _crossed_reset(observed_at, resets_at, now):
    return resets_at is not None and observed_at < timestamp(resets_at) <= now


def _prior_limit_for_late_reading(row, fields, previous, now, max_age_seconds):
    key = row["key"]
    prior = previous.get(slot(observation(key, "limit", item_identity=fields)), {})
    prior_at = prior.get("observed_at")
    if (prior_at is None or prior.get("unit") != row.get("unit") or prior.get("metric") != row.get("metric")
            or timestamp(row["observed_at"]) >= timestamp(prior_at)):
        return None

    issue = collect_issue(key, "stale", item_identity=fields, evidence=prior["evidence"])
    if too_old(prior_at, now, max_age_seconds) or _crossed_reset(timestamp(prior_at), prior.get("resets_at"), now):
        return issue
    issue_slots = (
        slot(issue),
        slot(collect_issue(key, "stale")),
        slot(collect_issue("collection", "stale")),
    )
    if any(previous.get(issue_slot, {}).get("state") in ABNORMAL for issue_slot in issue_slots):
        return issue
    return prior


def _classify_item(row, rule, now, previous, handoffs, handoffs_available):
    key, kind = row["key"], rule["kind"]
    item = observation(key, kind, item_identity=identity(row), evidence=evidence_location(row["evidence"]))
    state = row.get("state")
    if state == "unsupported":
        return dict(item, state=UNSUPPORTED, reason="unsupported")
    if kind == "development":
        if state == "failed":
            return dict(item, state=WARNING, reason="failed", value=state)
        if state == "waiting_user":
            return dict(item, reason="waiting_user", value=state)
        if state != "active":
            raise ValueError("개발 진행 상태 형식 오류")
        if too_old(row.get("activity_at", row["observed_at"]), now, rule["idle_seconds"]):
            return dict(item, state=WARNING, reason="stalled", value=state)
        return dict(item, value=state)
    if kind == "handoff":
        if state == "idle" and not item["identity"]:
            return item if handoffs_available else collect_issue(key, "handoff_receipts_unreadable", evidence=item["evidence"])
        if state != "ended" or set(item["identity"]) != set(IDENTITY_FIELDS):
            raise ValueError("종료 인계 식별자 형식 오류")
        ended = timestamp(row["ended_at"])
        if ended > now:
            raise ValueError("미래 종료 시각")
        item["ended_at"] = ended.isoformat()
        known_acknowledged = previous.get(slot(item), {}).get("reason") == "handoff_acknowledged"
        received_now = any(handoff_receipt_matches(item, receipt) for receipt in handoffs)
        if known_acknowledged or received_now:
            return acknowledge_handoff(item)
        if not handoffs_available:
            return collect_issue(key, "handoff_receipts_unreadable", item_identity=item["identity"], evidence=item["evidence"])
        if (now - ended).total_seconds() >= rule["grace_seconds"]:
            return dict(item, state=WARNING, reason="handoff_missing", value=state)
        return dict(item, reason="handoff_waiting", value=state)
    if kind == "tokens":
        if state not in ("normal", "increase", "insufficient_baseline"):
            raise ValueError("작업별 토큰 상태 형식 오류")
        if row.get("unit") != "tokens":
            raise ValueError("작업별 토큰 단위 형식 오류")
        value = number(row["value"]) if "value" in row else None
        if state == "increase":
            return dict(item, state=WARNING, reason="token_increase", value=value)
        return dict(item, reason="insufficient_baseline" if state == "insufficient_baseline" else "ok", value=value)

    value = number(row["value"])
    if row.get("unit") != rule["unit"]:
        raise ValueError("수치 단위가 정책과 다릅니다")
    if kind == "limit":
        observed_at = timestamp(row["observed_at"])
        item.update(unit=rule["unit"], observed_at=observed_at.isoformat())
        if "metric" in row:
            metrics = WINDOW_METRICS if rule["unit"] == "percent" else BALANCE_METRICS
            metric = row["metric"]
            if metric not in metrics:
                raise ValueError("사용량 수치 종류가 단위와 다릅니다")
            if (metric == "remainingPct" and not 0 <= value <= 100) or (metric == "usedPct" and value < 0):
                raise ValueError("사용량 백분율 범위 오류")
            item["metric"] = metric
        resets_at = row.get("resets_at")
        if _crossed_reset(observed_at, resets_at, now):
            return collect_issue(key, "stale", item_identity=item["identity"], evidence=item["evidence"])
        if resets_at is not None:
            item["resets_at"] = timestamp(resets_at).isoformat()
    cutoff = rule["threshold"]
    was_warning = previous.get(slot(item), {}).get("state") == WARNING
    margin = rule["recovery_margin"] if was_warning else 0
    if kind == "errors" and state not in (None, "normal", "new_kind"):
        raise ValueError("오류 상태 형식 오류")
    breached = value > cutoff - margin if rule["direction"] == "above" else value < cutoff + margin
    if kind == "errors" and state == "new_kind":
        error_kind = identifier(row["error_kind"])
        if len(error_kind) > 100:
            raise ValueError("오류 종류 식별자가 너무 깁니다")
        return dict(item, state=WARNING, reason=f"new_error.{error_kind}", value=value)
    if breached:
        return dict(item, state=WARNING, reason="threshold", value=value)
    return dict(item, value=value)


def assess(document, policy, now, previous, handoffs=(), *, handoffs_available=True, input_issue=None):
    """Return signals and collection errors. Unobserved domain signals stay unchanged."""
    if input_issue:
        return [collect_issue("collection", input_issue)]
    if not isinstance(document, dict) or type(document.get("schema")) is not int or document["schema"] != 1:
        return [collect_issue("collection", "malformed")]
    try:
        if too_old(document["collected_at"], now, policy["max_age_seconds"]):
            return [collect_issue("collection", "stale")]
        rows, errors = document["items"], document["errors"]
        if not isinstance(rows, list) or not isinstance(errors, list):
            raise ValueError("수집 목록 형식 오류")
    except (ValueError, KeyError, OverflowError):
        return [collect_issue("collection", "malformed")]

    observed, blocked, malformed = {}, set(), set()
    for row in errors:
        try:
            key = identifier(row["source"])
            reason = row["reason"]
            item = collect_issue(key, reason if reason in ERROR_REASONS else "unreadable")
            blocked.add(key)
            observed[slot(item)] = item
        except (ValueError, KeyError, TypeError):
            return [collect_issue("collection", "malformed")]

    seen = set()
    for row in rows:
        try:
            key = identifier(row["key"])
        except (ValueError, KeyError, TypeError):
            return [collect_issue("collection", "malformed")]
        if key in blocked:
            continue
        rule = policy["items"].get(key)
        if rule is None:
            continue
        seen.add(key)
        location, fields = "", {}
        try:
            location = evidence_location(row["evidence"])
            fields = identity(row)
            if row["kind"] != rule["kind"]:
                raise ValueError("수집 항목 종류가 정책과 다릅니다")
            max_age_seconds = policy["max_age_seconds"]
            item = (_prior_limit_for_late_reading(row, fields, previous, now, max_age_seconds)
                    if rule["kind"] == "limit" and row.get("state") != "unsupported" else None)
            if item is None:
                if too_old(row["observed_at"], now, max_age_seconds):
                    item = collect_issue(key, "stale", item_identity=fields, evidence=location)
                else:
                    item = _classify_item(row, rule, now, previous, handoffs, handoffs_available)
        except (ValueError, KeyError, TypeError, OverflowError):
            item = collect_issue(key, "malformed", item_identity=fields, evidence=location)
            malformed.add(key)
        item_slot = slot(item)
        if item_slot in observed:
            malformed.add(key)
        observed[item_slot] = item

    verified = [item for item in observed.values() if item["key"] not in malformed]
    verified.extend(collect_issue(key, "malformed") for key in sorted(malformed))
    verified.extend(collect_issue(key, "missing_item") for key in sorted(policy["items"].keys() - seen - blocked))
    return verified
