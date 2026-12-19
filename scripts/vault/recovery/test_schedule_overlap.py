"""Exercise employee-scoped backup exclusion across independent processes."""
import multiprocessing
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from schedule_fixture import DAY, Trial, run


def hold_claim(root, key, manual, claimed, release):
    def checkpoint(stage):
        if stage == "claimed":
            claimed.set()
            if not release.wait(15):
                raise AssertionError("competing backup stalled")

    if run(root, key, "atlas", DAY, manual=manual, checkpoint=checkpoint) != "saved":
        raise AssertionError("claim owner did not save")


class ScheduleOverlapTests(unittest.TestCase):
    def exercise(self, owner_manual, contender_manual):
        ctx = multiprocessing.get_context("spawn")
        claimed, release = ctx.Event(), ctx.Event()
        with Trial() as trial:
            owner = ctx.Process(target=hold_claim, args=(
                trial.root, trial.key, owner_manual, claimed, release))
            owner.start()
            try:
                self.assertTrue(claimed.wait(10))
                self.assertEqual(run(trial.root, trial.key, "atlas", DAY,
                                     manual=contender_manual), "busy")
                self.assertEqual(run(trial.root, trial.key, "beta", DAY,
                                     manual=contender_manual), "saved")
                self.assertEqual(len(trial.archives("beta")), 1)
                self.assertEqual(trial.archives("atlas"), [])
                self.assertTrue(owner.is_alive())
                release.set()
                owner.join(timeout=10)
                self.assertEqual(owner.exitcode, 0)
                self.assertEqual(len(trial.archives("atlas")), 1)
                self.assertEqual(run(trial.root, trial.key, "atlas", DAY), "skip")
                self.assertEqual(len(trial.archives("atlas")), 1)
            finally:
                release.set()
                if owner.is_alive():
                    owner.kill()
                    owner.join(timeout=5)
                owner.close()

    def test_manual_excludes_scheduled(self):
        self.exercise(owner_manual=True, contender_manual=False)

    def test_scheduled_excludes_manual(self):
        self.exercise(owner_manual=False, contender_manual=True)

    def test_scheduled_excludes_scheduled(self):
        self.exercise(owner_manual=False, contender_manual=False)

    def test_manual_excludes_manual(self):
        self.exercise(owner_manual=True, contender_manual=True)


if __name__ == "__main__":
    unittest.main()
