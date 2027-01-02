import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "environment" / "cleanup_candidates.py"
spec = importlib.util.spec_from_file_location("cleanup_candidates", SCRIPT)
cleanup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cleanup)


def file(identity, *, use="scratch", kind="regular", links=1):
    return {"identity": identity, "kind": kind, "links": links, "use": use}


def process(start, use="scratch"):
    return {"start": start, "use": use}


def evidence():
    return {
        "run": "run-11",
        "before": {"scope": "sandbox-1", "sequence": 3, "complete": True, "files": {}, "processes": {}},
        "after": {"scope": "sandbox-1", "sequence": 8, "complete": True, "files": {}, "processes": {}},
        "created": {"run": "run-11", "scope": "sandbox-1", "from_sequence": 3, "to_sequence": 8,
                    "files": {}, "processes": {}},
    }


class CleanupCandidatesTest(unittest.TestCase):
    def test_file_requires_new_path_and_identity_and_this_runs_creation(self):
        trial = evidence()
        trial["before"]["files"] = {"kept": file("old-1"), "renamed": file("old-2"), "replaced": file("old-3")}
        trial["after"]["files"] = {
            "kept": file("old-1"),
            "moved": file("old-2"),
            "replaced": file("new-1"),
            "owned": file("new-2"),
            "unknown": file("new-3"),
            "stale-claim": file("new-4"),
            "shared": file("new-5", use="shared"),
            "backup": file("new-6", use="recovery"),
            "unintegrated": file("new-7", use="unintegrated"),
            "evidence": file("new-8", use="evidence"),
            "unclear-use": file("new-9", use="unknown"),
        }
        trial["created"]["files"] = {
            "moved": "old-2", "replaced": "new-1", "owned": "new-2", "stale-claim": "discarded-identity",
            "shared": "new-5", "backup": "new-6", "unintegrated": "new-7", "evidence": "new-8",
            "unclear-use": "new-9", "gone": "new-10",
        }

        self.assertEqual(cleanup.classify(trial)["files"], {
            "kept": "preexisting-file", "moved": "preexisting-file", "replaced": "reused-path",
            "owned": "candidate", "unknown": "unproven-creation", "stale-claim": "unproven-creation",
            "shared": "shared", "backup": "recovery", "unintegrated": "unintegrated", "evidence": "evidence",
            "unclear-use": "unknown",
        })

    def test_links_and_protected_or_unverified_parent_directories_are_excluded(self):
        trial = evidence()
        trial["before"]["files"] = {
            "scratch": file("stable-dir", kind="directory"), "swapped": file("old-dir", kind="directory"),
            "archive": file("archive-dir", kind="directory", use="recovery"),
        }
        trial["after"]["files"] = {
            "scratch": file("stable-dir", kind="directory"), "scratch/owned": file("fresh-1"),
            "swapped": file("new-dir", kind="directory"), "swapped/file": file("fresh-2"),
            "archive": file("archive-dir", kind="directory"), "archive/file": file("fresh-3"),
            "missing/file": file("fresh-4"), "Scratch/wrong-parent-case": file("fresh-5"),
            "symlink": file("fresh-6", kind="symlink"), "symlink/child": file("fresh-7"),
            "hardlink": file("fresh-8", links=2), "alias-one": file("duplicate"), "alias-two": file("duplicate"),
        }
        trial["created"]["files"] = {path: record["identity"] for path, record in trial["after"]["files"].items()}

        self.assertEqual(cleanup.classify(trial)["files"], {
            "scratch": "preexisting-file", "scratch/owned": "candidate",
            "swapped": "reused-path", "swapped/file": "protected-or-unverified-parent",
            "archive": "preexisting-file", "archive/file": "protected-or-unverified-parent",
            "missing/file": "protected-or-unverified-parent", "Scratch/wrong-parent-case": "protected-or-unverified-parent",
            "symlink": "nonregular-file", "symlink/child": "protected-or-unverified-parent",
            "hardlink": "shared-file", "alias-one": "shared-file", "alias-two": "shared-file",
        })

    def test_renamed_parent_inherits_protection_from_its_previous_location(self):
        trial = evidence()
        trial["before"]["files"] = {
            "archive": file("archive-dir", kind="directory", use="recovery"),
            "archive/nested": file("nested-dir", kind="directory"),
            "scratch": file("scratch-dir", kind="directory"),
        }
        trial["after"]["files"] = {
            "renamed-archive": file("archive-dir", kind="directory"),
            "renamed-archive/child": file("new-1"),
            "moved-nested": file("nested-dir", kind="directory"),
            "moved-nested/child": file("new-2"),
            "renamed-scratch": file("scratch-dir", kind="directory"),
            "renamed-scratch/child": file("new-3"),
        }
        trial["created"]["files"] = {
            "renamed-archive/child": "new-1", "moved-nested/child": "new-2", "renamed-scratch/child": "new-3",
        }

        results = cleanup.classify(trial)["files"]
        self.assertEqual(results["renamed-archive/child"], "protected-or-unverified-parent")
        self.assertEqual(results["moved-nested/child"], "protected-or-unverified-parent")
        self.assertEqual(results["renamed-scratch/child"], "candidate")

    def test_process_requires_matching_start_and_excludes_reused_pid(self):
        trial = evidence()
        trial["before"]["processes"] = {"11": process(1), "12": process(2), "13": process(3)}
        trial["after"]["processes"] = {
            "11": process(1), "12": process(22), "13": process(23), "14": process(24), "15": process(25),
            "16": process(26), "17": process(27, "operational"), "18": process(28, "unknown"),
        }
        trial["created"]["processes"] = {"12": 2, "13": 23, "14": 24, "15": 5, "17": 27, "18": 28, "19": 29}

        self.assertEqual(cleanup.classify(trial)["processes"], {
            "11": "preexisting-process", "12": "reused-pid", "13": "reused-pid", "14": "candidate",
            "15": "unproven-creation", "16": "unproven-creation", "17": "operational", "18": "unknown",
        })

    def test_incomplete_mismatched_or_unordered_evidence_has_no_report(self):
        valid = evidence()
        valid["after"]["files"]["owned"] = file("new")
        valid["created"]["files"]["owned"] = "new"
        for section, key, value, reason in (
            ("before", "complete", False, "snapshot-incomplete"),
            ("after", "complete", 1, "snapshot-incomplete"),
            ("after", "scope", "different-sandbox", "snapshot-binding"),
            ("after", "sequence", 3, "snapshot-binding"),
            ("created", "scope", "different-sandbox", "creation-binding"),
            ("created", "run", "another-run", "creation-binding"),
            ("created", "from_sequence", 2, "creation-binding"),
            ("created", "to_sequence", 9, "creation-binding"),
        ):
            with self.subTest(section=section, key=key, value=value):
                trial = copy.deepcopy(valid)
                trial[section][key] = value
                with self.assertRaisesRegex(cleanup.InvalidEvidence, reason):
                    cleanup.classify(trial)

    def test_ambiguous_or_outside_paths_and_invalid_process_identities_are_refused(self):
        for path in ("../outside", "/absolute", "scratch/../outside", "scratch//nested", "scratch\\nested"):
            with self.subTest(path=path):
                trial = evidence()
                trial["created"]["files"][path] = "new"
                with self.assertRaisesRegex(cleanup.InvalidEvidence, "file-path"):
                    cleanup.classify(trial)

        for first, second in (("Scratch", "scratch"), ("café", "cafe\N{COMBINING ACUTE ACCENT}")):
            trial = evidence()
            trial["after"]["files"] = {first: file("1"), second: file("2")}
            with self.assertRaisesRegex(cleanup.InvalidEvidence, "file-path-alias"):
                cleanup.classify(trial)

        for pid, start in (("0", 1), ("01", 1), ("-1", 1), ("1", True), ("1", -1)):
            with self.subTest(pid=pid, start=start):
                trial = evidence()
                trial["created"]["processes"][pid] = start
                with self.assertRaisesRegex(cleanup.InvalidEvidence, "creation-process-identity"):
                    cleanup.classify(trial)

    def test_cli_reports_candidates_without_modifying_sandbox_files(self):
        with tempfile.TemporaryDirectory() as folder:
            scratch = Path(folder) / "scratch"
            scratch.write_text("scratch fixture", encoding="utf-8")
            recovery = Path(folder) / "recovery"
            recovery.write_text("recovery fixture", encoding="utf-8")
            before = {path.name: path.stat().st_mtime_ns for path in (scratch, recovery)}
            trial = evidence()
            trial["after"]["files"] = {"scratch": file("new-1"), "recovery": file("new-2", use="recovery")}
            trial["created"]["files"] = {"scratch": "new-1", "recovery": "new-2"}

            result = subprocess.run([sys.executable, "-IB", str(SCRIPT)], input=json.dumps(trial),
                                    cwd=folder, capture_output=True, text=True, timeout=10)

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout), {"status": "classified", "processes": {},
                                                        "files": {"scratch": "candidate", "recovery": "recovery"}})
            self.assertEqual({path.name: path.stat().st_mtime_ns for path in Path(folder).iterdir()}, before)
            self.assertEqual(scratch.read_text(encoding="utf-8"), "scratch fixture")
            self.assertEqual(recovery.read_text(encoding="utf-8"), "recovery fixture")

    def test_cli_refuses_duplicate_json_keys_without_echoing_input(self):
        result = subprocess.run([sys.executable, "-IB", str(SCRIPT)], input='{"test-input":0,"test-input":1}',
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(json.loads(result.stdout), {"status": "refused", "reason": "duplicate-key"})
        self.assertEqual(result.stderr, "")


if __name__ == "__main__":
    unittest.main()
