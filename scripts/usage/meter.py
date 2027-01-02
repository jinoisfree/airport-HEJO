"""Hermes/HEJO usage snapshots, interval diffs and side-by-side reports."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
from statistics import median
import sys
import time

from daily import compare_days
from sources import (GATE_FIELDS, HANDOFF_STATES, collect_hermes, extra_labels, gate_counters, generation,
                     handoff_observations, read_hejo)
from usage import (CORE, DUPLICATE, FIELDS, MISSING, OK, PARTIAL, RESET, UNCLASSIFIED, UNMEASURED,
                   UNSUPPORTED, count, digest, evidence_by_route, index, ordering, reading, timestamp, usage_diff)


def snapshot(*, hermes, open_reader, hejo=None, gate=None, labels=None, handoffs=None):
    database = (hermes / "state.db" if hermes.is_dir() else hermes).resolve(strict=True)
    if database != hermes and database.parent != hermes:
        raise ValueError("Hermes DB가 지정 폴더 밖에 있음")
    store_id, birth_known = generation(database)
    known_labels, hejo_data = read_hejo(hejo) if hejo is not None else ({}, None)
    if hejo_data is not None:
        hejo_data["handoffs"] = handoff_observations(handoffs)
    elif handoffs is not None:
        raise ValueError("위임 관측에는 짝의 합성 HEJO 사본 필요")
    known_labels.update(extra_labels(labels or []))
    with open_reader(database, record_init_error=False) as store:
        hermes_data = collect_hermes(store.usage_analytics, known_labels)
    if store_id != generation(database)[0]:
        hermes_data["status"] = "읽는 중 원본 교체"
    return {"schema": 1, "kind": "snapshot", "captured_at": time.time(),
            "hermes": {"generation": store_id, "birth_known": birth_known, **hermes_data},
            "hejo": hejo_data, "gate": gate_counters(gate)}


def delivery_signature(row):
    return row["state"], row["finished_at"], row.get("writer_known", True)


def hejo_diff(before, after, start, end):
    result = {"user_deliveries": reading(UNCLASSIFIED, reason="HEJO 끝난 전달 기록 없음"),
              "handoffs": reading(UNSUPPORTED, reason="HEJO 위임 기록 없음")}
    if before is None or after is None:
        return result
    if start == end or before["generation"] != after["generation"]:
        state = DUPLICATE if start == end else RESET
        return {key: reading(state, reason="HEJO의 다른 구간을 비교할 수 없음") for key in result}
    if before["deliveries"] is not None and after["deliveries"] is not None:
        previous = {row["id"]: delivery_signature(row) for row in before["deliveries"]}
        rows = [row for row in after["deliveries"] if previous.get(row["id"]) != delivery_signature(row)]
        known = [row for row in rows if row.get("writer_known", True)]
        if any(row["finished_at"] is None for row in known):
            result["user_deliveries"] = reading(MISSING, reason="끝난 전달의 시각 누락")
        else:
            counts = {state: sum(row["state"] == state for row in known) for state in ("done", "failed")}
            if len(known) == len(rows):
                result["user_deliveries"] = reading(OK, counts)
            else:
                reason = "일반 전달 중 작성자가 미상인 건의 사용자 여부를 확인할 수 없음"
                result["user_deliveries"] = reading(PARTIAL, counts if known else None, reason)
                result["user_deliveries"]["unknown_writer_count"] = len(rows) - len(known)
    if before["handoffs"] is not None and after["handoffs"] is not None:
        rows = after["handoffs"]
        states = {state: sum(row["state"] == state for row in rows) for state in HANDOFF_STATES}
        states["stopped"] = sum(row["stopped"] for row in rows)
        previous = {row["id"]: row["reported_at"] for row in before["handoffs"]}
        ending = [row for row in rows if row["state"] == "reported"
                  and (row["id"] not in previous or previous[row["id"]] != row["reported_at"])]
        durations = [row["reported_at"] - row["finished_at"] for row in ending
                     if row["reported_at"] is not None and row["finished_at"] is not None
                     and row["reported_at"] >= row["finished_at"]]
        if len(durations) == len(ending):
            latency = reading(OK, sorted(durations))
        elif durations:
            latency = reading(PARTIAL, sorted(durations), "일부 위임의 작업 완료 시각이 없거나 순서가 어긋남")
        else:
            latency = reading(UNSUPPORTED, reason="위임 완료와 보고의 시각 기록 없음")
        result["handoffs"] = reading(OK, {"states": states, "report_delay_seconds": latency})
    return result


def gate_diff(before, after, start, end):
    if before is None or after is None:
        return reading(UNSUPPORTED, reason="GATE 사건 종류·전달·중복 기록 없음")
    if start == end or before["generation"] != after["generation"]:
        return reading(DUPLICATE if start == end else RESET, reason="GATE의 다른 구간을 비교할 수 없음")
    old, new = before["counters"], after["counters"]
    result = {}
    for key in sorted(old.keys() | new.keys()):
        counters = {}
        for field in GATE_FIELDS:
            previous = old[key].get(field) if key in old else 0
            current = new.get(key, {}).get(field)
            if previous is None or current is None:
                counters[field] = reading(UNSUPPORTED, reason="해당 사건 기록 없음")
            elif field in ("acknowledged", "unknown"):
                counters[field] = reading(OK, current - previous)
                counters[field].update(before=previous, after=current)
            elif current < previous:
                counters[field] = reading(RESET, reason="사건 계수 감소")
            else:
                counters[field] = reading(OK, current - previous)
        result[key] = counters
    return reading(OK, result)


def diff(before, after, evidence=None, *, job_id=None):
    if any(row.get("schema") != 1 or row.get("kind") != "snapshot" for row in (before, after)):
        raise ValueError("스냅샷 형식 오류")
    start, end = timestamp(before["captured_at"]), timestamp(after["captured_at"])
    if start is None or end is None or start > end or (start == end and before != after):
        raise ValueError("스냅샷 순서 오류")
    hermes = usage_diff(before["hermes"], after["hermes"], start, end, evidence_by_route(evidence, start, end))
    if job_id is not None and (not isinstance(job_id, str) or not job_id.strip()):
        raise ValueError("업무 식별자 형식 오류")
    return {"schema": 1, "kind": "diff", "start": start, "end": end, "usage": hermes,
            "job": None if job_id is None else digest(job_id),
            **hejo_diff(before.get("hejo"), after.get("hejo"), start, end),
            "alerts": gate_diff(before.get("gate"), after.get("gate"), start, end),
            "memory_quality": reading(UNMEASURED, reason="ACCEPT의 같은 부하 정답표로만 측정")}


def _validate_diffs(*runs):
    if any(run.get("kind") != "diff" or run.get("schema") != 1 for run in runs):
        raise ValueError("비교 보고 형식 오류")


def report(baseline, current):
    _validate_diffs(baseline, current)
    keys = ("task", "provider", "model")
    old = index(baseline["usage"]["tasks"], keys)
    new = index(current["usage"]["tasks"], keys)
    missing = dict.fromkeys(FIELDS, reading(UNCLASSIFIED, reason="이 구간의 업무 행 없음"))
    tasks = [{**dict(zip(keys, key)), "baseline": old.get(key, {}).get("metrics", missing),
              "current": new.get(key, {}).get("metrics", missing)}
             for key in sorted(old.keys() | new.keys(), key=ordering)]
    return {"schema": 1, "kind": "report", "tasks": tasks, "baseline": baseline, "current": current}


def _job_tokens(run):
    usage = run["usage"]
    metrics = usage["total"]
    if usage["reconciliation"] or any(metrics[field]["state"] != OK for field in CORE):
        return None
    return sum(metrics[field]["value"] for field in CORE[1:])


def job_growth(history, current, *, factor, minimum_increase, min_samples):
    _validate_diffs(*history, current)
    if (timestamp(factor) is None or factor <= 1 or not count(minimum_increase) or not count(min_samples)):
        raise ValueError("업무 경보 기준 오류")
    job = current.get("job")
    if not job:
        raise ValueError("같은 작업의 실행을 비교하려면 업무 식별자가 필요함")
    previous = {}
    last_end = None
    for run in sorted(history, key=lambda row: (row["start"], row["end"])):
        if run.get("job") != job:
            continue
        period = run["start"], run["end"]
        if period in previous:
            if previous[period] != run:
                raise ValueError("같은 구간의 기준 기록 충돌")
            continue
        if (period[0] >= period[1] or period[1] > current["start"]
                or (last_end is not None and period[0] < last_end)):
            raise ValueError("업무 비교 구간 겹침 또는 역전")
        previous[period] = run
        last_end = period[1]
    latest = _job_tokens(current)
    if latest is None:
        return {"total": reading(UNCLASSIFIED, reason="현 작업의 전체 입력·출력을 확인할 수 없음")}
    values = [sample for sample in map(_job_tokens, previous.values()) if sample is not None]
    if len(values) < min_samples:
        return {"total": reading("기준 부족", reason="비교할 같은 작업의 측정 구간 부족")}
    baseline = median(values)
    alert = latest >= baseline * factor and latest - baseline >= minimum_increase
    return {"total": reading("경고" if alert else "정상",
                             {"baseline": baseline, "current": latest, "samples": len(values)})}


def gate_input(growth, end, *, job):
    at = datetime.fromtimestamp(end, timezone.utc).isoformat()
    states = {"정상": "normal", "경고": "increase", "기준 부족": "insufficient_baseline"}
    items, errors = [], []
    for task, result in growth.items():
        key = "tokens." + digest(job, task)
        state = states.get(result["state"])
        if state is None:
            errors.append({"source": key, "reason": "missing_item"})
            continue
        item = {"key": key, "kind": "tokens", "state": state, "unit": "tokens", "observed_at": at,
                "evidence": "meter:" + digest(job, task, end)}
        if result["value"] is not None:
            item["value"] = result["value"]["current"]
        items.append(item)
    return {"schema": 1, "collected_at": at, "items": items, "errors": errors}


def _unique(pairs):
    values = {}
    for key, value in pairs:
        if key in values:
            raise ValueError("JSON 중복 키")
        values[key] = value
    return values


def _invalid_number(_):
    raise ValueError("JSON 수치 형식 오류")


def _load(path):
    if path is None:
        return None
    with path.open(encoding="utf-8") as stream:
        return json.load(stream, object_pairs_hook=_unique, parse_constant=_invalid_number)


def _write_snapshot(path, value):
    data = json.dumps(value, ensure_ascii=False, allow_nan=False) + "\n"
    # A snapshot is append-only at the file level. Exclusive creation prevents
    # replacement of an earlier observation and sets permissions before writing.
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


def _compat_capture_root():
    # The compatibility script creates a private hcc directory and removes it at exit.
    home = Path(os.environ.get("HERMES_HOME", ""))
    root = home.parent.parent
    if (not root.is_absolute() or root.parent.resolve() != Path("/tmp").resolve()
            or not re.fullmatch(r"hcc\.[A-Za-z0-9]{6}", root.name)
            or home != root / "h/.hermes" or Path(os.environ.get("HOME", "")) != root / "h"
            or Path(os.environ.get("TMPDIR", "")) != root / "tmp"):
        raise ValueError("격리 호환 시험 환경이 필요함")
    resolved = root.resolve(strict=True)
    if resolved != root.parent.resolve() / root.name:
        raise ValueError("격리 호환 시험 폴더가 다른 곳을 가리킴")
    return resolved


def _capture_path(root, path):
    if path is None:
        return None
    target = path.resolve()
    if target == root or not target.is_relative_to(root):
        raise ValueError("계측 경로가 임시 폴더 밖에 있음")
    return target


class PrivateArguments(argparse.ArgumentParser):
    def error(self, _message):
        self.exit(2, "사용량 계측 인자 형식 오류. meter.py --help에서 명령을 확인하세요.\n")


def main(argv=None, *, fixture_root=None, fixture_reader=None):
    parser = PrivateArguments(prog="meter.py", description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("snapshot", help="격리 호환 시험에서만 읽기 스냅샷 생성")
    capture.add_argument("--hermes", type=Path, required=True, help="Hermes state.db 또는 해당 폴더")
    capture.add_argument("--hejo", type=Path, help="HEJO DB의 명시적 경로")
    capture.add_argument("--gate", type=Path, help="GATE --status JSON 사본")
    capture.add_argument("--labels", type=Path, help="세션 지문별 업무 분류 JSON")
    capture.add_argument("--handoffs", type=Path, help="합성 위임 관측 JSON 사본")
    capture.add_argument("--output", type=Path, required=True)
    compare = commands.add_parser("diff")
    compare.add_argument("before", type=Path)
    compare.add_argument("after", type=Path)
    compare.add_argument("--cache-evidence", type=Path)
    compare.add_argument("--job-id", help="단일 작업 실행들을 묶을 운영자가 정한 고정 식별자")
    summarize = commands.add_parser("report")
    summarize.add_argument("baseline", type=Path)
    summarize.add_argument("current", type=Path)
    summarize.add_argument("--history", action="append", type=Path, default=[])
    summarize.add_argument("--factor", type=float)
    summarize.add_argument("--minimum-increase", type=int)
    summarize.add_argument("--min-samples", type=int)
    summarize.add_argument("--gate-input", action="store_true", help="보고 대신 GATE 공통 입력 JSON 출력")
    daily = commands.add_parser("report-days", help="같은 합성 부하의 연속 3일 집계 비교")
    daily.add_argument("baseline", type=Path)
    daily.add_argument("current", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "snapshot":
            root = _compat_capture_root() if fixture_root is None else fixture_root.resolve(strict=True)
            hermes, hejo, gate, labels, handoffs, output = (
                _capture_path(root, path) for path in
                (args.hermes, args.hejo, args.gate, args.labels, args.handoffs, args.output)
            )
            if fixture_reader is None:
                from persistence_assembly import open_persistence_reader
            else:
                open_persistence_reader = fixture_reader
            value = snapshot(hermes=hermes, hejo=hejo, gate=_load(gate), labels=_load(labels), handoffs=_load(handoffs),
                             open_reader=open_persistence_reader)
            _write_snapshot(output, value)
            return 0 if value["hermes"]["status"] == OK else 1
        if args.command == "diff":
            value = diff(_load(args.before), _load(args.after), _load(args.cache_evidence), job_id=args.job_id)
        elif args.command == "report-days":
            value = compare_days(_load(args.baseline), _load(args.current))
        else:
            current = _load(args.current)
            value = report(_load(args.baseline), current)
            thresholds = (args.factor, args.minimum_increase, args.min_samples)
            if args.gate_input or args.history or any(v is not None for v in thresholds):
                growth = job_growth([_load(p) for p in args.history], current, factor=args.factor,
                                    minimum_increase=args.minimum_increase, min_samples=args.min_samples)
                value["token_growth"] = growth
                value["gate_input"] = gate_input(growth, current["end"], job=current["job"])
                if args.gate_input:
                    value = value["gate_input"]
        print(json.dumps(value, ensure_ascii=False, allow_nan=False))
    except Exception as exc:
        # Database errors can include paths and account details.
        print(f"사용량 계측 실패 ({type(exc).__name__}). 입력 형식과 원본 접근을 확인하세요.", file=sys.stderr)
        return 1
    return int(args.command == "report-days" and bool(value["failures"]))


if __name__ == "__main__":
    raise SystemExit(main())
