"""고정 부하의 재생 자료와 U3 비교. 시험 진입점 및 집계 범위는 acceptance.md 참조."""

from __future__ import annotations

import argparse
import asyncio
from collections import Counter
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory


WORKLOAD = Path(__file__).with_name("load_workload.json")
OPERATIONS = (
    "topic_summary",
    "daily_consolidation",
    "source_check",
    "full_resummary",
    "study_review",
)
CALL_OPERATIONS = (*OPERATIONS, "unclassified")
METRICS = ("calls", "input_chars", "estimated_input_with_history_chars")


def read_workload(path: Path = WORKLOAD) -> tuple[dict, str]:
    raw = path.read_bytes()
    return json.loads(raw), hashlib.sha256(raw).hexdigest()


def messages(workload: dict) -> list[dict]:
    """Seeds, timestamps, text and order are independent of the implementation under test."""
    ordinary = workload["ordinary_messages"]
    events = []
    for first, stop, interval in ordinary["runs"]:
        for second in range(first, stop, interval):
            digit = hashlib.sha256(f'{workload["seed"]}:{second}'.encode()).digest()[0]
            events.append({
                "second": second,
                "topic": ordinary["topic"],
                "text": ordinary["messages"][digit % len(ordinary["messages"])],
                "class": "ordinary",
                "expected_memory": ordinary["expected_memory"],
            })
    for event in workload["messages"]:
        prefix = event.get("repeat_character", "") * event.get("repeat_count", 0)
        events.append({**event, "text": prefix + event["text"]})
    return sorted(events, key=lambda event: event["second"])


def memory_events(workload: dict):
    """Include facts with a first-save expectation even when later replaced."""
    for event in workload["messages"]:
        for fact in (*event["expected_memory"], *event.get("superseded", ())):
            yield fact, event


@dataclass(frozen=True)
class ModelCall:
    operation: str
    session: str
    request: str
    response: str | None


@dataclass(frozen=True)
class MemoryEntry:
    topic: str
    text: str


def _observed_metrics(rows: dict) -> dict:
    total = rows["total"]
    unknown = rows["unclassified"]
    has_unclassified = unknown is not None and unknown["calls"] > 0
    observed = [rows[name] for name in CALL_OPERATIONS if rows[name] is not None]
    all_observed = len(observed) == len(CALL_OPERATIONS)
    if total is None and (all_observed or (not has_unclassified and any(row["calls"] for row in observed))):
        rows = {**rows, "total": {metric: sum(row[metric] for row in observed) for metric in METRICS}}
    elif total is not None and total["calls"] == 0 and not all_observed:
        rows = {**rows, "total": None}
    if has_unclassified:
        return {**rows, **dict.fromkeys(OPERATIONS)}
    return rows


def score_calls(calls: list[ModelCall], measured: set[str]) -> dict:
    """Sum observed calls and require full coverage to report an observed zero."""
    counts = Counter(call.operation for call in calls)
    direct: Counter[str] = Counter()
    replayed: Counter[str] = Counter()
    session_history: Counter[str] = Counter()
    for call in calls:
        size = len(call.request)
        direct[call.operation] += size
        replayed[call.operation] += size + session_history[call.session]
        if call.response is not None:
            session_history[call.session] += size + len(call.response)
    rows = {
        name: {
            "calls": counts[name],
            "input_chars": direct[name],
            "estimated_input_with_history_chars": replayed[name],
        } if name in measured or counts[name] else None
        for name in CALL_OPERATIONS
    }
    rows["total"] = {"calls": len(calls), "input_chars": sum(direct.values()),
                     "estimated_input_with_history_chars": sum(replayed.values())}
    return _observed_metrics(rows)


def score_memory(workload: dict, entries: list[MemoryEntry]) -> dict:
    in_topic = {item["fact"]: item["topic"] for item in workload["initial_memory"]}
    for event in workload["messages"]:
        in_topic.update((fact, event["topic"]) for fact in event["expected_memory"])
    expected = workload["oracle"]["expected_present"]
    old_decisions = {fact for event in workload["messages"] for fact in event.get("superseded", [])}
    forbidden = set(workload["oracle"]["forbidden_in_model_input"])
    matches = {fact: [entry for entry in entries if f"[{fact}]" in entry.text]
               for fact in (*expected, *old_decisions, *forbidden)}
    correct = [fact for fact in expected if any(entry.topic == in_topic[fact] for entry in matches[fact])]
    return {
        "correct": correct,
        "missing": [fact for fact in expected if fact not in correct],
        "duplicates": {fact: len(matches[fact]) - 1 for fact in expected if len(matches[fact]) > 1},
        "wrong_topic": sorted(fact for fact in expected if any(entry.topic != in_topic[fact] for entry in matches[fact])),
        "stale_decisions": sorted(fact for fact in old_decisions if matches[fact]),
        "forbidden": sorted(fact for fact in forbidden if matches[fact]),
    }


def make_report(workload: dict, fingerprint: str, source: str, *, calls: list[ModelCall], measured: set[str],
                entries: list[MemoryEntry], first_saved: dict[str, int]) -> dict:
    """Build a report after the replay reaches the same end of the observation window."""
    quality = score_memory(workload, entries)
    return {
        "source": source,
        "workload_sha256": fingerprint,
        "duration_seconds": workload["duration_seconds"],
        "operations": score_calls(calls, measured),
        "quality": quality,
        "forbidden_in_model_input": [fact for fact in workload["oracle"]["forbidden_in_model_input"]
                                     if any(f"[{fact}]" in call.request for call in calls)],
        "freshness": [
            {"fact": fact, "class": event["class"], "seconds": first_saved[fact] - event["second"]
             if fact in first_saved else None}
            for fact, event in memory_events(workload)
        ],
    }


def compare(baseline: dict, changed: dict) -> dict:
    for field in ("workload_sha256", "duration_seconds"):
        if baseline[field] != changed[field]:
            raise ValueError(f"비교할 두 실행의 {field} 값이 다릅니다")
    before_facts = [(row["fact"], row["class"]) for row in baseline["freshness"]]
    after_facts = [(row["fact"], row["class"]) for row in changed["freshness"]]
    if before_facts != after_facts:
        raise ValueError("비교할 두 실행의 최신성 항목이 다릅니다. 같은 재생기로 다시 실행하세요.")
    if any("total" not in report["operations"] for report in (baseline, changed)):
        raise ValueError("전체 호출과 글자 수가 없는 결과입니다. 같은 재생기로 다시 실행하세요.")
    baseline = {**baseline, "operations": _observed_metrics(baseline["operations"])}
    changed = {**changed, "operations": _observed_metrics(changed["operations"])}
    increases = []
    missing = []
    for name in (*OPERATIONS, "total"):
        before, after = baseline["operations"][name], changed["operations"][name]
        if before is None or after is None:
            missing.append(name)
            continue
        for metric in METRICS:
            if after[metric] > before[metric]:
                increases.append({"operation": name, "metric": metric, "delta": after[metric] - before[metric]})
    old_quality, new_quality = baseline["quality"], changed["quality"]
    regressions = [name for name in ("missing", "stale_decisions")
                   if set(new_quality[name]) - set(old_quality[name])]
    if any(count > old_quality["duplicates"].get(fact, 0) for fact, count in new_quality["duplicates"].items()):
        regressions.append("duplicates")
    if set(new_quality["wrong_topic"]) - set(old_quality["wrong_topic"]) - set(new_quality["missing"]):
        regressions.append("wrong_topic")
    scope_breaches = {name: {"memory": report["quality"]["forbidden"], "model_input": report["forbidden_in_model_input"]}
                      for name, report in (("baseline", baseline), ("changed", changed))
                      if report["quality"]["forbidden"] or report["forbidden_in_model_input"]}
    unclassified = {}
    worker_failures = {}
    for name, report in (("baseline", baseline), ("changed", changed)):
        row = report["operations"]["unclassified"]
        unclassified[name] = row["calls"] if row is not None else None
        worker_failures[name] = report.get("replay", {}).get("unexpected_worker_failures")
    return {"baseline": baseline, "changed": changed, "increases_requiring_explanation": increases,
            "unmeasured_operations": missing, "quality_regressions": regressions,
            "scope_breaches": scope_breaches, "unclassified_calls": unclassified,
            "unexpected_worker_failures": worker_failures}


def markdown(comparison: dict) -> str:
    left, right = comparison["baseline"], comparison["changed"]
    lines = [f'부하 SHA-256 `{left["workload_sha256"]}`', f'기준 `{left["source"]}` · 변경 `{right["source"]}`',
             "", "| 업무 | 기준 호출 | 변경 호출 | 기준 글자 | 변경 글자 | 기준 기록 포함 추정 | 변경 기록 포함 추정 |",
             "| --- | ---: | ---: | ---: | ---: | ---: | ---: |"]
    for name in (*CALL_OPERATIONS, "total"):
        baseline, changed = left["operations"][name], right["operations"][name]
        cells = [str(row[key]) if row is not None else "미측정"
                 for key in METRICS for row in (baseline, changed)]
        lines.append(f"| {name} | " + " | ".join(cells) + " |")
    for side, label in (("baseline", "기준"), ("changed", "변경")):
        unclassified = comparison["unclassified_calls"][side]
        if unclassified:
            lines.extend(["", f"{label}에서 미분류 호출 {unclassified}건이 있어 업무별 수치는 미측정입니다."])
    lines.extend(["", "| 품질 | 기준 | 변경 |", "| --- | ---: | ---: |"])
    for field, label in (("correct", "맞음"), ("missing", "빠짐"), ("duplicates", "중복"),
                         ("wrong_topic", "잘못된 주제"), ("stale_decisions", "옛 결정 잔존"), ("forbidden", "범위 밖 기억")):
        counts = [sum(values.values()) if isinstance(values, dict) else len(values)
                  for values in (left["quality"][field], right["quality"][field])]
        lines.append(f"| {label} | {counts[0]} | {counts[1]} |")
    lines.extend(["", "| 기억 | 분류 | 기준 저장까지 초 | 변경 저장까지 초 |", "| --- | --- | ---: | ---: |"])
    current = {row["fact"]: row["seconds"] for row in right["freshness"]}
    for row in left["freshness"]:
        before, after = row["seconds"], current[row["fact"]]
        cells = [str(value) if value is not None else "미저장" for value in (before, after)]
        lines.append(f'| {row["fact"]} | {row["class"]} | {cells[0]} | {cells[1]} |')
    if comparison["quality_regressions"]:
        lines.extend(["", "품질 회귀 " + ", ".join(comparison["quality_regressions"])])
    for name, details in comparison["scope_breaches"].items():
        memory = ", ".join(details["memory"]) or "0"
        inputs = ", ".join(details["model_input"]) or "0"
        lines.extend(["", f"범위 위반({name}) 기억 {memory} · 모델 입력 {inputs}"])
    for name, failures in comparison["unexpected_worker_failures"].items():
        if failures is None:
            lines.extend(["", f"작업기 예외({name}) 미측정"])
        elif failures:
            summary = ", ".join(f"{error} {count}건" for error, count in sorted(failures.items()))
            lines.extend(["", f"작업기 예외({name}) {summary}"])
    return "\n".join(lines)


def run_replay(checkout: Path, source: str) -> dict:
    plugin = checkout.resolve() / "plugin"
    if not (plugin / "tests/fake_hermes.py").is_file():
        raise ValueError("비교할 저장소 사본에 FakeHermes가 없습니다")
    sys.path[:0] = [str(plugin), str(plugin / "tests")]
    with TemporaryDirectory(prefix="hejo-accept-") as directory:
        isolated = Path(directory)
        home = isolated / "home"
        home.mkdir()
        hermes_home = isolated / "hermes"
        hermes_home.mkdir()
        os.environ.update(HOME=str(home), USERPROFILE=str(home), HERMES_HOME=str(hermes_home), TMPDIR=directory)
        for name in ("HEJO_RECALL_VOLUME_UUID", "HEJO_RECALL_MOUNT", "HERMES_DASHBOARD_SESSION_TOKEN"):
            os.environ.pop(name, None)
        import home_guard

        home_guard.install()
        from replay import replay

        try:
            return asyncio.run(replay(*read_workload(), source, hermes_home))
        finally:
            home_guard.assert_clean()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, nargs="?")
    parser.add_argument("changed", type=Path, nargs="?")
    parser.add_argument("--format", choices=("json", "markdown"), default="json")
    parser.add_argument("--replay", type=Path, metavar="CHECKOUT")
    parser.add_argument("--source", help="실행 대상 커밋 전체 해시")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.replay:
        if not args.source or args.baseline or args.changed or args.format != "json":
            parser.error("재생에는 --replay CHECKOUT, --source COMMIT을 지정합니다")
        result = run_replay(args.replay, args.source)
    else:
        if args.baseline is None or args.changed is None or args.source:
            parser.error("비교에는 두 실행의 JSON 파일을 지정합니다")
        result = compare(json.loads(args.baseline.read_bytes()), json.loads(args.changed.read_bytes()))
    output = markdown(result) if args.format == "markdown" else json.dumps(result, ensure_ascii=False, indent=2)
    if args.output is None:
        print(output)
    else:
        with args.output.open("x", encoding="utf-8") as stream:
            stream.write(output + "\n")


if __name__ == "__main__":
    main()
