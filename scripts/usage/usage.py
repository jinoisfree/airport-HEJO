"""Pure usage aggregation and comparison."""

from collections import defaultdict
import hashlib
import json
import math
import re


FIELDS = ("calls", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens")
CORE = FIELDS[:3]
CACHE = FIELDS[3:]
CHANNELS = ("scheduled", "user", "maintenance", "unclassified")
OK, PARTIAL, UNMEASURED = "측정", "부분 관측", "미측정"
MISSING, RESET, DUPLICATE = "누락", "초기화", "중복"
UNSUPPORTED, UNCLASSIFIED = "미지원", "분류 불가"


def digest(*values):
    encoded = json.dumps(values, separators=(",", ":"), ensure_ascii=True, allow_nan=False)
    return hashlib.sha256(encoded.encode()).hexdigest()


def count(value):
    return value if type(value) is int and value >= 0 else None


def timestamp(value):
    return value if type(value) in (int, float) and math.isfinite(value) else None


def name(value):
    if not isinstance(value, str) or not value:
        return None
    if re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.:+-]{0,119}(?:/[A-Za-z0-9_][A-Za-z0-9_.:+-]{0,119})?", value):
        return value
    return digest(value)


def reading(state, value=None, reason=None):
    result = {"state": state, "value": value}
    if reason:
        result["reason"] = reason
    return result


def compare_tasks(before, after, routes, proof, cause, auxiliary_gap):
    keys = ("task", "provider", "model")
    old = index(before["tasks"], keys)
    new = index(after["tasks"], keys)
    rows = defaultdict(list)
    deltas = {}
    for key in sorted(old.keys() | new.keys(), key=ordering):
        route = key[1:]
        route_issue = measurement_cause(routes[route], cause, auxiliary_gap)
        result = delta(old.get(key), new.get(key), route_issue)
        rows[route].append(result)
        deltas[key] = result
    differences = {}
    for route in routes.keys() | rows.keys():
        diff = {}
        for field in FIELDS[:-1]:
            overall = add([data[field] for _, data in routes.get(route, [])])
            classified = add([data[field] for _, data in rows.get(route, [])])
            if overall is None or classified is None:
                diff[field] = reading(UNCLASSIFIED, reason="대조에 필요한 값 누락")
            elif overall != classified:
                diff[field] = reading(UNCLASSIFIED, overall - classified)
        if diff:
            differences[route] = diff
    tasks = []
    for key, (state, values) in deltas.items():
        route = key[1:]
        partition = route not in differences
        route_proof = [proof[route]] if partition and route in proof else []
        # A route can supply the absent per-task write metric when there is
        # exactly one task that covers its entire measured usage in the interval.
        if partition and len(rows[route]) == 1 and values["cache_write_tokens"] is None:
            values = {**values, "cache_write_tokens": add([data["cache_write_tokens"] for _, data in routes[route]])
                      if routes[route] else None}
        tasks.append({**dict(zip(keys, key)), "metrics": metrics([(state, values)], route_proof, task=True),
                      "state": UNCLASSIFIED if state == OK and not partition else state})
    reconciliation = [{"provider": key[0], "model": key[1], "fields": differences[key]}
                      for key in sorted(differences, key=ordering)]
    return tasks, reconciliation


def counter_changes(old, new, fields):
    old = dict.fromkeys(fields, 0) if old is None else old
    new = {} if new is None else new
    return {field: new[field] - old[field] if None not in (old.get(field), new.get(field)) else None
            for field in fields}


def core_totals(rows):
    return {field: add([row[field] for row in rows]) for field in CORE}


def task_partition(before, after):
    # Voice turns contribute to the session summary. Standalone auxiliary
    # requests contribute to the model rows and their own task counters.
    keys = ("task", "provider", "model")
    old, new = [index(snap["tasks"], keys) for snap in (before, after)]
    counted, separate = [], defaultdict(list)
    for key in sorted(old.keys() | new.keys(), key=ordering):
        changes = counter_changes(old.get(key), new.get(key), CORE)
        if key[0] in ("main", "aux:voice_chat"):
            counted.append(changes)
        else:
            separate[key[1:]].append(changes)
    return core_totals(counted), {route: core_totals(rows) for route, rows in separate.items()}


def session_checks(before, after, session_rows, old_sessions, new_sessions):
    issues, comparable = {}, []
    for key in sorted(old_sessions.keys() | new_sessions.keys()):
        sid, = key
        previous, current = old_sessions.get(key), new_sessions.get(key)
        if previous and current:
            old_start, new_start = previous["started_at"], current["started_at"]
            if None not in (old_start, new_start) and old_start != new_start:
                issues[sid] = RESET
                continue
        records = session_rows[sid]
        activity = records or any(
            row.get("has_calls") or any(row.get("counts", {}).get(field) != 0 for field in CORE)
            for row in (previous, current) if row
        )
        if not activity:
            continue
        if current is None:
            issues[sid] = MISSING
            continue
        if current["started_at"] is None or (previous and previous["started_at"] is None):
            issues[sid] = UNSUPPORTED
            continue
        if not records and current.get("has_calls"):
            issues[sid] = MISSING
            continue
        if any(state not in (OK, RESET) for _, state, _ in records):
            continue
        changes = counter_changes(previous.get("counts", {}) if previous else None, current.get("counts", {}), CORE)
        attributed = core_totals([values for _, _, values in records])
        difference = counter_changes(changes, attributed, CORE)
        active_routes = {route for route, _, values in records if any(value != 0 for value in values.values())}
        comparable.append((sid, changes, difference, active_routes))

    counted, separate = task_partition(before, after)
    empty = dict.fromkeys(CORE, 0)
    separate = {route: values for route, values in separate.items() if values != empty}
    if not separate:
        for sid, _, difference, _ in comparable:
            if difference != empty:
                issues[sid] = MISSING
        return issues, OK, 0

    excess_by_route = defaultdict(list)
    ambiguous, failed = 0, False
    for sid, _, difference, active_routes in comparable:
        if difference == empty:
            continue
        if any(value is None or value < 0 for value in difference.values()):
            issues[sid] = MISSING
            failed = True
        elif len(active_routes) == 1:
            (route,) = active_routes
            excess_by_route[route].append(difference)
        else:
            issues[sid] = MISSING
            ambiguous += 1

    all_summary = core_totals([summary for _, summary, _, _ in comparable])
    all_excess = core_totals([difference for _, _, difference, _ in comparable])
    separate_total = core_totals(list(separate.values()))
    per_route_agrees = all(
        core_totals(excess_by_route.get(route, [])) == separate.get(route, empty)
        for route in excess_by_route.keys() | separate.keys()
    )
    if (failed or ambiguous or None in counted.values() or all_summary != counted
            or None in separate_total.values() or all_excess != separate_total or not per_route_agrees):
        return issues, MISSING, ambiguous
    return issues, OK, ambiguous


def has_activity(values):
    return any(values[field] != 0 for field in FIELDS)


def usage_diff(before, after, start, end, evidence):
    cause = None
    if start == end:
        cause = DUPLICATE
    elif before["generation"] is None or after["generation"] is None:
        cause = UNSUPPORTED
    elif before["generation"] != after["generation"]:
        cause = RESET
    elif before["status"] != OK or after["status"] != OK:
        cause = MISSING
    old_sessions, new_sessions = [index(snap["sessions"], ("session",)) for snap in (before, after)]
    keys = ("session", "provider", "model")
    old, new = [index(snap["usage"], keys) for snap in (before, after)]
    routes, channels = defaultdict(list), defaultdict(list)
    channel_routes = defaultdict(set)
    session_deltas = defaultdict(list)
    entries, model_deltas = [], {}
    for key in sorted(old.keys() | new.keys(), key=ordering):
        session, provider, model = key
        previous = old_sessions.get((session,))
        current = new_sessions.get((session,))
        state, values = delta(old.get(key), new.get(key), cause or (
            MISSING if current is None or (key in old and previous is None) else None))
        model_deltas[key] = state, values
        session_deltas[session].append(((provider, model), state, counter_changes(old.get(key), new.get(key), CORE)))
    issues, aux_state, ambiguous = (({}, cause, 0) if cause else
                                   session_checks(before, after, session_deltas, old_sessions, new_sessions))
    auxiliary_gap = aux_state == MISSING
    for (session, provider, model), (state, values) in model_deltas.items():
        if session in issues:
            state, values = issues[session], dict.fromkeys(FIELDS)
        previous = old_sessions.get((session,))
        current = new_sessions.get((session,))
        channel = (current or previous or {}).get("channel", "unclassified")
        if previous and current and previous["channel"] != channel:
            channel = "unclassified"
        channels[channel].append((state, values))
        if has_activity(values):
            channel_routes[channel].add((provider, model))
        routes[provider, model].append((state, values))
        entries.append({"session": session, "state": state, "channel": channel,
                        "provider": provider, "model": model})
    for session, state in issues.items():
        if session_deltas[session]:
            continue
        previous = old_sessions.get((session,))
        current = new_sessions.get((session,))
        channel = (current or previous)["channel"]
        if previous and current and previous["channel"] != channel:
            channel = "unclassified"
        unavailable = (state, dict.fromkeys(FIELDS))
        channels[channel].append(unavailable)
        channel_routes[channel].add((None, None))
        routes[None, None].append(unavailable)
        entries.append({"session": session, "state": state, "channel": channel, "provider": None, "model": None})
    proof = {key: (add([data["calls"] for _, data in rows]), evidence.get(key))
             for key, rows in routes.items()}
    active_proof = [proof[key] for key, rows in routes.items()
                    if any(has_activity(values) for _, values in rows)]
    total = metrics([row for rows in routes.values() for row in rows], active_proof,
                    cause=cause, auxiliary_gap=auxiliary_gap)
    per_route = [{"provider": p, "model": m, "metrics": metrics(
        rows, [proof[p, m]], cause=cause, auxiliary_gap=auxiliary_gap)}
                 for (p, m), rows in routes.items()]
    by_channel = {channel: metrics(channels[channel], [proof[key] for key in sorted(channel_routes[channel], key=ordering)],
                                   cause=cause, auxiliary_gap=auxiliary_gap)
                  for channel in CHANNELS}
    if channels["unclassified"]:
        by_channel["unclassified"]["classification"] = reading(UNCLASSIFIED, reason="세션 업무 출처 불명")
    tasks, reconciliation = compare_tasks(before, after, routes, proof, cause, auxiliary_gap)
    if cause:
        runs = reading(cause, reason="예약 세션 비교 불가")
    elif any(key not in new_sessions and row["channel"] == "scheduled" for key, row in old_sessions.items()):
        runs = reading(MISSING, reason="기준 예약 세션 행 누락")
    else:
        sessions = [row for key, row in new_sessions.items()
                    if row["channel"] == "scheduled" and key not in old_sessions]
        selected = [row for row in sessions if row["started_at"] is not None and start < row["started_at"] <= end]
        roots = sum(row.get("direct_cron_root", False) for row in selected)
        runs = reading(PARTIAL if roots else UNCLASSIFIED, roots or None,
                       "직접 실행한 예약의 시작 세션만 셈. 그 밖의 실행 회차는 세션 읽기로 확정할 수 없음")
        runs["observed_sessions"] = len(selected)
    return {
        "source": reading(cause or OK), "total": total, "routes": per_route, "channels": by_channel,
        "tasks": tasks, "reconciliation": reconciliation, "sessions": entries, "scheduled_runs": runs,
        "auxiliary_reconciliation": {"state": aux_state, "ambiguous_sessions": ambiguous},
        "reset_detection": reading(UNSUPPORTED, reason=(
            "같은 파일·시작 시각에서 행만 초기화되어 이전 값 이상이면 공개 읽기로 식별 불가"
            if before.get("birth_known") and after.get("birth_known") else
            "파일 생성 시각을 제공하지 않아 파일 번호 재사용을 식별할 수 없고 같은 세션의 행 재생성도 식별 불가"
        )),
    }


def ordering(key):
    return tuple(value or "" for value in key)


def index(rows, keys):
    result = {}
    for row in rows:
        key = tuple(row[field] for field in keys)
        if key in result:
            raise ValueError("스냅샷 중복 키")
        result[key] = row
    return result


def add(values):
    return None if None in values else sum(values)


def usage_rows(rows, mode):
    dimension = "session" if mode == "session" else "task"
    calls_field = "api_call_count" if mode == "session" else "api_calls"
    keys = (dimension, "provider", "model")
    totals = defaultdict(list)
    for row in rows:
        if mode == "session":
            session = row.get("session_id")
            if not isinstance(session, str) or not session:
                raise ValueError("사용량 행의 세션 식별자 누락")
            label = digest(session)
        else:
            label = "main" if mode == "main" else "aux:" + (name(row.get("task")) or "unknown")
        key = (label, name(row.get("billing_provider")), name(row.get("model")))
        totals[key].append({field: count(row.get(calls_field if field == "calls" else field))
                            for field in FIELDS})
    return [{**dict(zip(keys, key)), **{field: add([row[field] for row in totals[key]]) for field in FIELDS}}
            for key in sorted(totals, key=ordering)]


def delta(old, new, cause=None):
    if not cause and new is None:
        cause = MISSING
    values = counter_changes(old, new, FIELDS)
    if not cause and any(value is not None and value < 0 for value in values.values()):
        cause = RESET
    if cause:
        return cause, dict.fromkeys(FIELDS)
    return OK, values


def evidence_by_route(evidence, start, end):
    if evidence is None:
        return {}
    if evidence.get("schema") != 1 or evidence.get("start") != start or evidence.get("end") != end:
        raise ValueError("캐시 근거 구간 불일치")
    result = {}
    for row in evidence["routes"]:
        key = (name(row["provider"]), name(row["model"]))
        values = tuple(count(row[field]) for field in ("calls", "cache_read_present", "cache_write_present"))
        if key in result or None in values or max(values[1:]) > values[0]:
            raise ValueError("캐시 근거 중복 또는 호출 수 오류")
        result[key] = values
    return result


def measurement_cause(rows, cause, auxiliary_gap):
    if cause:
        return cause
    states = {state for state, _ in rows}
    if auxiliary_gap:
        states.add(MISSING)
    return next((state for state in (RESET, MISSING, UNSUPPORTED) if state in states), None)


def metrics(rows, proof=(), *, task=False, cause=None, auxiliary_gap=False):
    cause = measurement_cause(rows, cause, auxiliary_gap)
    result = {}
    for field in CORE:
        value = add([data[field] for _, data in rows])
        result[field] = (reading(cause or MISSING, reason="구간의 차이 계산 불가")
                         if cause or value is None else reading(OK, value))
    for offset, field in enumerate(CACHE, 1):
        values = [data[field] for _, data in rows]
        known = [value for value in values if value is not None]
        complete = proof and all(given is not None and given[0] == given[offset] == calls
                                 for calls, given in proof)
        if cause:
            result[field] = reading(cause, reason="구간의 차이 계산 불가")
        elif task and field == "cache_write_tokens" and not known:
            result[field] = reading(UNSUPPORTED, reason="공개 업무별 집계에 캐시 쓰기 칸 없음")
        elif complete and len(known) == len(values):
            result[field] = reading(OK, sum(known))
        elif sum(known):
            result[field] = reading(PARTIAL, sum(known), "적어도 이 값. 모든 호출의 해당 칸 존재 근거 없음")
        else:
            result[field] = reading(UNMEASURED, reason="명시한 0과 해당 칸이 없음을 구별할 근거 없음")
    return result
