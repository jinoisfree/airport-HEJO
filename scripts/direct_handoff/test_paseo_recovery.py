"""Offline recovery tests for the integrated runner."""

from contextlib import closing
from hashlib import sha256
import json
from pathlib import Path
import sqlite3
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from uuid import uuid4

import core
import runner


class Interrupted(BaseException):
    """Stop a run at the injected boundary before its next ledger write."""


class MemoryRecipient:
    def __init__(self):
        self.events = {}
        self.observed = set()
        self.sends = []
        self.accepted = []
        self.send_fault = None
        self.lose_a_review_receipt = False

    def snapshot(self, plan):
        request = plan["request_id"]
        seen = request in self.observed
        return dict(matched=True, blocked=False, idle=True, finished=seen,
                    request_id=request if seen else None,
                    turn_id=f"turn-{request}" if seen else None)

    def started(self, plan):
        return plan["request_id"] in self.observed

    def wait(self, plan, timeout):
        request = plan["request_id"]
        return self.events[request] if request in self.observed else None

    def send(self, plan):
        request = plan["request_id"]
        # Count every call and deliberately provide no recipient-side deduplication.
        self.sends.append(request)
        if request == "A-review" and self.send_fault:
            raise self.send_fault
        self.accepted.append(request)
        if request == "A-review" and self.lose_a_review_receipt:
            # The recipient accepted the request, but the caller has no proof of it.
            return dict(state="unknown", request_id=request)
        self.observed.add(request)
        return dict(state="accepted", request_id=request)


class PaseoRecovery(unittest.TestCase):

    def setUp(self):
        self.runner = runner
        self.ledger_class, self.decide = core.Ledger, core.decide
        self.root = Path(__file__).resolve().parent / ".synthetic-recovery"
        self.db_path = self.root / "ledger"
        expected_uri = self.db_path.as_uri()
        memory_uri = f"file:recovery-{uuid4().hex}?mode=memory&cache=shared"
        self.db = self.enterContext(closing(sqlite3.connect(memory_uri, uri=True)))

        def connect(address, *, uri):
            self.assertIs(uri, True)
            self.assertIn(address, (expected_uri, expected_uri + "?mode=rw"))
            return sqlite3.connect(memory_uri, uri=True)

        self.enterContext(patch.object(core, "sqlite3", SimpleNamespace(connect=connect)))
        self.recipient = MemoryRecipient()
        self.files = {}

        def directory(path):
            self.assertIn(path, (self.root, self.root / "evidence"))

        def read_file(path, *, artifact=False):
            data = self.files[path]
            return sha256(data).hexdigest() if artifact else data

        self.enterContext(patch.object(self.runner, "directory", directory))
        self.enterContext(patch.object(self.runner, "read_file", read_file))
        self.ledger_class(self.db_path)
        self.assertEqual(self.db.execute("PRAGMA database_list").fetchall(), [(0, "main", "")])

    def plan(self, lane, stage, successor=None):
        request = f"{lane}-{stage}"
        evidence = self.root / "evidence"
        result, artifact = evidence / f"{request}.json", evidence / f"{request}.bin"
        identity = dict(task="synthetic-N10", lane=lane, stage=stage, revision="v1",
                        agent=f"agent-{request}", workspace=f"ws-{request}",
                        cwd=str(self.root), request_id=request)
        data = request.encode()
        event = dict(identity, finished=True, verified=True, blocked=False,
                     outcome="done", digest=sha256(data).hexdigest())
        self.files[result], self.files[artifact] = json.dumps(event).encode(), data
        self.recipient.events[request] = event
        return dict(identity, enabled=True, prompt=f"Fixture {request}", result_path=str(result),
                    artifact_path=str(artifact), routes={"done": successor} if successor else {})

    def prepare(self, *lanes):
        plans = []
        for lane in lanes:
            build = self.plan(lane, "build", self.plan(lane, "review"))
            plans.append(dict(build, assigned=True))
            self.recipient.observed.add(build["request_id"])
        raw = json.dumps(dict(enabled=True, plans=plans)).encode()
        self.files[self.root / "plan.json"] = raw
        self.pin = sha256(raw).hexdigest()

    def drive(self, ledger=None, *, mode="secondary"):
        if ledger is None:
            ledger = self.ledger_class(self.db_path)
        flow = self.runner.Runner(self.root, self.pin, ledger, lambda: self.recipient, self.decide)
        return flow.run(mode, rounds=1, timeout=0)

    def history(self):
        return self.db.execute("SELECT key, state, detail FROM handoffs ORDER BY seq").fetchall()

    def test_duplicate_completion_contends_for_one_followup_after_reopen(self):
        self.prepare("A")
        first = self.ledger_class(self.db_path)
        complete = first.complete

        def stop_after_completion(key, started, detail):
            complete(key, started, detail)
            raise Interrupted

        with patch.object(first, "complete", stop_after_completion), self.assertRaises(Interrupted):
            self.drive(first, mode="primary")
        before = self.history()
        self.assertEqual(self.recipient.sends, [])
        self.assertEqual([state for _, state, _ in before],
                         ["claimed", "accepted", "started", "claimed", "started"])

        losing_ledger = self.ledger_class(self.db_path)
        claim = losing_ledger.claim
        winners = []

        def contend(key):
            # This runner saw no successor reservation. Let the duplicate resume
            # on a separate ledger instance before this runner attempts the insert.
            self.assertIsNone(losing_ledger.get(key))
            winners.extend(self.drive())
            return claim(key)

        with patch.object(losing_ledger, "claim", contend):
            loser, = self.drive(losing_ledger)
        winner, = winners
        self.assertEqual((loser["stage"], loser["state"], loser["reason"]),
                         ("review", "blocked", "reserved"))
        self.assertEqual((winner["stage"], winner["state"]), ("review", "finished"))
        self.assertEqual(winner["key"], loser["key"])
        self.assertEqual([step["request_id"] for step in winner["steps"]], ["A-build", "A-review"])
        rows = self.history()
        self.assertEqual(rows[:len(before)], before)
        self.assertEqual([state for key, state, _ in rows if key == winner["key"]],
                         ["claimed", "accepted", "started"])
        replay, = self.drive()
        self.assertEqual((replay["state"], replay["steps"]), ("finished", winner["steps"]))
        self.assertEqual(self.history(), rows)
        self.assertEqual(self.recipient.sends, ["A-review"])

    def check_missing_receipt_recovery(self, fault, state):
        self.prepare("A", "B")
        self.recipient.send_fault = fault
        if isinstance(fault, Interrupted):
            with self.assertRaises(Interrupted):
                self.drive(mode="primary")
            self.assertEqual(self.recipient.sends, ["A-review"])
        else:
            blocked, advanced = self.drive(mode="primary")
            self.assertEqual((blocked["stage"], blocked["state"], blocked["reason"]),
                             ("review", "blocked", "send_unknown"))
            self.assertEqual((advanced["stage"], advanced["state"]), ("review", "finished"))
            self.assertEqual(self.recipient.sends, ["A-review", "B-review"])

        ledger = self.ledger_class(self.db_path)
        pending, = ledger.pending()
        key = pending["key"]
        self.assertEqual(pending["state"], state)
        self.assertEqual([row_state for row_key, row_state, _ in self.history() if row_key == key],
                         ["claimed"] if state == "claimed" else ["claimed", "unknown"])
        self.assertNotIn("A-review", self.recipient.observed)

        for mode in ("secondary", "primary"):
            with self.subTest(mode=mode):
                held, advanced = self.drive(mode=mode)
                self.assertEqual((held["lane"], held["stage"], held["state"], held["key"],
                                  held["reason"], held["started"]),
                                 ("A", "review", "blocked", key, f"unresolved_{state}", False))
                self.assertEqual([step["request_id"] for step in held["steps"]], ["A-build"])
                self.assertEqual((advanced["lane"], advanced["state"]), ("B", "finished"))
                self.assertEqual([step["request_id"] for step in advanced["steps"]],
                                 ["B-build", "B-review"])
                self.assertEqual(ledger.pending(), [pending])
                self.assertIsNone(ledger.get("result:" + key))
                self.assertEqual(self.recipient.sends, ["A-review", "B-review"])

    def test_interrupted_send_does_not_repeat_and_other_lane_advances(self):
        self.check_missing_receipt_recovery(Interrupted(), "claimed")

    def test_lost_send_receipt_stays_unknown_and_other_lane_advances(self):
        self.check_missing_receipt_recovery(TimeoutError(), "unknown")

    def test_acceptance_with_unknown_return_is_not_resent_after_reopen(self):
        self.recipient.lose_a_review_receipt = True
        self.check_missing_receipt_recovery(None, "unknown")
        self.assertEqual(self.recipient.accepted, ["A-review", "B-review"])


if __name__ == "__main__":
    unittest.main()
