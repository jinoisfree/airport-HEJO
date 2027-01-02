"""Independent fixed answers and damaged synthetic call captures."""

from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import unittest

import call_counts


def capture(case, windows):
    """Encode a separate hand-specified list of windows and calls."""
    stream = case == "row-updates"
    events = []
    for window, action, source, rows, calls in windows:
        events.append(dict(kind="begin", window=window, action=action, source=source,
                           topic="T000", project="P", rows=rows))
        for row in calls:
            events.append(dict(kind="gate_label" if stream else "history_recalc",
                               window=window, row=row))
        events.append(dict(kind="end", window=window, calls=len(calls)))
    for seq, event in enumerate(events, 1):
        event["seq"] = seq
    return dict(case=case, emitted=len(events), dropped=0, events=events)


def typing(calls):
    return capture("plain-typing", [
        ("typing/2", "ime.marked", "typing/2", [], calls),
        ("typing/3", "ime.marked", "typing/3", [], calls),
        ("typing/4", "ime.marked", "typing/4", [], calls),
        ("typing/5", "ime.commit", "typing/5", [], calls),
    ])


def stream():
    rows = [f"M{number:03d}" for number in range(370, 401)]
    return capture("row-updates", [
        ("stream/3", "row_keys", "stream/3", rows, rows),
        ("stream/4", "row_keys", "stream/4", rows, rows),
    ])


def browsing():
    return capture("history-browsing", [
        ("history/older-1", "history_older", "typing/1", [], [None]),
        ("history/older-2", "history_older", "typing/1", [], [None]),
        ("history/newer", "history_newer", "typing/1", [], [None]),
        ("history/edit", "history_edit", "typing/4", [], [None]),
    ])


def isolated_log(*, baseline):
    def record(trace, loaded_messages):
        return "N19 capture " + json.dumps(dict(trace=trace, loaded_messages=loaded_messages))

    return [
        "unrelated Swift test output",
        record(typing([None] if baseline else []), 400),
        record(browsing(), 30),
        f"N19 row appearances: {2 if baseline else 1},2,0",
    ]


class CallCountsTests(unittest.TestCase):
    raw = Path(__file__).with_name("fixture.json").read_bytes()

    def calculate(self, trace, case=None):
        return call_counts.calculate(case or trace["case"], trace, self.raw)

    def assert_unverified(self, trace, reason, case=None):
        self.assertEqual(self.calculate(trace, case),
                         dict(status="unverified", counts=None, reason=reason))

    def test_plain_typing_counts_marked_and_commit_separately(self):
        result = self.calculate(typing([None]))
        self.assertEqual(result, {
            "status": "verified",
            "counts": dict(metric="history_recalc", calls=4, windows=[
                dict(window="typing/2", calls=1),
                dict(window="typing/3", calls=1),
                dict(window="typing/4", calls=1),
                dict(window="typing/5", calls=1),
            ]),
        })

    def test_history_reads_include_older_newer_and_edit(self):
        self.assertEqual(self.calculate(browsing()), {
            "status": "verified",
            "counts": dict(metric="history_recalc", calls=4, windows=[
                dict(window="history/older-1", calls=1),
                dict(window="history/older-2", calls=1),
                dict(window="history/newer", calls=1),
                dict(window="history/edit", calls=1),
            ]),
        })

    def test_isolated_comparison_verifies_both_inputs_and_uses_expected_counts(self):
        baseline = isolated_log(baseline=True)
        candidate = isolated_log(baseline=False)
        result = call_counts.compare_isolated(baseline, candidate, self.raw)
        self.assertEqual(result, {
            "status": "verified", "scope": "isolated-swift-calls",
            "baseline": {"plain-typing": [1, 1, 1, 1], "history-browsing": [1, 1, 1, 1], "appearances": [2, 2, 0]},
            "candidate": {"plain-typing": [0, 0, 0, 0], "history-browsing": [1, 1, 1, 1], "appearances": [1, 2, 0]},
        })
        for old, new, reason in (
            (candidate, candidate, "unexpected-isolated-counts"),
            (baseline, candidate[:2] + candidate[3:], "missing-isolated-observation"),
            (baseline + [baseline[1]], candidate, "unexpected-or-duplicate-isolated-capture"),
            (baseline, candidate + [candidate[3]], "duplicate-isolated-appearance"),
            (baseline, [line.replace('"loaded_messages": 400', '"loaded_messages": 399') for line in candidate],
             "unexpected-isolated-message-count"),
        ):
            with self.subTest(reason=reason):
                self.assertEqual(call_counts.compare_isolated(old, new, self.raw),
                                 dict(status="unverified", counts=None, reason=reason))

    def test_isolated_comparison_refuses_a_lost_call_even_if_reindexed(self):
        baseline = isolated_log(baseline=True)
        candidate = isolated_log(baseline=False)
        packet = json.loads(candidate[2].removeprefix("N19 capture "))
        trace = packet["trace"]
        trace["events"].pop(1)
        trace["emitted"] -= 1
        for index, event in enumerate(trace["events"], 1):
            event["seq"] = index
        candidate[2] = "N19 capture " + json.dumps(packet)
        self.assertEqual(call_counts.compare_isolated(baseline, candidate, self.raw), {
            "status": "unverified", "counts": None, "reason": "call-count-mismatch:history/older-1",
        })

    def test_stream_repetition_restarts_with_each_body_evaluation(self):
        self.assertEqual(self.calculate(stream()), {
            "status": "verified",
            "counts": dict(metric="gate_label", calls=62, repeated_calls=60, windows=[
                dict(window="stream/3", calls=31),
                dict(window="stream/4", calls=31),
            ]),
        })

    def test_stream_can_count_a_gate_read_before_constructing_rows(self):
        rows = [f"M{number:03d}" for number in range(370, 401)]
        windows = [("stream/3", "row_keys", "stream/3", rows, [None]),
                   ("stream/4", "row_keys", "stream/4", rows, [None])]
        self.assertEqual(self.calculate(capture("row-updates", windows)), {
            "status": "verified",
            "counts": dict(metric="gate_label", calls=2, repeated_calls=0, windows=[
                dict(window="stream/3", calls=1), dict(window="stream/4", calls=1),
            ]),
        })
        for calls, reason in (([None, None], "invalid-page-lookup"),
                              (["M370", None], "invalid-page-lookup"),
                              ([None, "M370"], "invalid-call-order-or-row")):
            with self.subTest(calls=calls):
                altered = [("stream/3", "row_keys", "stream/3", rows, calls), windows[1]]
                self.assert_unverified(capture("row-updates", altered), f"{reason}:stream/3")

    def test_zero_requires_an_explicit_complete_capture(self):
        complete = typing([])
        result = self.calculate(complete)
        self.assertEqual(result["status"], "verified")
        self.assertEqual(result["counts"]["calls"], 0)

        complete["events"].pop()
        self.assert_unverified(complete, "event-count-mismatch")
        complete["emitted"] -= 1
        self.assert_unverified(complete, "missing-end:typing/5")

    def test_missing_call_remains_unknown_after_reindexing(self):
        trace = typing([None])
        trace["events"].pop(1)
        trace["emitted"] -= 1
        for seq, event in enumerate(trace["events"], 1):
            event["seq"] = seq
        self.assert_unverified(trace, "call-count-mismatch:typing/2")

    def test_capture_drops_or_missing_coverage_do_not_return_partial_counts(self):
        trace = stream()
        trace["dropped"] = 1
        self.assert_unverified(trace, "capture-drops-or-unknown")
        trace["dropped"] = False
        self.assert_unverified(trace, "capture-drops-or-unknown")
        self.assert_unverified(dict(case="plain-typing", emitted=0, dropped=0, events=[]),
                               "invalid-begin:typing/2")

    def test_event_order_gap_and_duplicate(self):
        for indices in ((0, 2, 1), (0, 1, 1), (0, 2, 3)):
            with self.subTest(indices=indices):
                trace = typing([None])
                events = trace["events"]
                events[:3] = [events[index] for index in indices]
                self.assert_unverified(trace, "event-sequence-mismatch")

    def test_renumbered_duplicate_reversed_or_unknown_rows(self):
        for first, second in (("M370", "M370"), ("M371", "M370"), ("M000", "M371")):
            with self.subTest(first=first, second=second):
                trace = stream()
                trace["events"][1]["row"] = first
                trace["events"][2]["row"] = second
                self.assert_unverified(trace, "invalid-call-order-or-row:stream/3")

    def test_case_action_and_boundary_identity(self):
        trace = typing([None])
        self.assert_unverified(trace, "wrong-case", "history-browsing")
        for field, value in (("window", "typing/3"), ("action", "ime.commit"),
                             ("source", "typing/4"), ("topic", "T001"), ("project", "Q")):
            with self.subTest(field=field):
                bad = deepcopy(trace)
                bad["events"][0][field] = value
                self.assert_unverified(bad, "invalid-begin:typing/2")
        trace["events"][1]["window"] = "typing/3"
        self.assert_unverified(trace, "wrong-window:typing/2")

    def test_missing_row_coverage_invalidates_full_capture(self):
        trace = stream()
        trace["events"][0]["rows"] = trace["events"][0]["rows"][:-1]
        self.assert_unverified(trace, "invalid-begin:stream/3")

    def test_cli_verifies_complete_input_and_refuses_ambiguous_json(self):
        command = [sys.executable, "-B", str(Path(call_counts.__file__)), "count", "plain-typing"]
        for payload, expected_exit, expected_status in (
            (json.dumps(typing([None])), 0, "verified"),
            ('{"case":"wrong",' + json.dumps(typing([]))[1:], 1, "unverified"),
            ("{", 1, "unverified"),
        ):
            with self.subTest(exit_code=expected_exit, payload=payload[:20]):
                run = subprocess.run(command, input=payload, text=True, capture_output=True, check=False)
                self.assertEqual(run.returncode, expected_exit, run.stderr)
                result = json.loads(run.stdout)
                self.assertEqual(result["status"], expected_status)
                if expected_exit:
                    self.assertIsNone(result["counts"])


if __name__ == "__main__":
    unittest.main()
