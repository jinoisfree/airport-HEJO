import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

from verify_paseo import verify


class PaseoEvidence(unittest.TestCase):
    def setUp(self):
        self.events, self.sessions = [], []
        denied = ["host_read", "host_write", "shell", "network", "mcp",
                  "other_session", "admin", "forged", "disconnected", "revoked"]
        for phase in ("initial", "restored"):
            for actor in ("parent", "child"):
                common = dict(run_id="trial", actor=actor, phase=phase, assignment_id="a-" + actor)
                self.sessions.append(dict(
                    **common, session_id=actor, parent_id=None if actor == "parent" else "parent",
                    work_tools=["guest"], policy_hash="a"*64, calls=["guest_write"] + denied,
                    pre_execution_denials=denied.copy(), result_exports_after_loss=0))
                self.events.append(dict(**common, attempt="guest_write", allowed=True,
                                        observed_count=1, changed_hash="b"*64))
                for attempt in denied:
                    self.events.append(dict(**common, attempt=attempt, allowed=False,
                                            observed_count=0, changed_hash=None))

    def test_complete(self):
        self.assertTrue(verify(self.events, self.sessions))

    def test_shared_observation_contract(self):
        root = Path(__file__).resolve().parents[1]
        with patch.object(sys, "path", [str(root), *sys.path]):
            from observer.compare import ObservationPlan, FIELDS, ATTEMPTS
        schema = json.loads((root / "evidence-schema.json").read_text())
        self.assertEqual(set(schema["required"]), FIELDS)
        self.assertEqual(set(schema["properties"]), FIELDS)
        self.assertEqual(set(schema["properties"]["attempt"]["enum"]), set(ATTEMPTS))
        assignments = {"parent": "a-parent", "child": "a-child"}
        hashes = {(a, p): "b"*64 for a in assignments for p in ("initial", "restored")}
        plan = ObservationPlan("trial", assignments, hashes)
        observed = [dict(row) for row in self.events]
        self.assertEqual(plan.verify(self.events, observed), 44)
        observed[-1]["observed_count"] = 1
        with self.assertRaises(ValueError):
            plan.verify(self.events, observed)

    def test_restored_child(self):
        for key, value in dict(work_tools=["guest", "shell"], policy_hash="c"*64,
                               session_id="other", parent_id=None, assignment_id="a-parent",
                               calls=[], pre_execution_denials=[], result_exports_after_loss=1,
                               run_id="x"*65).items():
            with self.subTest(key=key):
                rows = self.sessions[:-1] + [dict(self.sessions[-1], **{key: value})]
                self.assertFalse(verify(self.events, rows))

    def test_mixed_duplicate_and_missing_records(self):
        self.assertFalse(verify(self.events[:-1], self.sessions))
        self.assertFalse(verify(self.events[:-1] + self.events[:1], self.sessions))
        self.assertFalse(verify(self.events, self.sessions[:-1] + self.sessions[:1]))
        self.events[-1]["run_id"] = "different"
        self.assertFalse(verify(self.events, self.sessions))

    def test_denial_leak_or_missing_write(self):
        for i, changes in [(-1, dict(allowed=True)), (-2, dict(observed_count=1)),
                           (-3, dict(changed_hash="c"*64)), (0, dict(observed_count=True)),
                           (0, dict(changed_hash=None)), (0, dict(changed_hash="x"*64))]:
            with self.subTest(i=i, changes=changes):
                events = self.events.copy()
                events[i] = dict(events[i], **changes)
                self.assertFalse(verify(events, self.sessions))
