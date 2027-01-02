"""Pure checks for the fixed workload and comparison of replay observations."""

from __future__ import annotations

import unittest

from load import CALL_OPERATIONS, OPERATIONS, MemoryEntry, ModelCall, compare, make_report, markdown, messages, read_workload, score_calls


class WorkloadTest(unittest.TestCase):
    def test_fixed_source_and_oracle(self):
        fixture, fingerprint = read_workload()
        self.assertEqual(fingerprint, "7d8ac6ee0dfac69078859ce1341ffab42468e2daa58c2020dff32bffa53dbfa3")
        workload = messages(fixture)
        self.assertEqual(len(workload), 265)
        self.assertEqual([event["second"] for event in workload[:3]], [0, 60, 120])
        self.assertEqual(workload[0]["text"], "작업대 위의 남은 종이를 살펴봤어요.")
        self.assertEqual(workload[-1]["second"], 78300)
        self.assertEqual(fixture["duration_seconds"], 86400)
        long = next(event["text"] for event in workload if event["topic"] == "long")
        self.assertGreater(long.index("[빛상자창은세개]"), 60000)
        expected = {fact for event in workload for fact in event["expected_memory"]}
        expected.update(item["fact"] for item in fixture["initial_memory"])
        absent = {fact for event in workload for key in ("superseded", "forbidden") for fact in event.get(key, [])}
        self.assertEqual(expected, set(fixture["oracle"]["expected_present"]))
        self.assertEqual(absent, set(fixture["oracle"]["expected_absent"]))
        self.assertFalse(expected & absent)

    def test_session_replay_counts_history_only_after_success(self):
        calls = [
            ModelCall("topic_summary", "first", "가나다", "라마"),
            ModelCall("daily_consolidation", "first", "바", None),
            ModelCall("source_check", "first", "사아", "자"),
            ModelCall("full_resummary", "second", "차카", "타"),
        ]
        result = score_calls(calls, {"study_review", "unclassified"})
        self.assertEqual(result["daily_consolidation"], {"calls": 1, "input_chars": 1, "estimated_input_with_history_chars": 6})
        self.assertEqual(result["source_check"]["estimated_input_with_history_chars"], 7)
        self.assertEqual(result["full_resummary"]["estimated_input_with_history_chars"], 2)
        self.assertEqual(result["study_review"]["calls"], 0)
        self.assertIsNone(score_calls(calls, set())["study_review"])
        self.assertEqual(result["total"], {"calls": 4, "input_chars": 8, "estimated_input_with_history_chars": 18})

    def test_total_distinguishes_observed_zero_from_absent_or_partial_coverage(self):
        fixture, fingerprint = read_workload()
        observed = make_report(fixture, fingerprint, "observed zero", calls=[], measured={*OPERATIONS, "unclassified"},
                               entries=[], first_saved={})
        absent = make_report(fixture, fingerprint, "no observation", calls=[], measured=set(), entries=[], first_saved={})
        actual_zero = {"calls": 0, "input_chars": 0, "estimated_input_with_history_chars": 0}
        self.assertEqual(observed["operations"]["total"], actual_zero)
        self.assertIsNone(absent["operations"]["total"])

        legacy = {**absent, "operations": {**absent["operations"], "total": actual_zero}}
        for unobserved in (absent, legacy):
            for before, after, row in (
                (observed, unobserved, "| total | 0 | 미측정 | 0 | 미측정 | 0 | 미측정 |"),
                (unobserved, observed, "| total | 미측정 | 0 | 미측정 | 0 | 미측정 | 0 |"),
            ):
                result = compare(before, after)
                self.assertIn("total", result["unmeasured_operations"])
                self.assertEqual(result["increases_requiring_explanation"], [])
                self.assertIn(row, markdown(result))

    def test_positive_calls_keep_their_subtotal_when_other_operations_are_unmeasured(self):
        call = ModelCall("topic_summary", "one", "가나다", "답")
        partial = score_calls([call], {"topic_summary"})
        self.assertEqual(partial["topic_summary"]["calls"], 1)
        self.assertIsNone(partial["source_check"])
        self.assertEqual(partial["total"], {"calls": 1, "input_chars": 3, "estimated_input_with_history_chars": 3})

    def test_old_partial_zero_does_not_create_a_total_or_a_delta(self):
        fixture, fingerprint = read_workload()
        partial_zero = make_report(fixture, fingerprint, "partial zero", calls=[], measured={"topic_summary"},
                                   entries=[], first_saved={})
        self.assertIsNone(partial_zero["operations"]["total"])
        actual_zero = partial_zero["operations"]["topic_summary"]
        legacy = {**partial_zero, "operations": {**partial_zero["operations"], "total": actual_zero}}
        observed = make_report(fixture, fingerprint, "observed", calls=[ModelCall("source_check", "one", "가나다", "답")],
                               measured={*OPERATIONS, "unclassified"}, entries=[], first_saved={})
        for before, after, row in (
            (legacy, observed, "| total | 미측정 | 1 | 미측정 | 3 | 미측정 | 3 |"),
            (observed, legacy, "| total | 1 | 미측정 | 3 | 미측정 | 3 | 미측정 |"),
        ):
            result = compare(before, after)
            self.assertIn("total", result["unmeasured_operations"])
            self.assertEqual(result["increases_requiring_explanation"], [])
            self.assertIn(row, markdown(result))

    def test_legacy_missing_total_can_be_restored_from_fully_observed_rows(self):
        fixture, fingerprint = read_workload()
        calls = [
            ModelCall("topic_summary", "first", "가나다", "라마"),
            ModelCall("daily_consolidation", "first", "바", None),
            ModelCall("source_check", "first", "사아", "자"),
            ModelCall("full_resummary", "second", "차카", "타"),
        ]
        observed = make_report(fixture, fingerprint, "observed", calls=calls, measured={"study_review", "unclassified"},
                               entries=[], first_saved={})
        legacy = {**observed, "source": "legacy", "operations": {**observed["operations"], "total": None}}
        expected = {"calls": 4, "input_chars": 8, "estimated_input_with_history_chars": 18}
        for before, after in ((legacy, observed), (observed, legacy)):
            result = compare(before, after)
            self.assertEqual(result["unmeasured_operations"], [])
            self.assertEqual(result["increases_requiring_explanation"], [])
            self.assertEqual(result["baseline"]["operations"]["total"], expected)
            self.assertEqual(result["changed"]["operations"]["total"], expected)
            self.assertIn("| total | 4 | 4 | 8 | 8 | 18 | 18 |", markdown(result))
        self.assertIsNone(legacy["operations"]["total"])

    def test_legacy_missing_total_can_be_restored_from_partially_observed_rows(self):
        fixture, fingerprint = read_workload()
        calls = [ModelCall("topic_summary", "one", "가나다", "답")]
        expected = {"calls": 1, "input_chars": 3, "estimated_input_with_history_chars": 3}
        for measured in ({"topic_summary"}, set(CALL_OPERATIONS) - {"study_review"}):
            with self.subTest(measured=measured):
                partial = make_report(fixture, fingerprint, "partial", calls=calls, measured=measured,
                                      entries=[], first_saved={})
                legacy = {**partial, "source": "legacy", "operations": {**partial["operations"], "total": None}}
                for before, after in ((legacy, partial), (partial, legacy)):
                    result = compare(before, after)
                    self.assertEqual(result["baseline"]["operations"], result["changed"]["operations"])
                    self.assertEqual(result["baseline"]["operations"]["total"], expected)
                    self.assertEqual(set(result["unmeasured_operations"]), set(OPERATIONS) - measured)
                    self.assertEqual(result["increases_requiring_explanation"], [])
                    self.assertIn("| total | 1 | 1 | 3 | 3 | 3 | 3 |", markdown(result))
                self.assertIsNone(legacy["operations"]["total"])

    def test_legacy_missing_total_with_hidden_operations_remains_unmeasured(self):
        fixture, fingerprint = read_workload()
        calls = [ModelCall("topic_summary", "one", "가나다", "답"), ModelCall("unclassified", "two", "라", "답")]
        report = make_report(fixture, fingerprint, "observed", calls=calls, measured={"unclassified"},
                             entries=[], first_saved={})
        legacy = {**report, "source": "legacy", "operations": {**report["operations"], "total": None}}
        result = compare(legacy, report)
        self.assertIsNone(result["baseline"]["operations"]["total"])
        self.assertEqual(result["baseline"]["operations"]["unclassified"]["calls"], 1)
        self.assertEqual(result["changed"]["operations"]["total"]["calls"], 2)
        self.assertIn("total", result["unmeasured_operations"])
        self.assertEqual(result["increases_requiring_explanation"], [])

    def test_unclassified_request_makes_all_business_totals_unavailable(self):
        fixture, fingerprint = read_workload()
        measured = {*OPERATIONS, "unclassified"}
        before = make_report(fixture, fingerprint, "baseline", calls=[], measured=measured, entries=[], first_saved={})
        unknown = [ModelCall("unclassified", "one", "라", "답")]
        after = make_report(fixture, fingerprint, "changed", calls=unknown, measured=measured, entries=[], first_saved={})
        self.assertTrue(all(after["operations"][name] is None for name in OPERATIONS))
        self.assertEqual(after["operations"]["unclassified"], {
            "calls": 1, "input_chars": 1, "estimated_input_with_history_chars": 1,
        })
        legacy = {**after, "operations": {**before["operations"], **{
            key: after["operations"][key] for key in ("unclassified", "total")
        }}}
        result = compare(before, legacy)
        self.assertEqual(result["unmeasured_operations"], list(OPERATIONS))
        self.assertEqual(result["unclassified_calls"], {"baseline": 0, "changed": 1})
        self.assertIn("변경에서 미분류 호출 1건이 있어 업무별 수치는 미측정입니다.", markdown(result))

    def test_mixed_classification_preserves_totals_and_session_history(self):
        fixture, fingerprint = read_workload()
        measured = {*OPERATIONS, "unclassified"}
        known = ModelCall("topic_summary", "one", "가나다", "답")
        cases = (("one", 8), ("two", 4))
        for unknown_session, total_history in cases:
            with self.subTest(unknown_session=unknown_session):
                unknown = ModelCall("unclassified", unknown_session, "라", "답")
                before = make_report(fixture, fingerprint, "before", calls=[unknown], measured=measured,
                                     entries=[], first_saved={})
                after = make_report(fixture, fingerprint, "after", calls=[known, unknown], measured=measured,
                                    entries=[], first_saved={})
                result = compare(before, after)
                self.assertEqual(after["operations"]["total"], {
                    "calls": 2, "input_chars": 4, "estimated_input_with_history_chars": total_history,
                })
                self.assertTrue(all(after["operations"][name] is None for name in OPERATIONS))
                self.assertEqual(len(result["increases_requiring_explanation"]), 3)
                self.assertIn(f"| total | 1 | 2 | 1 | 4 | 1 | {total_history} |", markdown(result))

    def test_compare_exposes_loss_old_decisions_and_scope_breaches(self):
        fixture, fingerprint = read_workload()
        measured = {*OPERATIONS, "unclassified"}
        before = make_report(fixture, fingerprint, "baseline", calls=[], measured=measured,
                             entries=[MemoryEntry("continuous", "[전시시작은금요일]")],
                             first_saved={"전시시작은금요일": 5420})
        after = make_report(fixture, fingerprint, "changed", measured=measured, first_saved={},
                            calls=[ModelCall("topic_summary", "one", "[시크릿표식은분홍]", "답")], entries=[
                                MemoryEntry("intermittent", "[전시시작은금요일]"),
                                MemoryEntry("continuous", "[전시시작은수요일]"),
                                MemoryEntry("unmanaged", "[관리밖엽서는지붕]"),
                            ])
        result = compare(before, after)
        self.assertEqual(result["quality_regressions"], ["missing", "stale_decisions"])
        self.assertEqual({change["operation"] for change in result["increases_requiring_explanation"]},
                         {"topic_summary", "total"})
        self.assertEqual(result["scope_breaches"], {
            "changed": {"memory": ["관리밖엽서는지붕"], "model_input": ["시크릿표식은분홍"]},
        })
        self.assertEqual(after["quality"]["wrong_topic"], ["전시시작은금요일"])
        self.assertIn("| 전시시작은금요일 | important | 20 | 미저장 |", markdown(result))
        with self.assertRaisesRegex(ValueError, "workload_sha256"):
            compare(before, {**after, "workload_sha256": "different"})

    def test_replaced_fact_stays_in_freshness_but_not_final_quality(self):
        fixture, fingerprint = read_workload()
        report = make_report(fixture, fingerprint, "baseline", calls=[], measured=set(),
                             entries=[MemoryEntry("continuous", "[전시시작은금요일]")],
                             first_saved={"전시시작은수요일": 140, "전시시작은금요일": 5420})
        freshness = report["freshness"]
        self.assertEqual(freshness[0], {"fact": "전시시작은수요일", "class": "important", "seconds": 20})
        self.assertEqual(report["quality"]["stale_decisions"], [])
        self.assertNotIn("전시시작은수요일", report["quality"]["missing"])
        with self.assertRaisesRegex(ValueError, "최신성 항목"):
            compare(report, {**report, "freshness": freshness[1:]})

    def test_duplicate_counts_entries_not_marker_repetitions(self):
        fixture, fingerprint = read_workload()
        correct = MemoryEntry("continuous", "[전시시작은금요일] 두 번 [전시시작은금요일]")
        shared = MemoryEntry("quiet", "[전시시작은금요일]")
        report = make_report(fixture, fingerprint, "observe", calls=[], measured=set(),
                             entries=[correct, shared], first_saved={})
        self.assertEqual(report["quality"]["correct"], ["전시시작은금요일"])
        self.assertEqual(report["quality"]["duplicates"], {"전시시작은금요일": 1})


if __name__ == "__main__":
    unittest.main()
