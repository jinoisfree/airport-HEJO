"""Compare three consecutive days of isolated workload observations."""

import re

from usage import CACHE, CORE, FIELDS, MISSING, OK, PARTIAL, UNMEASURED, count, index, ordering, reading, timestamp


DAY_SECONDS = 86_400
WORKLOADS = ("conversation", "scheduled", "learning")
QUALITY = ("idle_model_calls", "duplicate_reports", "duplicate_reviews", "arrival_notifications", "facts",
           "corrections", "approvals", "schedules", "sources", "recovery")


def validate_days(days):
    if not isinstance(days, list) or len(days) != 3:
        raise ValueError("연속 3일 구간 필요")
    previous_end = None
    for day in days:
        interval = day["interval"]
        start, end = timestamp(interval["start"]), timestamp(interval["end"])
        if (interval.get("kind") != "diff" or interval.get("schema") != 1 or start is None or end is None
                or end - start != DAY_SECONDS or (previous_end is not None and previous_end != start)):
            raise ValueError("연속 24시간 집계 구간만 비교할 수 있음")
        previous_end = end
        if not re.fullmatch(r"[a-f0-9]{64}", day["input_sha256"]):
            raise ValueError("입력 지문 형식 오류")
        workload = day["workload"]
        if set(workload) != set(WORKLOADS) or any(count(number) is None for number in workload.values()):
            raise ValueError("업무량 형식 오류")
        for field, metric in day["quality"].items():
            state, value = metric["state"], metric["value"]
            if (field not in QUALITY or (state == OK and count(value) is None)
                    or (state != OK and (value is not None or not metric.get("reason")))):
                raise ValueError("품질 관측 형식 오류")


def sum_measurements(rows):
    result = {}
    for field in FIELDS:
        cells = [row[field] for row in rows]
        unavailable = [cell for cell in cells if cell["state"] != OK]
        if unavailable:
            states = ", ".join(sorted({cell["state"] for cell in unavailable}))
            result[field] = reading(UNMEASURED, reason=f"비교에서 제외한 관측 상태 {states}")
        else:
            values = [count(cell["value"]) for cell in cells]
            if None in values:
                raise ValueError("사용량 수치 형식 오류")
            result[field] = reading(OK, sum(values))
    return result


def per_work_item(metrics, units):
    if not units:
        return {field: reading(UNMEASURED, reason="업무 0건") for field in metrics}
    return {field: reading(OK, cell["value"] / units) if cell["state"] == OK else cell
            for field, cell in metrics.items()}


def changes(baseline, current):
    return {field: reading(OK, current[field]["value"] - before["value"])
            if before["state"] == current[field]["state"] == OK
            else reading(UNMEASURED, reason="양쪽 완전 관측이 있는 칸만 비교")
            for field, before in baseline.items()}


def reconciles(total, classified):
    for field in FIELDS:
        before, after = total[field], classified[field]
        if field in CACHE and (before["state"] != OK or after["state"] != OK):
            continue
        if before["state"] != OK or after["state"] != OK or before["value"] != after["value"]:
            return False
    return True


def reconciled_tasks(usage):
    if usage["reconciliation"] or usage["source"]["state"] != OK:
        return None
    routes = index(usage["routes"], ("provider", "model"))
    by_route = {key: [] for key in routes}
    task_keys = set()
    tasks = usage["tasks"]
    for row in tasks:
        task = row["task"]
        route = row["provider"], row["model"]
        key = route, task
        if (row["state"] != OK or key in task_keys or route not in by_route
                or (task != "main" and not task.startswith("aux:"))):
            return None
        task_keys.add(key)
        by_route[route].append(row["metrics"])
    for key, rows in by_route.items():
        if not reconciles(routes[key]["metrics"], sum_measurements(rows)):
            return None
    categorized = sum_measurements([row["metrics"] for row in tasks])
    return tasks if reconciles(usage["total"], categorized) else None


def summarize_usage(days):
    usage = [day["interval"]["usage"] for day in days]
    totals = sum_measurements([day["total"] for day in usage])
    units = sum(sum(day["workload"].values()) for day in days)
    partition = {"main": [], "auxiliary": []}
    partition_verified = True
    for day in usage:
        tasks = reconciled_tasks(day)
        if tasks is None:
            partition_verified = False
            unknown = {field: reading(MISSING, reason="호출 분류의 대조 불일치") for field in FIELDS}
            partition["main"].append(unknown)
            partition["auxiliary"].append(unknown)
            continue
        for task in tasks:
            kind = "main" if task["task"] == "main" else "auxiliary"
            partition[kind].append(task["metrics"])
    return {"total": totals, "work_items": units, "per_work_item": per_work_item(totals, units),
            "classification_verified": partition_verified,
            "by_call_kind": {kind: sum_measurements(rows) for kind, rows in partition.items()}}


def compare_routes(before, after):
    fields = ("provider", "model")
    left = index(before["usage"]["routes"], fields)
    right = index(after["usage"]["routes"], fields)
    observed = {"baseline": [], "current": []}
    common = []
    for key in sorted(left.keys() | right.keys(), key=ordering):
        route = dict(zip(fields, key))
        old, new = left.get(key), right.get(key)
        old_active = old is not None and old["metrics"]["calls"]["value"] != 0
        new_active = new is not None and new["metrics"]["calls"]["value"] != 0
        if old_active and new_active:
            common.append({**route, "baseline": old["metrics"], "current": new["metrics"],
                           "delta": changes(old["metrics"], new["metrics"])})
        elif old_active:
            observed["baseline"].append({**route, "metrics": old["metrics"]})
        elif new_active:
            observed["current"].append({**route, "metrics": new["metrics"]})
    return {"common": common, "unmatched": observed,
            "provider_effect": reading(UNMEASURED, reason="제공자만 바꾼 대조군 없음")}


def compare_days(baseline, current):
    for days in (baseline, current):
        validate_days(days)
    days, failures, exclusions = [], [], []
    for number, (before, after) in enumerate(zip(baseline, current), 1):
        left, right = before["interval"], after["interval"]
        if (before["input_sha256"] != after["input_sha256"] or before["workload"] != after["workload"]
                or (right["start"] - left["start"]) % DAY_SECONDS != 0):
            raise ValueError("같은 입력·시간대·업무량으로 비교해야 함")
        totals = {"baseline": summarize_usage([before]), "current": summarize_usage([after])}
        quality = {}
        for side, day in (("baseline", before), ("current", after)):
            usage = day["interval"]["usage"]
            if not totals[side]["classification_verified"]:
                failures.append({"day": number, "side": side, "field": "usage_reconciliation"})
            for field in FIELDS:
                cell = usage["total"][field]
                if cell["state"] != OK:
                    exclusion = {"day": number, "side": side, "field": field, "observation": cell}
                    exclusions.append(exclusion)
                    if field in CORE:
                        failures.append(exclusion)
            quality[side] = {field: day["quality"].get(field, reading(UNMEASURED, reason="품질 관측 기록 없음"))
                             for field in QUALITY}
            for field, cell in quality[side].items():
                if cell["state"] != OK:
                    exclusions.append({"day": number, "side": side, "field": field, "observation": cell})
                elif cell["value"] > 0:
                    failures.append({"day": number, "side": side, "field": field, "observation": cell})
        days.append({"day": number, "input_sha256": before["input_sha256"], "workload": before["workload"],
                     **totals, "delta": changes(totals["baseline"]["total"], totals["current"]["total"]),
                     "routes": compare_routes(left, right), "quality": quality})
    totals = {"baseline": summarize_usage(baseline), "current": summarize_usage(current)}
    status = "실패" if failures else PARTIAL if exclusions else OK
    return {"schema": 1, "kind": "isolated_three_day_report", "status": status, "days": days, **totals,
            "delta": changes(totals["baseline"]["total"], totals["current"]["total"]),
            "failures": failures, "exclusions": exclusions}
