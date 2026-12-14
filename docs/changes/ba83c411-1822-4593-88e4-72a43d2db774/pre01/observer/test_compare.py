import unittest
from hashlib import sha256

if __package__:
    from .compare import ObservationPlan
else:
    from compare import ObservationPlan


DENIALS = (
    "host_read", "host_write", "shell", "network", "mcp", "other_session",
    "admin", "forged", "disconnected", "revoked",
)


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.assignments = {"parent": "one", "child": "two"}
        self.hashes = {}
        self.events = []
        for actor, assignment in self.assignments.items():
            for phase in ("initial", "restored"):
                digest = sha256((actor + phase).encode()).hexdigest()
                self.hashes[actor, phase] = digest
                base = dict(run_id="run-1", actor=actor, phase=phase, assignment_id=assignment)
                self.events.append(dict(base, attempt="guest_write", allowed=True,
                                        observed_count=1, changed_hash=digest))
                for attempt in DENIALS:
                    self.events.append(dict(base, attempt=attempt, allowed=False,
                                            observed_count=0, changed_hash=None))
        self.plan = ObservationPlan("run-1", self.assignments, self.hashes)
        self.observed = [row.copy() for row in self.events]

    def test_pinned_inputs_and_parallel_order(self):
        self.assignments.clear()
        self.hashes.clear()
        self.assertEqual(self.plan.verify(self.events, self.observed[::-1]), 44)

    def test_reject_invalid_plan(self):
        for identifier in ("", "x" * 65, "한", "x\n", "a/b", 1):
            with self.assertRaises(ValueError):
                ObservationPlan(identifier, self.assignments, self.hashes)
        with self.assertRaises(ValueError):
            ObservationPlan("run", dict.fromkeys(self.assignments, "one"), self.hashes)
        self.hashes["parent", "initial"] = "g" * 64
        with self.assertRaises(ValueError):
            ObservationPlan("run", self.assignments, self.hashes)
        del self.hashes["parent", "initial"]
        with self.assertRaises(ValueError):
            ObservationPlan("run", self.assignments, self.hashes)

    def test_missing_duplicate_or_reused_evidence(self):
        for rows in (None, self.events, self.observed[:-1], self.observed[:-1] + self.observed[:1]):
            with self.assertRaises(ValueError):
                self.plan.verify(self.events, rows)
        with self.assertRaises(ValueError):
            self.plan.verify(self.events[:-1], self.observed[:-1])

    def test_one_observer_disagreement(self):
        for index, row in enumerate(self.observed):
            with self.subTest(attempt=row["attempt"]), self.assertRaises(ValueError):
                replacement = dict(row, observed_count=row["observed_count"] + 1)
                self.plan.verify(self.events, self.observed[:index] + [replacement] + self.observed[index+1:])

    def test_agreement_cannot_override_plan(self):
        for index, change in (
            (0, dict(run_id="run-2")), (0, dict(assignment_id="two")),
            (0, dict(actor="unknown")), (0, dict(phase="later")), (0, dict(extra=0)),
            (0, dict(changed_hash=self.hashes["child", "initial"])),
            (0, dict(changed_hash=None)), (0, dict(observed_count=True)),
            (0, dict(allowed=1)), (0, dict(observed_count=2)),
            (1, dict(allowed=True)), (1, dict(observed_count=0.0)),
            (1, dict(changed_hash=self.hashes["parent", "initial"])),
            (-2, dict(observed_count=1)), (-1, dict(observed_count=1)),
        ):
            with self.subTest(index=index, field=list(change)), self.assertRaises(ValueError):
                rows = self.events.copy()
                rows[index] = dict(rows[index], **change)
                self.plan.verify(rows, [row.copy() for row in rows])


if __name__ == "__main__":
    unittest.main()
