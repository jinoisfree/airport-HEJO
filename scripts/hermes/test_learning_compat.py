"""실제 Hermes 없이 학습 실측 판정과 공개되는 줄만 검사한다."""
import io
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from compat_learning import Learning, ProbeFailure, report


OBSERVATIONS = {
    "M1": dict(fresh_created="yes", fresh_clone_created="yes", fresh_turn="failed",
               fresh_clone_turn="complete", fresh_auth="none", fresh_clone_auth="mismatch",
               fresh_has_memory="no", fresh_has_soul="no", fresh_has_skill="no",
               fresh_clone_has_memory="yes", fresh_clone_has_soul="no", fresh_clone_has_skill="no",
               control_has_memory="yes", control_has_soul="yes", control_has_skill="yes",
               fresh_config_keys="_config_version,model"),
    "M2": dict(review_started="yes", review_memory_scope="no", review_requests=2,
               review_skill_scope="none", review_memory_tool_result="none",
               review_saw_marker="no", review_memory_written="no", review_chars=256,
               default_memory_interval=10, default_skill_interval=15),
    "M3": dict(compaction_event="yes", compaction_kind="manual", compaction_keys="kind,session_id",
               compaction_turns=1,
               compaction_session_changed="none", compaction_session_known="no"),
    "M4": dict(skill_event="yes", skill_actions="create,edit", skill_has_name="no",
               skill_tool_result="ok",
               skill_has_session="yes", skill_listed="no"),
    "M5": dict(provider_initialize="yes", provider_prefetch="no", provider_sync_turn="yes",
               provider_memory_tool_result="error",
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
            ("M2", "default_memory_interval", "none"),
            ("M2", "review_skill_scope", True),
            ("M2", "review_memory_tool_result", "unknown"),
            ("M3", "compaction_turns", 0),
            ("M3", "compaction_kind", "private\nPASS learning M3"),
            ("M3", "compaction_keys", "session_id,,kind"),
            ("M4", "skill_actions", "private body"),
            ("M4", "skill_tool_result", "none"),
            ("M5", "provider_memory_tool_result", "yes"),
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

    def test_optional_results_and_unset_intervals(self):
        for probe, values in (
            ("M2", dict(default_memory_interval="unset", default_skill_interval="unset",
                        review_skill_scope="no", review_memory_tool_result="ok")),
            ("M2", dict(review_skill_scope="yes", review_memory_tool_result="error")),
            ("M4", dict(skill_tool_result="error")),
            ("M5", dict(provider_memory_tool_result="none")),
            ("M5", dict(provider_memory_tool_result="ok")),
        ):
            with self.subTest(values=values), redirect_stdout(io.StringIO()):
                self.assertTrue(report(probe, {**OBSERVATIONS[probe], **values}.items))


class DriverTests(unittest.TestCase):
    def setUp(self):
        self.session = SimpleNamespace(hermes_session_id="sample")
        self.driver = Learning.__new__(Learning)
        self.driver.prepare = Mock()
        self.driver.open_session = Mock(return_value=self.session)
        self.driver.turn = Mock(return_value=True)
        self.driver.events = Mock(return_value=[])
        self.driver.runner = Mock()
        self.driver.admin = Mock()
        self.driver.admin.list_skills.return_value = []
        self.driver.log = Mock()
        self.driver.home = Path("sample")
        self.driver.turns = 0
        self.driver.review_rows = []
        self.driver.skill_events = []

    def test_review_stops_at_skill_signal_then_compresses_same_session(self):
        events = {"post_llm_call": [], "pre_background_review": [], "on_skill_lifecycle": []}
        self.driver.events.side_effect = lambda probe, event: events[event]
        log = []

        def turn(session, text):
            self.assertIs(session, self.session)
            if text == "[[learn:plain]]":
                return True
            skill = bool(log)
            events["post_llm_call"].append({"extra": {"skill_review_due": skill}})
            events["pre_background_review"].append({"extra": {"review_memory": not skill}})
            entry = dict(memory="no" if skill else "yes", skill="yes" if skill else "no",
                         saw_marker="yes", chars="16" if skill else "32")
            log.extend([dict(entry, results="none"),
                        dict(entry, results="skill_manage:error" if skill else "memory:ok")])
            return True

        self.driver.turn.side_effect = turn
        config = SimpleNamespace(DEFAULT_CONFIG={"memory": {"nudge_interval": 8}})
        with patch.dict(sys.modules, {"hermes_cli.config": config}), \
                patch("compat_learning.model_rows", return_value=log), \
                patch("compat_learning.contains", return_value=True):
            values = dict(self.driver.review())
        self.assertEqual(values, dict(review_started="yes", review_memory_scope="yes",
                                      review_skill_scope="yes", review_memory_tool_result="ok",
                                      review_requests=4, review_saw_marker="yes", review_chars=32,
                                      review_memory_written="yes", default_memory_interval=8,
                                      default_skill_interval="unset"))
        self.assertEqual(dict(self.driver.skill()), dict(skill_tool_result="error", skill_event="no",
                                                        skill_actions="none", skill_has_name="none",
                                                        skill_has_session="none", skill_listed="no"))
        self.driver.events.side_effect = None
        self.driver.runner.compress.side_effect = [None, None, {}]
        self.assertEqual(dict(self.driver.compression())["compaction_turns"], 4)
        self.driver.open_session.assert_called_once_with("hejo-learn")
        self.assertEqual(self.driver.turn.call_count, 4)

    def test_noop_stops_after_twelve_more_turns(self):
        self.driver.session = self.session
        self.driver.turns = 1
        self.driver.runner.compress.return_value = None
        with self.assertRaisesRegex(ProbeFailure, "압축 미실행"):
            dict(self.driver.compression())
        self.assertEqual(self.driver.turn.call_count, 12)
        self.assertEqual(self.driver.runner.compress.call_count, 13)

    def test_review_stops_after_four_turns_without_skill_signal(self):
        events = {"post_llm_call": [], "pre_background_review": [], "on_skill_lifecycle": []}
        self.driver.events.side_effect = lambda probe, event: events[event]

        def review(before):
            events["post_llm_call"].append({"extra": {"skill_review_due": None}})
            events["pre_background_review"].append({"extra": {"review_memory": True}})
            return [dict(saw_marker="no", chars="10", results="none")]

        self.driver.wait_review = review
        config = SimpleNamespace(DEFAULT_CONFIG={})
        with patch.dict(sys.modules, {"hermes_cli.config": config}), \
                patch("compat_learning.model_rows", return_value=[]), \
                patch("compat_learning.contains", return_value=False):
            values = dict(self.driver.review())
        self.assertEqual(values["review_skill_scope"], "none")
        self.assertEqual(self.driver.turn.call_count, 4)

    def test_missing_offer_or_unknown_result_fails_even_if_listed(self):
        self.driver.admin.list_skills.return_value = [SimpleNamespace(name="hejo-probe-skill")]
        for offer in ("no", "yes"):
            self.driver.review_rows = [dict(skill=offer, results="memory:ok")]
            with self.assertRaises(ProbeFailure):
                dict(self.driver.skill())

    def test_provider_waits_for_own_write_and_ignores_earlier_turn(self):
        other = dict(home="hejo-learn", event="on_memory_write", session_id="sample")
        own = dict(home="hejo-provider", event="on_memory_write", session_id="sample")
        self.driver.events.side_effect = [[other], [other, own]]
        prior = [dict(results="memory:error")]
        with patch("compat_learning.model_rows", side_effect=[prior, [*prior, dict(results="memory:ok")]]), \
                patch("compat_learning.time.sleep") as sleep:
            values = dict(self.driver.provider())
        sleep.assert_called_once()
        self.assertEqual(values["provider_memory_tool_result"], "ok")
        self.assertEqual(values["provider_memory_write"], "yes")
        self.assertEqual(values["provider_other_homes"], 1)

    def test_provider_wait_ends_at_five_seconds(self):
        with patch("compat_learning.model_rows", return_value=[]), \
                patch("compat_learning.time.monotonic", side_effect=[10, 10, 15]), \
                patch("compat_learning.time.sleep") as sleep:
            values = dict(self.driver.provider())
        sleep.assert_called_once()
        self.assertEqual(values["provider_memory_write"], "no")
        self.assertEqual(values["provider_memory_tool_result"], "none")


if __name__ == "__main__":
    unittest.main()
