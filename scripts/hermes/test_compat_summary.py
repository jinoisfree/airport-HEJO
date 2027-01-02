"""T12. Independent checklist, synthetic results, and stubbed shell setup."""
import re
import subprocess
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path

from update_report import CHECKS, Check, CheckComparison, Version, compare_checks, summarize


NAMES = ("base", "vault", "vault-rpc-only", "agent-tools", "bridge-events", "devroom-profile",
         "learning", "skills", "follow-up", "schedule", "secret-rpc-only", "secret")
TARGET = Version("v2", "2" * 40)


class T12Summary(unittest.TestCase):
    def setUp(self):
        self.rows = [Check(name, TARGET, True, 0, None) for name in NAMES]

    def summary(self, rows):
        return summarize(rows, TARGET, completed=True, vault_scope=True)

    def test_expected_names_and_existing_options(self):
        self.assertEqual(CHECKS, NAMES)
        source = Path(__file__).with_name("check-compat.sh").read_text(encoding="utf-8")
        options = re.findall(r"^\s*--([a-z-]+)\)", source, re.MULTILINE)
        for name in NAMES[1:]:
            self.assertEqual(options.count(name), 1, name)
        self.assertTrue(self.summary(self.rows).passed)
        self.assertTrue(self.summary(self.rows[::-1]).passed)

    def test_vault_report_names_the_rpc_only_path_regardless_of_option_order(self):
        script = Path(__file__).with_name("check-compat.sh").resolve()
        shell = """
            compat_script=$1
            export COMPAT_TEST_DIR=$2
            shift 2
            mktemp() { printf '%s\n' "$COMPAT_TEST_DIR"; }
            git() { return 1; }
            pkill() { return 0; }
            sleep() { return 0; }
            rm() { return 0; }
            export -f mktemp git pkill sleep rm
            exec /bin/bash "$compat_script" --hermes-ref v1.0.6 "$@"
        """
        for options, expected in (
            (("--vault",), "vault"),
            (("--vault-rpc-only",), "vault-rpc-only"),
            (("--vault", "--vault-rpc-only"), "vault-rpc-only"),
            (("--vault-rpc-only", "--vault"), "vault-rpc-only"),
        ):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as folder:
                result = subprocess.run(["/bin/bash", "-c", shell, "compat-test", str(script), folder, *options],
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 1, result.stderr)
                names = [line for line in result.stdout.splitlines() if line.startswith("INFO 검사: ")]
                self.assertEqual(names, [f"INFO 검사: {expected}"])

    def test_each_failure_missing_interrupted_skipped_duplicate_replacement_mixed(self):
        for i, row in enumerate(self.rows):
            other = self.rows[(i + 1) % len(NAMES)]
            before, after = self.rows[:i], self.rows[i+1:]
            cases = {
                "failed": before + [replace(row, exit_code=1)] + after,
                "missing": before + after,
                "interrupted": before + [replace(row, interrupted="stop")] + after,
                "not-run": before + [replace(row, ran=False)] + after,
                "duplicate": self.rows + [row],
                "replace-with-duplicate": before + [other] + after,
                "different-fingerprint": before + [replace(row, candidate=Version("v2", "3"*40))] + after,
            }
            for label, rows in cases.items():
                with self.subTest(name=row.name, case=label):
                    result = self.summary(rows)
                    self.assertFalse(result.passed)
                    self.assertIn(row.name, result.issues)

    def test_global_evidence(self):
        for completed, scope in ((False, True), (True, False), (None, True), (True, None)):
            with self.subTest(completed=completed, vault_scope=scope):
                self.assertFalse(summarize(self.rows, TARGET, completed=completed, vault_scope=scope).passed)
        self.assertFalse(self.summary([]).passed)
        self.assertFalse(self.summary(self.rows + [replace(self.rows[0], name="unknown")]).passed)
        for missing in (None, Version("", TARGET.commit), Version("v2", None)):
            with self.subTest(missing=missing):
                rows = [replace(row, candidate=missing) for row in self.rows]
                self.assertFalse(summarize(rows, missing, completed=True, vault_scope=True).passed)

    def test_missing_or_ambiguous_result_is_not_success(self):
        for values in (dict(exit_code=None), dict(exit_code=False), dict(ran=1),
                       dict(exit_code=0.0), dict(candidate=Version("v3", TARGET.commit))):
            with self.subTest(values=values):
                self.assertFalse(self.summary([replace(self.rows[0], **values)] + self.rows[1:]).passed)

    def test_compare_checks_keeps_distinct_failures_on_the_same_fixture(self):
        base = Version("v1", "1" * 40)
        before = summarize((replace(row, candidate=base) for row in self.rows), base,
                           completed=True, vault_scope=True, fixture="fixed-suite")
        rows = [self.rows[0], replace(self.rows[1], ran=False, exit_code=None, availability="unsupported"),
                replace(self.rows[2], ran=False, exit_code=None, availability="retired"),
                replace(self.rows[3], exit_code=1), replace(self.rows[4], interrupted="stop")]
        after = summarize(rows, TARGET, completed=False, vault_scope=True, fixture="fixed-suite")
        self.assertEqual(compare_checks(before, after)[:6], (
            CheckComparison("base", "passed", "passed", True),
            CheckComparison("vault", "passed", "unsupported", True),
            CheckComparison("vault-rpc-only", "passed", "retired", True),
            CheckComparison("agent-tools", "passed", "failed", True),
            CheckComparison("bridge-events", "passed", "interrupted", True),
            CheckComparison("devroom-profile", "passed", "missing", True),
        ))
        self.assertFalse(after.passed)
        self.assertIn("completion", after.issues)
        self.assertFalse(compare_checks(before, replace(after, fixture="other"))[0].same_fixture)
        self.assertFalse(compare_checks(before, replace(after, fixture=None))[0].same_fixture)
        invalid = summarize([replace(self.rows[0], availability="retired")], TARGET, completed=True, vault_scope=True)
        self.assertEqual(compare_checks(before, invalid)[0].candidate, "invalid-evidence")


if __name__ == "__main__":
    unittest.main()
