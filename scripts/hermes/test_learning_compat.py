"""실제 Hermes 없이 학습 실측 판정과 공개되는 줄만 검사한다."""
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from compat_learning import Learning, ProbeFailure, report, run_learning
from check_compat import Report, run_static


OBSERVATIONS = {
    "M1": dict(fresh_created="yes", fresh_clone_created="yes", fresh_turn="failed",
               fresh_clone_turn="complete", fresh_auth="none", fresh_clone_auth="mismatch",
               fresh_has_memory="no", fresh_has_soul="no", fresh_has_skill="no",
               fresh_clone_has_memory="yes", fresh_clone_has_soul="no", fresh_clone_has_skill="no",
               control_has_memory="yes", control_has_soul="yes", control_has_skill="yes",
               fresh_toolsets="memory,web", fresh_enabled="memory", fresh_needs_connection="web",
               control_toolsets="memory", control_enabled="memory", control_needs_connection="none",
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
    "M6": dict(auto_compaction="unobserved", auto_compaction_event="no", auto_compaction_session_known="none"),
}


class LearningTests(unittest.TestCase):
    def test_optional_hooks_are_independent_of_each_other_and_required_members(self):
        hooks = ["post_compaction", "on_skill_lifecycle"]
        with tempfile.TemporaryDirectory() as directory, redirect_stdout(io.StringIO()):
            root = Path(directory)
            for file, value in (
                ("surface.json", dict(imports=[], plugin_context=dict(required=True, members=["register_hook"],
                                                                     optional_hooks=hooks),
                                      gateway=dict(methods=[], required_capabilities=[], protocol="test"))),
                ("hermes_cli/data/plugin_api.json", dict(groups=[dict(entries=["hermes_cli.plugins:PluginContext"])])),
                ("apps/shared/src/gateway-contract.openrpc.json", {}),
                ("tests/hermes_cli/serve_handler_ledger.json", []),
            ):
                path = root / file
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps(value))
            (root / "gateway").mkdir()
            (root / "gateway/contract.py").write_text("PROTOCOL = 'test'")
            (root / "hermes_cli/subcommands").mkdir()
            (root / "hermes_cli/subcommands/gateway.py").write_text('"attach", "--json"')
            (root / "hermes_cli/chat_launch.py").write_text("hermes_command = None")
            for supported in ([], hooks[:1], hooks[1:], hooks, None):
                (root / "hermes_cli/plugins_context.py").write_text(
                    "class PluginContext:\n    def register_hook(self): pass" if supported is not None else "")
                (root / "hermes_cli/plugins.py").write_text(
                    f"VALID_HOOKS: set[str] = {set(supported if supported is not None else hooks)!r}")
                result = Report()
                run_static(root, root / "surface.json", result)
                self.assertEqual(result.failed(), int(supported is None))
                for hook in hooks:
                    expected = "선택 훅 확인" if hook in (supported or []) else "선택 훅 미확인"
                    self.assertIn((True, "PluginContext.register_hook " + hook, expected), result.items)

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
            ("M1", "fresh_toolsets", "model,/private"),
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
            ("M6", "auto_compaction", "no"),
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


class ShellArgumentTests(unittest.TestCase):
    def test_learning_without_cost_passes_no_extra_argument_under_nounset(self):
        # macOS의 bash 3.2는 set -u에서 빈 배열 전개를 미정의 변수로 본다. 검사기의 호출 구간만 떼어 대역으로 돌린다.
        source = (Path(__file__).resolve().parent / "check-compat.sh").read_text(encoding="utf-8")
        block = re.search(r"^ *LEARNING_ARGS=\(\)\n.*?\|\| CHECK_RC=1\n", source, re.MULTILINE | re.DOTALL).group(0)
        setup = ("set -uo pipefail\nENVV=(env); VPY=py ROOT=r SRC=s HERMES_BIN=h GP=1 T=t HH=hh H=h PLUGIN=p CHECK_RC=0\n"
                 "run_check() { printf '%s\\n' \"$@\"; }\n")
        for cost, extra in (("0", []), ("1", ["--cost"])):
            with self.subTest(cost=cost):
                done = subprocess.run(["/bin/bash", "-c", setup + f"LEARNING_COST={cost}\n" + block],
                                      capture_output=True, text=True, timeout=10, env=dict(PATH="/usr/bin:/bin"))
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual(done.stdout.splitlines()[-2 - len(extra):], ["--plugin-root", "p", *extra])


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

    def test_cost_runs_after_all_original_probes_and_affects_exit_code(self):
        driver = Mock()
        sequence = []

        def check(probe, _measure):
            sequence.append(probe)
            return True

        def cost(bound_driver):
            self.assertIs(bound_driver, driver)
            sequence.append("cost")
            return False

        with patch("compat_learning.report", side_effect=check), patch("compat_cost.run_cost", side_effect=cost):
            self.assertEqual(run_learning(driver), 0)
            self.assertEqual(sequence, ["M1", "M2", "M4", "M3", "M5", "M6"])
            sequence.clear()
            self.assertEqual(run_learning(driver, cost=True), 1)
        self.assertEqual(sequence, ["M1", "M2", "M4", "M3", "M5", "M6", "cost"])

    def test_toolsets_separate_connection_and_enabled(self):
        self.driver.admin.list_toolsets.return_value = [
            SimpleNamespace(name="web", configured=False, enabled=True),
            SimpleNamespace(name="memory", configured=True, enabled=False)]
        self.assertEqual(dict(self.driver.toolsets("fresh", "hejo-fresh")),
                         dict(fresh_toolsets="memory,web", fresh_enabled="web", fresh_needs_connection="web"))

    def test_auto_requires_same_turn_summary_reuse_independent_of_hook(self):
        prior = dict(session_id="sample", extra=dict(old_session_id=""))
        current = dict(session_id="other", extra=dict(old_session_id="sample"))
        for summary in ("yes", "no"):
            for received in (True, False):
                self.driver.events.side_effect = [[prior], [prior, current] if received else [prior]]
                rows = [dict(summary="no", results="none"), dict(summary=summary, results="memory:ok")]
                with patch("compat_learning.model_rows", side_effect=[[], rows]):
                    self.assertEqual(dict(self.driver.automatic_compression()), dict(
                        auto_compaction="yes" if summary == "yes" else "unobserved",
                        auto_compaction_event="yes" if received else "no",
                        auto_compaction_session_known="yes" if received else "none"))
        self.driver.runner.compress.assert_not_called()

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
