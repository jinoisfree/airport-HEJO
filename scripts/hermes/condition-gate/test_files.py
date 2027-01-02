"""시험 정리 승인 뒤에 실행하는 임시 파일·동시 실행 검증."""

import hashlib
import json
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
FIXTURES = HERE / "fixtures"
NOW = "2030-01-01T00:00:00Z"


class StateFileTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.state = self.directory / "state.json"
        self.receipts = self.directory / "receipts.json"
        self.write_receipts()

    def write_receipts(self, *deliveries):
        self.receipts.write_text(json.dumps({"schema": 1, "handoffs": [], "deliveries": deliveries}), encoding="utf-8")

    def command(self, fixture, *args, now=NOW):
        return [
            sys.executable, "-B", str(HERE / "gate.py"), "--state", str(self.state),
            "--policy", str(FIXTURES / "policy.json"), "--input", str(FIXTURES / f"{fixture}.json"),
            "--receipts", str(self.receipts), "--now", now, *args,
        ]

    def invoke(self, fixture, *args, now=NOW, code=0):
        result = subprocess.run(self.command(fixture, *args, now=now), capture_output=True, text=True, check=False, timeout=10)
        self.assertEqual(result.returncode, code, result.stderr)
        if code:
            self.assertEqual(result.stdout, "")
            self.assertTrue(result.stderr)
            return result.stderr
        self.assertEqual(len(result.stdout.splitlines()), 1)
        return json.loads(result.stdout)

    def test_first_run_is_distinct_from_duplicate_init_and_state_loss(self):
        self.assertEqual(self.invoke("normal", "--init"), {"wakeAgent": False})
        self.assertEqual(stat.S_IMODE(self.state.stat().st_mode), 0o600)
        before = self.state.read_bytes()
        self.invoke("normal", "--init", code=1)
        self.assertEqual(self.state.read_bytes(), before)
        self.state.unlink()
        recovered = self.invoke("normal")
        self.assertEqual([event["type"] for event in recovered["events"]], ["state_lost"])

    def test_two_simultaneous_instances_emit_one_event(self):
        self.invoke("normal", "--init")
        command = self.command("failed")
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as first:
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as second:
                results = [process.communicate(timeout=10) for process in (first, second)]
                for process, (_, stderr) in zip((first, second), results):
                    self.assertEqual(process.returncode, 0, stderr)
        wake = [json.loads(stdout) for stdout, _ in results]
        self.assertEqual(sorted(result["wakeAgent"] for result in wake), [False, True])
        event, = [event for result in wake for event in result.get("events", [])]
        self.assertEqual(event["attempt"], 1)

    def test_steady_input_is_quiet_except_for_confirmed_failure_and_unknown_delivery(self):
        self.assertEqual(self.invoke("normal", "--init"), {"wakeAgent": False})
        self.assertEqual(self.invoke("normal"), {"wakeAgent": False})

        condition, = self.invoke("failed")["events"]
        self.assertEqual((condition["type"], condition["attempt"]), ("condition", 1))
        failure = {"event_id": condition["event_id"], "item": condition["item"],
                   "result": "failure", "attempt": 1, "at": NOW}
        self.write_receipts(failure)
        retry, = self.invoke("failed")["events"]
        self.assertEqual((retry["event_id"], retry["attempt"]), (condition["event_id"], 2))
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

        self.receipts.write_text("{}", encoding="utf-8")
        confirmation, = self.invoke("failed")["events"]
        self.assertEqual((confirmation["type"], confirmation["value"]), ("delivery_check", {"event_id": condition["event_id"]}))
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

        self.write_receipts(failure, dict(failure, result="success", attempt=2))
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})
        recovery, = self.invoke("normal")["events"]
        self.assertEqual(recovery["type"], "recovered")
        self.assertEqual(self.invoke("normal"), {"wakeAgent": False})

    def test_paseo_balance_status_uses_reported_number_and_hides_it_when_the_report_fails(self):
        policy_path = self.directory / "usage-policy.json"
        policy = json.loads((FIXTURES / "policy.json").read_bytes())
        policy["items"] = {"balance": {"kind": "limit", "direction": "below", "threshold": 2,
                                     "recovery_margin": 1, "unit": "credits"}}
        policy["paseo_usage"] = {"balance": {"report_id": "report", "entry_id": "credits", "field": "remaining"}}
        policy_path.write_text(json.dumps(policy), encoding="utf-8")
        input_path = self.directory / "usage.json"
        report = {"id": "report", "fetchedAt": NOW, "report": {"status": "available", "balances": [
            {"id": "credits", "label": "fixture-account-name", "unit": "credits", "remaining": 3, "limit": 10, "used": 5},
        ]}}
        input_path.write_text(json.dumps([report]), encoding="utf-8")
        options = ("--policy", str(policy_path), "--input", str(input_path), "--input-format", "paseo-usage")
        self.assertEqual(self.invoke("normal", *options, "--init"), {"wakeAgent": False})
        view = self.invoke("normal", "--status")
        balance, = view["items"]
        self.assertEqual((balance["metric"], balance["value"], balance["unit"], balance["evidence"]),
                         ("remaining", 3, "credits", "paseo-usage/balance"))
        self.assertNotIn("fixture-account-name", json.dumps(view))

        report["report"] = {"status": "unavailable"}
        input_path.write_text(json.dumps([report]), encoding="utf-8")
        failure, = self.invoke("normal", *options)["events"]
        self.assertEqual(failure["item"]["reason"], "unreadable")
        issue, = self.invoke("normal", "--status")["items"]
        self.assertEqual((issue["kind"], issue["value"]), ("collection", None))

    def test_missing_active_link_is_archived_without_reemitting_the_condition(self):
        original, = self.invoke("failed", "--init")["events"]
        self.write_receipts({
            "event_id": original["event_id"], "item": original["item"], "result": "success", "attempt": 1, "at": NOW,
        })
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})
        contents = json.loads(self.state.read_bytes())
        contents["active"] = {}
        self.state.write_text(json.dumps(contents), encoding="utf-8")
        damaged = self.state.read_bytes()

        notice, = self.invoke("failed")["events"]
        self.assertEqual(notice["type"], "state_lost")
        saved, = self.directory.glob(self.state.name + ".damaged.*")
        self.assertEqual(saved.read_bytes(), damaged)
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

    def test_pending_event_with_zero_attempts_is_archived_and_recovered(self):
        original, = self.invoke("failed", "--init")["events"]
        contents = json.loads(self.state.read_bytes())
        contents["events"][original["event_id"]]["attempt"] = 0
        self.state.write_text(json.dumps(contents), encoding="utf-8")
        damaged = self.state.read_bytes()

        response = self.invoke("failed", now="2030-01-01T00:00:35Z")
        self.assertTrue(response["wakeAgent"])
        notice, = response["events"]
        self.assertEqual(notice["type"], "state_lost")
        saved, = self.directory.glob(self.state.name + ".damaged.*")
        self.assertEqual(saved.read_bytes(), damaged)
        self.assertEqual(self.invoke("failed", now="2030-01-01T00:00:36Z"), {"wakeAgent": False})

    def test_byte_change_to_retry_number_cannot_reemit_a_previous_attempt(self):
        first, = self.invoke("failed", "--init")["events"]
        self.write_receipts({
            "event_id": first["event_id"], "item": first["item"], "result": "failure", "attempt": 1, "at": NOW,
        })
        second, = self.invoke("failed")["events"]
        self.assertEqual(second["attempt"], 2)
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

        original = self.state.read_bytes()
        damaged = original.replace(b'"attempt": 2', b'"attempt": 1', 1)
        self.assertEqual(sum(old != new for old, new in zip(original, damaged)), 1)
        self.state.write_bytes(damaged)
        notice, = self.invoke("failed")["events"]
        self.assertEqual(notice["type"], "state_lost")
        saved, = self.directory.glob(self.state.name + ".damaged.*")
        self.assertEqual(saved.read_bytes(), damaged)

    def test_state_without_fingerprint_uses_corruption_recovery(self):
        first, = self.invoke("failed", "--init")["events"]
        self.write_receipts({
            "event_id": first["event_id"], "item": first["item"], "result": "success", "attempt": 1, "at": NOW,
        })
        document = json.loads(self.state.read_bytes())
        document.pop("sha256", None)
        self.state.write_text(json.dumps(document), encoding="utf-8")
        damaged = self.state.read_bytes()

        response = self.invoke("failed")
        self.assertTrue(response["wakeAgent"])
        notice, = response["events"]
        self.assertEqual(notice["type"], "state_lost")
        saved, = self.directory.glob(self.state.name + ".damaged.*")
        self.assertEqual(saved.read_bytes(), damaged)

    def test_fingerprint_uses_complete_canonical_state_independent_of_json_layout(self):
        self.invoke("failed", "--init")
        document = json.loads(self.state.read_bytes())
        fingerprint = document.pop("sha256")
        content = json.dumps(document, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
        self.assertEqual(fingerprint, hashlib.sha256(content.encode("utf-8")).hexdigest())

        rearranged = dict(sha256=fingerprint, **document)
        self.state.write_text(json.dumps(rearranged, sort_keys=True, indent=2), encoding="utf-8")
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

    def test_collecting_input_after_overlapping_state_loss_does_not_duplicate_a_delivered_event(self):
        for damage in ("missing", "byte"):
            with self.subTest(damage=damage):
                self.state = self.directory / f"state-overlap-{damage}.json"
                self.write_receipts()
                original, = self.invoke("failed", "--init")["events"]
                received = {"event_id": original["event_id"], "item": original["item"], "result": "success", "attempt": 1, "at": NOW}
                self.write_receipts(received)
                self.assertEqual(self.invoke("failed"), {"wakeAgent": False})
                if damage == "missing":
                    self.state.unlink()
                else:
                    corrupted = self.state.read_bytes().replace(b'"attempt": 1', b'"attempt": 2', 1)
                    self.state.write_bytes(corrupted)

                notice, = self.invoke("absent")["events"]
                self.assertEqual(notice["type"], "state_lost")
                self.assertEqual(json.loads(self.state.read_bytes())["unseen"]["sources"], ["dev"])
                notices = self.invoke("failed")["events"]
                self.assertEqual([event["type"] for event in notices], ["recovered", "state_lost"])
                self.assertEqual(notices[-1]["value"]["items"][0]["key"], "dev")
                state = json.loads(self.state.read_bytes())
                self.assertIn(original["event_id"], state["active"].values())
                self.assertEqual(state["unseen"], {"sources": [], "targets": []})

    def test_unreadable_source_survives_repeated_runs_without_releasing_a_body(self):
        self.invoke("normal", "--init")
        self.state.unlink()
        self.receipts.write_text("{}", encoding="utf-8")
        initial, = self.invoke("absent")["events"]
        self.assertEqual(initial["type"], "state_lost")
        for _ in range(5):
            self.assertEqual(self.invoke("absent"), {"wakeAgent": False})
            self.assertEqual(json.loads(self.state.read_bytes())["unseen"]["sources"], ["dev"])

        notices = self.invoke("failed")["events"]
        self.assertEqual([event["type"] for event in notices], ["recovered", "state_lost"])
        self.assertEqual(notices[-1]["value"]["items"][0]["delivery"], "불명")
        state = json.loads(self.state.read_bytes())
        self.assertEqual(state["unseen"], {"sources": [], "targets": []})
        self.write_receipts()
        self.assertEqual(self.invoke("failed"), {"wakeAgent": False})

    def test_state_loss_with_old_failure_cannot_retry_the_body(self):
        for corruption in ("missing", "json", "nested"):
            with self.subTest(corruption=corruption):
                self.state = self.directory / f"state-{corruption}.json"
                self.write_receipts()
                first, = self.invoke("failed", "--init")["events"]
                old_failure = {"event_id": first["event_id"], "item": first["item"], "result": "failure", "attempt": 1, "at": NOW}
                self.write_receipts(old_failure)
                second, = self.invoke("failed")["events"]
                self.assertEqual(second["attempt"], 2)
                if corruption == "missing":
                    self.state.unlink()
                elif corruption == "json":
                    self.state.write_text("{", encoding="utf-8")
                else:
                    contents = json.loads(self.state.read_bytes())
                    del contents["events"][first["event_id"]]
                    self.state.write_text(json.dumps(contents), encoding="utf-8")
                damaged = self.state.read_bytes() if corruption != "missing" else None
                recovered = self.invoke("failed")
                notice, = recovered["events"]
                self.assertEqual(notice["type"], "state_lost")
                self.assertEqual(notice["value"]["items"][0]["delivery"], "불명")
                self.assertEqual(notice["value"]["items"][0]["records"][0]["kind"], "failure")
                self.assertEqual(self.invoke("failed"), {"wakeAgent": False})
                if damaged is not None:
                    saved, = self.directory.glob(self.state.name + ".damaged.*")
                    self.assertEqual(saved.read_bytes(), damaged)

    def test_unrelated_file_given_as_state_is_neither_moved_nor_overwritten(self):
        self.state = self.directory / "hejo.db"
        original = b"SQLite format 3\x00" + bytes(range(256))
        self.state.write_bytes(original)
        self.state.chmod(0o600)
        before = sorted(path.name for path in self.directory.iterdir())
        for options in ((), (), ("--init",)):
            with self.subTest(options=options):
                self.assertIn("잠금 파일", self.invoke("normal", *options, code=1))
                self.assertEqual(self.state.read_bytes(), original)
                self.assertEqual(sorted(path.name for path in self.directory.iterdir()), before)


if __name__ == "__main__":
    unittest.main()
