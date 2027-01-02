"""Replay three days of known synthetic provider observations through the meter."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from daily import DAY_SECONDS, QUALITY, compare_days
from meter import diff
from sources import session_rows
from usage import MISSING, OK, PARTIAL, UNMEASURED, digest, reading, usage_rows


START = 1_735_689_600


def snapshot(start, elapsed_days, provider, main_inputs):
    group = {"model": "synthetic-model", "billing_provider": provider}
    main = {**group, "api_calls": 3 * elapsed_days, "input_tokens": main_inputs * elapsed_days,
            "output_tokens": 9 * elapsed_days, "cache_read_tokens": 6 * elapsed_days}
    aux = {**group, "task": "background_review", "api_calls": 2 * elapsed_days,
           "input_tokens": 13 * elapsed_days, "output_tokens": 4 * elapsed_days,
           "cache_read_tokens": elapsed_days}
    model = {**group, "session_id": "synthetic-session", "api_call_count": 5 * elapsed_days,
             "input_tokens": (main_inputs + 13) * elapsed_days, "output_tokens": 13 * elapsed_days,
             "cache_read_tokens": 7 * elapsed_days, "cache_write_tokens": 2 * elapsed_days}
    session = {"id": "synthetic-session", "started_at": start, "source": "cli",
               "api_call_count": main["api_calls"], "input_tokens": main["input_tokens"],
               "output_tokens": main["output_tokens"]}
    return {"schema": 1, "kind": "snapshot", "captured_at": start + elapsed_days * DAY_SECONDS,
            "hermes": {"generation": digest(provider), "status": OK, "birth_known": True,
                       "sessions": session_rows([session], {}), "usage": usage_rows([model], "session"),
                       "tasks": usage_rows([main], "main") + usage_rows([aux], "aux")}}


def replay(start=START, provider="synthetic-provider", main_inputs=36, cache=True):
    frames = [snapshot(start, day, provider, main_inputs) for day in range(4)]
    return [{"input_sha256": digest("synthetic-input", day),
             "workload": {"conversation": 2, "scheduled": 1, "learning": 1},
             "interval": diff(before, after, {
                 "schema": 1, "start": before["captured_at"], "end": after["captured_at"],
                 "routes": [{"provider": provider, "model": "synthetic-model", "calls": 5,
                             "cache_read_present": 5, "cache_write_present": 5}] if cache else [],
             }), "quality": {field: reading(OK, 0) for field in QUALITY}}
            for day, (before, after) in enumerate(zip(frames, frames[1:]))]


class DailyTests(unittest.TestCase):
    def test_three_day_cli_preserves_totals_per_item_and_provider_switch(self):
        before = replay()
        after = replay(START + 7 * DAY_SECONDS, "replacement-provider", main_inputs=20)
        with TemporaryDirectory(prefix="meter-days-") as directory:
            usage = Path(directory) / "usage"
            usage.mkdir()
            baseline, current = usage / "baseline.json", usage / "current.json"
            baseline.write_text(json.dumps(before), encoding="utf-8")
            current.write_text(json.dumps(after), encoding="utf-8")
            output = subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("meter.py")),
                                     "report-days", str(baseline), str(current)], cwd=usage,
                                    check=True, text=True, capture_output=True)
        report = json.loads(output.stdout)
        self.assertEqual(report["status"], OK)
        self.assertEqual(report["baseline"]["work_items"], 12)
        self.assertEqual(report["baseline"]["total"]["input_tokens"], reading(OK, 147))
        self.assertEqual(report["current"]["total"]["output_tokens"], reading(OK, 39))
        self.assertEqual(report["current"]["total"]["cache_read_tokens"], reading(OK, 21))
        self.assertEqual(report["current"]["total"]["cache_write_tokens"], reading(OK, 6))
        self.assertEqual(report["current"]["per_work_item"]["input_tokens"], reading(OK, 8.25))
        self.assertEqual(report["delta"]["input_tokens"], reading(OK, -48))
        self.assertEqual(report["current"]["by_call_kind"]["main"]["calls"], reading(OK, 9))
        self.assertEqual(report["current"]["by_call_kind"]["auxiliary"]["calls"], reading(OK, 6))
        self.assertEqual(report["current"]["by_call_kind"]["auxiliary"]["cache_write_tokens"]["state"], UNMEASURED)
        routes = report["days"][0]["routes"]
        self.assertEqual(routes["common"], [])
        self.assertEqual([row["provider"] for row in routes["unmatched"]["current"]], ["replacement-provider"])
        self.assertEqual(routes["provider_effect"]["state"], UNMEASURED)
        self.assertEqual([day["delta"]["input_tokens"]["value"] for day in report["days"]], [-16] * 3)

    def test_rejects_nonconsecutive_days_mismatched_input_workload_or_time_of_day(self):
        before = replay()
        with self.assertRaisesRegex(ValueError, "시간대"):
            compare_days(before, replay(START + 60))
        for field, value in (("input_sha256", digest("different-input")),
                             ("workload", {"conversation": 1, "scheduled": 1, "learning": 1})):
            after = replay()
            after[1][field] = value
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "같은 입력"):
                compare_days(before, after)
        with self.assertRaisesRegex(ValueError, "연속 24시간"):
            compare_days(before, [before[0], before[0], before[2]])

    def test_missing_core_and_duplicate_reports_fail_but_unobserved_cache_is_excluded(self):
        before = replay()
        after = replay(cache=False)
        del after[0]["quality"]["approvals"]
        report = compare_days(before, after)
        self.assertEqual(report["status"], PARTIAL)
        self.assertEqual(report["delta"]["cache_read_tokens"]["state"], UNMEASURED)
        self.assertEqual({row["field"] for row in report["exclusions"]},
                         {"approvals", "cache_read_tokens", "cache_write_tokens"})

        after[1]["quality"]["duplicate_reports"] = reading(OK, 1)
        after[2]["interval"]["usage"]["total"]["input_tokens"] = reading(MISSING, reason="합성 누락")
        failed = compare_days(before, after)
        self.assertEqual(failed["status"], "실패")
        self.assertEqual({(row["day"], row["field"]) for row in failed["failures"]},
                         {(2, "duplicate_reports"), (3, "input_tokens"), (3, "usage_reconciliation")})
        self.assertEqual(failed["current"]["total"]["input_tokens"]["state"], UNMEASURED)

    def test_external_diff_task_rows_must_reconcile_with_route_and_total(self):
        before = replay()
        after = replay()
        for day in after:
            day["interval"]["usage"]["tasks"] = []

        report = compare_days(before, after)
        self.assertEqual(report["status"], "실패")
        self.assertEqual(report["current"]["total"]["calls"], reading(OK, 15))
        self.assertEqual(report["current"]["by_call_kind"]["main"]["calls"]["state"], UNMEASURED)
        self.assertEqual(report["current"]["by_call_kind"]["auxiliary"]["calls"]["state"], UNMEASURED)
        self.assertEqual(report["failures"], [{"day": day, "side": "current", "field": "usage_reconciliation"}
                                              for day in (1, 2, 3)])

        after = replay()
        usage = after[0]["interval"]["usage"]
        usage["routes"][0]["metrics"]["input_tokens"] = reading(OK, 2)
        self.assertEqual(compare_days(before, after)["failures"],
                         [{"day": 1, "side": "current", "field": "usage_reconciliation"}])
