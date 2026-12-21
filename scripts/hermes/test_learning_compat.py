"""실제 Hermes 없이 학습 실측 판정과 공개되는 줄만 검사한다."""
import io
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from compat_learning import report


OBSERVATIONS = {
    "M1": dict(fresh_created="yes", fresh_clone_created="yes", fresh_turn="failed",
               fresh_clone_turn="complete", fresh_auth="none", fresh_clone_auth="mismatch",
               fresh_has_memory="no", fresh_has_soul="no", fresh_has_skill="no",
               fresh_clone_has_memory="yes", fresh_clone_has_soul="no", fresh_clone_has_skill="no",
               control_has_memory="yes", control_has_soul="yes", control_has_skill="yes",
               fresh_config_keys="_config_version,model"),
    "M2": dict(review_started="yes", review_memory_scope="no", review_requests=2,
               review_saw_marker="no", review_memory_written="no", review_chars=256,
               default_memory_interval=10, default_skill_interval=15),
    "M3": dict(compaction_event="yes", compaction_kind="manual", compaction_keys="kind,session_id",
               compaction_session_changed="none", compaction_session_known="no"),
    "M4": dict(skill_event="yes", skill_actions="create,edit", skill_has_name="no",
               skill_has_session="yes", skill_listed="no"),
    "M5": dict(provider_initialize="yes", provider_prefetch="no", provider_sync_turn="yes",
               provider_memory_write="no", provider_has_session="none", provider_other_homes=0),
}


class LearningTests(unittest.TestCase):
    def check_failure(self, probe, measure):
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertFalse(report(probe, measure))
        self.assertRegex(output.getvalue(), rf"^FAIL learning {probe}: [^\n]+\n\Z")
        self.assertNotIn("private", output.getvalue())

    def test_complete_results_even_if_an_assumption_is_false(self):
        for probe, values in OBSERVATIONS.items():
            with self.subTest(probe=probe):
                output = io.StringIO()
                with redirect_stdout(output):
                    self.assertTrue(report(probe, values.items))
                expected = [f"OBSERVED learning {key}={value}" for key, value in values.items()]
                self.assertCountEqual(output.getvalue().splitlines(), [*expected, f"PASS learning {probe}"])

    def test_missing_duplicate_and_unknown_keys(self):
        for probe, values in OBSERVATIONS.items():
            rows = list(values.items())
            for attempt in (rows[1:], [*rows, rows[0]], [*rows, ("private", "yes")]):
                with self.subTest(probe=probe):
                    self.check_failure(probe, lambda: attempt)

    def test_invalid_values_and_private_data(self):
        for probe, key, invalid in (
            ("M1", "fresh_auth", "private"),
            ("M1", "fresh_config_keys", "model,/private"),
            ("M2", "review_requests", -1),
            ("M2", "review_chars", False),
            ("M2", "default_skill_interval", 1.5),
            ("M3", "compaction_kind", "private\nPASS learning M3"),
            ("M3", "compaction_keys", "session_id,,kind"),
            ("M4", "skill_actions", "private body"),
            ("M5", "provider_initialize", "none"),
            ("M5", "provider_other_homes", "0"),
        ):
            with self.subTest(probe=probe, key=key):
                self.check_failure(probe, {**OBSERVATIONS[probe], key: invalid}.items)

    def test_exception_message_and_partial_results_stay_private(self):
        def interrupted():
            yield "fresh_created", "yes"
            raise RuntimeError("private body")

        self.check_failure("M1", interrupted)


if __name__ == "__main__":
    unittest.main()
