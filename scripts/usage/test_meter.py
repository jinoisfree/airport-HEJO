"""In-memory meter regression tests."""

import unittest

from meter import diff, gate_input, job_growth, report
from sources import collect_hermes, gate_counters, session_rows
from usage import DUPLICATE, MISSING, OK, PARTIAL, RESET, UNCLASSIFIED, UNMEASURED, UNSUPPORTED, digest, usage_rows


def row(calls, inputs, output=0, read=0, write=0, *, model="model", session="synthetic session"):
    return {"session_id": session, "model": model, "billing_provider": "provider", "api_call_count": calls,
            "input_tokens": inputs, "output_tokens": output, "cache_read_tokens": read, "cache_write_tokens": write}


def snap(at, rows=(), *, db="store", started=1, source="cron", task_rows=(), hejo=None, gate=None):
    sessions = {}
    for row in rows:
        session = sessions.setdefault(row["session_id"], {"id": row["session_id"], "started_at": started,
            "source": source, "api_call_count": 0, "input_tokens": 0, "output_tokens": 0})
        for field in ("api_call_count", "input_tokens", "output_tokens"):
            session[field] += row[field]
    return {
        "schema": 1, "kind": "snapshot", "captured_at": at, "hejo": hejo, "gate": gate,
        "hermes": {"generation": db, "status": OK,
                   "sessions": session_rows(sessions.values(), {}),
                   "usage": usage_rows(rows, "session"), "tasks": usage_rows([
                       {**{key: value for key, value in row.items() if key != "api_call_count"},
                        "api_calls": row["api_call_count"]} for row in task_rows
                   ], "main")},
    }


def evidence(start, end, *routes):
    return {"schema": 1, "start": start, "end": end, "routes": [
        {"provider": "provider", "model": model, "calls": calls,
         "cache_read_present": read, "cache_write_present": write}
        for model, calls, read, write in routes
    ]}


def run(start, end, amount, job="synthetic job"):
    usage = row(1, amount)
    return diff(snap(start), snap(end, [usage], task_rows=[usage]), job_id=job)


class MeterTests(unittest.TestCase):
    def test_rows_are_summed_by_route_before_diff(self):
        first = [row(1, 10), row(2, 20)]
        second = [row(3, 31), row(2, 22)]
        original = snap(10, first, task_rows=[row(3, 30)])
        target = snap(11, list(reversed(second)), task_rows=[row(5, 53)])
        result = diff(original, target)["usage"]
        self.assertEqual(result["total"]["calls"]["value"], 2)
        self.assertEqual(result["total"]["input_tokens"]["value"], 23)
        self.assertEqual(result["channels"]["scheduled"]["calls"]["value"], 2)
        self.assertEqual(result["reconciliation"], [])
        self.assertNotIn("synthetic session", repr(result))
        self.assertEqual(len(result["sessions"]), 1)
        self.assertEqual(diff(original, snap(12, list(reversed(first))))["usage"]["total"]["calls"]["value"], 0)

    def test_duplicate_vs_missing_and_reset_even_when_grown(self):
        previous = snap(10, [row(3, 40)])
        options = [
            (previous, DUPLICATE),
            (snap(11, []), MISSING),
            (snap(11, [row(2, 30)]), RESET),
            (snap(11, [row(4, 70)], started=2), RESET),
            (snap(11, [row(4, 70)], db="recreated"), RESET),
        ]
        for after, state in options:
            with self.subTest(state=state):
                value = diff(previous, after)["usage"]["total"]["input_tokens"]
                self.assertEqual((value["state"], value["value"]), (state, None))
        persisted = diff(previous, snap(11, [row(4, 70)]))["usage"]
        self.assertEqual(persisted["total"]["input_tokens"]["value"], 30)
        self.assertEqual(persisted["reset_detection"]["state"], UNSUPPORTED)

    def test_reset_takes_precedence_over_missing_in_either_session_order(self):
        labels = sorted(("synthetic first", "synthetic second"), key=digest)
        records = [row(4, 40, session=label) for label in labels]
        before = snap(10, records, source="cli", task_rows=records)
        for missing, reset in (labels, labels[::-1]):
            later_records = [row(4, 40, session=missing), row(9, 90, session=reset)]
            for disappears in (False, True):
                with self.subTest(missing=missing, reset=reset, disappears=disappears):
                    after = snap(11, later_records, source="cli", task_rows=(
                        later_records[1:] if disappears else later_records))
                    hermes = after["hermes"]
                    sessions = {entry["session"]: entry for entry in hermes["sessions"]}
                    sessions[digest(reset)]["started_at"] = 2
                    if disappears:
                        hermes["usage"] = [entry for entry in hermes["usage"] if entry["session"] != digest(missing)]
                    else:
                        sessions[digest(missing)]["counts"]["input_tokens"] = None
                    result = diff(before, after)["usage"]
                    expected_states = [MISSING if label == missing else RESET for label in labels]
                    self.assertEqual([entry["state"] for entry in result["sessions"]], expected_states)
                    (route,) = result["routes"]
                    (task,) = result["tasks"]
                    self.assertEqual(task["state"], RESET)
                    for metrics in (result["total"], route["metrics"], result["channels"]["user"], task["metrics"]):
                        self.assertEqual(metrics["calls"]["state"], RESET)
                        self.assertIsNone(metrics["input_tokens"]["value"])

    def test_cache_evidence_is_per_field_per_route(self):
        result = diff(
            snap(10),
            snap(11, [row(3, 30, read=8), row(2, 10, model="read-only")]),
            evidence(10, 11, ("model", 3, 2, 2), ("read-only", 2, 2, 0)),
        )["usage"]
        routes = {record["model"]: record["metrics"] for record in result["routes"]}
        self.assertEqual(routes["model"]["cache_read_tokens"]["state"], PARTIAL)
        self.assertEqual(routes["model"]["cache_read_tokens"]["value"], 8)
        self.assertEqual(routes["model"]["cache_write_tokens"]["state"], UNMEASURED)
        self.assertEqual(routes["read-only"]["cache_read_tokens"], {"state": OK, "value": 0})
        self.assertEqual(routes["read-only"]["cache_write_tokens"]["state"], UNMEASURED)
        self.assertEqual(result["total"]["cache_read_tokens"]["state"], PARTIAL)

    def test_identical_route_cache_zero_needs_all_calls(self):
        before, after = snap(10), snap(11, [row(3, 30)])
        for proof, state in ((None, UNMEASURED), (evidence(10, 11, ("model", 2, 2, 2)), UNMEASURED),
                             (evidence(10, 11, ("model", 3, 2, 3)), UNMEASURED),
                             (evidence(10, 11, ("model", 3, 3, 3)), OK)):
            self.assertEqual(diff(before, after, proof)["usage"]["total"]["cache_read_tokens"]["state"], state)
        with self.assertRaises(ValueError):
            diff(before, after, evidence(9, 11, ("model", 3, 3, 3)))

    def test_inactive_route_does_not_need_cache_evidence(self):
        inactive = row(1, 10, model="previous-model")
        before = snap(10, [inactive, row(1, 10)], source="desktop")
        after = snap(11, [inactive, row(2, 20, read=7)], source="desktop")
        result = diff(before, after, evidence(10, 11, ("model", 1, 1, 1)))["usage"]
        for metrics in (result["total"], result["channels"]["user"]):
            self.assertEqual(metrics["cache_read_tokens"], {"state": OK, "value": 7})
            self.assertEqual(metrics["cache_write_tokens"], {"state": OK, "value": 0})

    def test_task_reconciliation_and_exact_exclusive_cache(self):
        call = row(1, 10, read=4, write=7)
        without_write = {key: value for key, value in call.items() if key != "cache_write_tokens"}
        proof = evidence(10, 11, ("model", 1, 1, 1))
        measured = diff(snap(10), snap(11, [call], task_rows=[without_write]), proof)
        self.assertEqual(measured["usage"]["tasks"][0]["metrics"]["cache_write_tokens"], {"state": OK, "value": 7})
        gap = diff(snap(10), snap(11, [call], task_rows=[row(1, 9)]), proof)
        self.assertEqual(gap["usage"]["reconciliation"][0]["fields"]["input_tokens"]["state"], UNCLASSIFIED)
        self.assertEqual(gap["usage"]["total"]["input_tokens"]["value"], 10)
        self.assertEqual(report(measured, gap)["tasks"][0]["current"]["input_tokens"]["value"], 9)

    def test_hejo_metrics_and_gate_counters_have_explicit_availability(self):
        def gate(gen, emitted, unknown=0):
            return gate_counters({"schema": 1, "generation": gen,
                                  "counters": {"tokens": {"emitted": emitted, "unknown": unknown}}})

        before = snap(10, hejo={"generation": "hejo", "deliveries": [], "handoffs": []}, gate=gate("one", 2, 1))
        after = snap(20, hejo={"generation": "hejo",
                               "deliveries": [{"id": "one", "state": "done", "finished_at": 9}],
                               "handoffs": [{"id": "one", "state": "reported", "stopped": False,
                                             "reported_at": 19, "finished_at": 16}]}, gate=gate("one", 4))
        result = diff(before, after)
        self.assertEqual(result["user_deliveries"]["value"], {"done": 1, "failed": 0})
        self.assertEqual(result["handoffs"]["value"]["report_delay_seconds"]["value"], [3])
        self.assertEqual(result["alerts"]["value"]["tokens"]["emitted"]["value"], 2)
        self.assertEqual(result["alerts"]["value"]["tokens"]["unknown"],
                         {"state": OK, "value": -1, "before": 1, "after": 0})
        self.assertEqual(result["alerts"]["value"]["tokens"]["duplicates"]["state"], UNSUPPORTED)
        self.assertEqual(diff(before, {**after, "gate": gate("two", 9)})["alerts"]["state"], RESET)
        self.assertEqual(diff(snap(10), snap(20))["handoffs"]["state"], UNSUPPORTED)
        self.assertEqual(result["memory_quality"]["state"], UNMEASURED)

    def test_job_growth_requires_both_thresholds_and_distinguishes_insufficient_history(self):
        history = [run(1, 2, 10), run(2, 3, 20), run(2, 3, 20), run(1, 3, 1000, "other job")]
        policy = dict(factor=2, minimum_increase=20, min_samples=2)
        for amount, expected in ((29, "normal"), (31, "normal"), (35, "increase")):
            current = run(3, 4, amount)
            result = job_growth(history, current, **policy)
            self.assertEqual(gate_input(result, 4, job=current["job"])["items"][0]["state"], expected)
        current = run(3, 4, 35)
        sparse = job_growth(history[:1], current, **policy)
        self.assertEqual(gate_input(sparse, 4, job=current["job"])["items"][0]["state"], "insufficient_baseline")

    def test_gate_does_not_report_reconciliation_errors_as_normal(self):
        current = diff(snap(3), snap(4, [row(1, 20)], task_rows=[row(1, 19)]), job_id="synthetic job")
        growth = job_growth([run(1, 2, 10), run(2, 3, 10)], current,
                            factor=2, minimum_increase=10, min_samples=2)
        report_input = gate_input(growth, 4, job=current["job"])
        self.assertEqual(report_input["items"], [])
        self.assertEqual(report_input["errors"][0]["reason"], "missing_item")

    def test_collect_retries_when_whole_snapshot_changes(self):
        class Reader:
            def __init__(self, revisions):
                self.revisions = iter(revisions)

            def insight_model_usage(self, *, started_since):
                return [row(1, next(self.revisions))]

            def insight_sessions(self, *, started_since, source=None):
                return []

            def call_usage_by_route(self, *, started_after):
                return []

            def auxiliary_usage_by_model_task(self, *, started_after):
                return []

        self.assertEqual(collect_hermes(Reader([10, 11, 11, 11]), {})["status"], OK)
        self.assertNotEqual(collect_hermes(Reader([10, 11, 12, 13]), {})["status"], OK)


if __name__ == "__main__":
    unittest.main()
