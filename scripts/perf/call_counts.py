"""Validate fixture-scoped, synthetic N19 call records and count calls."""

import argparse
import json
from pathlib import Path
import sys

from perfkit import count
from scenario_inputs import build


CASE_KINDS = {
    "plain-typing": "history_recalc",
    "history-browsing": "history_recalc",
    "row-updates": "gate_label",
}
ISOLATED_MESSAGE_COUNTS = {"plain-typing": 400, "history-browsing": 30}


def plan(case, raw):
    """Project the pinned scenario onto serial windows for count verification."""
    kind = CASE_KINDS[case]
    scene_name = "stream" if kind == "gate_label" else "typing"
    scene = next(scene for scene in build(raw) if scene["scene"] == scene_name)
    steps = scene["steps"]
    topic = next(step for step in steps if step["event"] == "topics.page")["data"]["items"][0]

    def window(name, action, source, rows=()):
        return dict(window=name, action=action, source=source,
                    topic=topic["id"], project=topic["project_id"], rows=list(rows))

    if case == "plain-typing":
        return [window(step["id"], step["event"], step["id"])
                for step in steps if step["event"] in ("ime.marked", "ime.commit")]
    if case == "history-browsing":
        page = next(step for step in steps if step["event"] == "messages.page")
        marked = [step for step in steps if step["event"] == "ime.marked"][-1]
        return [
            window("history/older-1", "history_older", page["id"]),
            window("history/older-2", "history_older", page["id"]),
            window("history/newer", "history_newer", page["id"]),
            window("history/edit", "history_edit", marked["id"]),
        ]
    page = next(step for step in steps if step["event"] == "messages.page")
    created = next(step for step in steps if step["event"] == "message.created")
    rows = [item["id"] for item in page["data"]["items"]] + [created["data"]["message"]["id"]]
    deltas = [step for step in steps if step["event"] == "message.delta"]
    return [window(step["id"], "row_keys", step["id"], rows) for step in deltas[:2]]


def _require(condition, reason):
    if not condition:
        raise ValueError(reason)


def _unknown(reason):
    return {"status": "unverified", "counts": None, "reason": reason}


def calculate(case, trace, raw):
    """Return counts only if the complete capture matches the selected plan."""
    try:
        return _calculate(case, trace, raw)
    except ValueError as error:
        return _unknown(str(error))


def _calculate(case, trace, raw):
    _require(case in CASE_KINDS, "unknown-case")
    _require(type(trace) is dict and trace.keys() == {"case", "emitted", "dropped", "events"},
             "invalid-envelope")
    _require(trace["case"] == case, "wrong-case")
    _require(count(trace["dropped"]) and trace["dropped"] == 0, "capture-drops-or-unknown")
    events = trace["events"]
    _require(type(events) is list and count(trace["emitted"]) and trace["emitted"] == len(events),
             "event-count-mismatch")
    for seq, event in enumerate(events, 1):
        _require(type(event) is dict and count(event.get("seq")) and event["seq"] == seq,
                 "event-sequence-mismatch")

    records = iter(events)
    per_window = []
    kind = CASE_KINDS[case]
    for spec in plan(case, raw):
        window_id = spec["window"]
        begin = next(records, None)
        _require(begin is not None and begin == dict(spec, kind="begin", seq=begin["seq"]),
                 f"invalid-begin:{window_id}")
        subjects = iter(spec["rows"] if kind == "gate_label" else [None])
        seen = 0
        page_lookup = False
        for record in records:
            _require(record.get("window") == window_id, f"wrong-window:{window_id}")
            if record.get("kind") == "end":
                _require(record.keys() == {"seq", "window", "kind", "calls"}
                         and count(record["calls"]) and record["calls"] == seen,
                         f"call-count-mismatch:{window_id}")
                break
            _require(record.keys() == {"seq", "window", "kind", "row"} and record["kind"] == kind,
                     f"wrong-call:{window_id}")
            if kind == "gate_label" and record["row"] is None:
                _require(seen == 0, f"invalid-page-lookup:{window_id}")
                page_lookup = True
            else:
                _require(not page_lookup and any(subject == record["row"] for subject in subjects),
                         f"invalid-call-order-or-row:{window_id}")
            seen += 1
        else:
            raise ValueError(f"missing-end:{window_id}")
        per_window.append(dict(window=window_id, calls=seen))

    _require(next(records, None) is None, "unexpected-trailing-event")
    counts = dict(metric=kind, calls=sum(item["calls"] for item in per_window), windows=per_window)
    if kind == "gate_label":
        counts["repeated_calls"] = sum(max(0, item["calls"] - 1) for item in per_window)
    return {"status": "verified", "counts": counts}


def _unique_fields(pairs):
    result = {}
    for key, value in pairs:
        _require(key not in result, "duplicate-json-field")
        result[key] = value
    return result


def _isolated_run(lines, raw):
    captures = {}
    appearances = None
    for line in lines:
        if line.startswith("N19 capture "):
            packet = json.loads(line.removeprefix("N19 capture "), object_pairs_hook=_unique_fields)
            _require(type(packet) is dict and packet.keys() == {"loaded_messages", "trace"},
                     "invalid-isolated-envelope")
            trace = packet["trace"]
            case = trace.get("case") if type(trace) is dict else None
            _require(type(case) is str and case in ISOLATED_MESSAGE_COUNTS and case not in captures,
                     "unexpected-or-duplicate-isolated-capture")
            _require(count(packet["loaded_messages"]) and packet["loaded_messages"] == ISOLATED_MESSAGE_COUNTS[case],
                     "unexpected-isolated-message-count")
            result = calculate(case, trace, raw)
            _require(result["status"] == "verified", result.get("reason"))
            captures[case] = [window["calls"] for window in result["counts"]["windows"]]
        elif line.startswith("N19 row appearances: "):
            _require(appearances is None, "duplicate-isolated-appearance")
            appearances = [int(value) for value in line.removeprefix("N19 row appearances: ").split(",")]
    _require(captures.keys() == ISOLATED_MESSAGE_COUNTS.keys() and appearances is not None,
             "missing-isolated-observation")
    return dict(captures, appearances=appearances)


def compare_isolated(baseline_log, candidate_log, raw):
    """Compare the in-process Swift observations, without a product timing verdict."""
    try:
        baseline = _isolated_run(baseline_log, raw)
        candidate = _isolated_run(candidate_log, raw)
        _require(baseline == {
            "plain-typing": [1, 1, 1, 1], "history-browsing": [1, 1, 1, 1], "appearances": [2, 2, 0],
        } and candidate == {
            "plain-typing": [0, 0, 0, 0], "history-browsing": [1, 1, 1, 1], "appearances": [1, 2, 0],
        }, "unexpected-isolated-counts")
        return {"status": "verified", "scope": "isolated-swift-calls",
                "baseline": baseline, "candidate": candidate}
    except ValueError as error:
        return _unknown(str(error))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ("plan", "count"):
        commands.add_parser(command).add_argument("case", choices=CASE_KINDS)
    compare = commands.add_parser("compare-isolated")
    compare.add_argument("baseline", type=Path)
    compare.add_argument("candidate", type=Path)
    args = parser.parse_args()
    try:
        raw = Path(__file__).with_name("fixture.json").read_bytes()
        if args.command == "plan":
            print(json.dumps(plan(args.case, raw), indent=2))
            return 0
        if args.command == "compare-isolated":
            with args.baseline.open(encoding="utf-8") as baseline, args.candidate.open(encoding="utf-8") as candidate:
                result = compare_isolated(baseline, candidate, raw)
        else:
            trace = json.load(sys.stdin, object_pairs_hook=_unique_fields)
            result = calculate(args.case, trace, raw)
    except (OSError, ValueError, RecursionError):
        result = _unknown("unreadable-or-invalid-input")
    print(json.dumps(result, indent=2))
    return 0 if result["status"] == "verified" else 1


if __name__ == "__main__":
    sys.exit(main())
