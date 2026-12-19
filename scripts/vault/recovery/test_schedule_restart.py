"""Reopen the same temporary DB in fresh workers across interrupted backup slots."""
import multiprocessing
import os
import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from schedule_fixture import DAY, Trial, prune, run
from test_copy import AUTH_FAILED, read_items


def worker(root, key, now, stop, expected):
    def checkpoint(stage):
        if stage == stop:
            os._exit(75)

    if run(root, key, "atlas", now, checkpoint=checkpoint) != expected:
        raise AssertionError("unexpected schedule result")


class RestartTests(unittest.TestCase):
    def setUp(self):
        self.trial = Trial()
        self.trial.__enter__()
        self.addCleanup(self.trial.__exit__)
        self.root = self.trial.root
        self.key = self.trial.key

    def restart(self, now, expected="saved", stop=None):
        proc = multiprocessing.get_context("spawn").Process(
            target=worker, args=(self.root, self.key, now, stop, expected))
        proc.start()
        try:
            proc.join(timeout=10)
            self.assertEqual(proc.exitcode, 75 if stop else 0)
        finally:
            if proc.is_alive():
                proc.kill()
                proc.join(timeout=5)
            proc.close()

    def policy(self):
        with closing(sqlite3.connect(self.root / "hejo.db")) as db:
            return db.execute("SELECT last_run, last_state FROM vault_backup_policy "
                              "WHERE profile='atlas'").fetchone()

    def test_multiple_missed_intervals_collapse_to_one(self):
        self.restart(7 * DAY)
        self.restart(7 * DAY, "skip")
        self.restart(6 * DAY, "skip")
        self.restart(8 * DAY - 1, "skip")
        self.assertEqual(self.policy(), (7 * DAY, "saved"))
        self.assertEqual(len(self.trial.archives("atlas")), 1)
        self.restart(8 * DAY)
        self.assertEqual(len(self.trial.archives("atlas")), 2)

    def test_disabled_schedule_still_allows_manual(self):
        with closing(sqlite3.connect(self.root / "hejo.db", isolation_level=None)) as db:
            db.execute("UPDATE vault_backup_policy SET enabled=0 WHERE profile='atlas'")
        self.restart(DAY, "skip")
        self.assertEqual(self.trial.archives("atlas"), [])
        self.assertEqual(run(self.root, self.key, "atlas", DAY, manual=True), "saved")
        self.restart(3 * DAY, "skip")
        self.assertEqual(len(self.trial.archives("atlas")), 1)

    def test_manual_save_resets_interval_and_same_second_is_not_replayed(self):
        now = DAY // 2
        self.assertEqual(run(self.root, self.key, "atlas", now, manual=True), "saved")
        self.assertEqual(run(self.root, self.key, "atlas", now, manual=True), "skip")
        self.restart(DAY, "skip")
        self.restart(now + DAY)
        self.assertEqual(len(self.trial.archives("atlas")), 2)

    def test_interrupted_claim_resumes_same_slot(self):
        self.restart(DAY, stop="claimed")
        self.assertEqual(self.policy(), (DAY, "running"))
        self.assertEqual(self.trial.archives("atlas"), [])
        self.restart(DAY + 10)
        self.restart(DAY + 11, "skip")
        self.assertEqual(self.policy(), (DAY, "saved"))
        archive, = self.trial.archives("atlas")
        self.assertEqual(read_items(archive.read_bytes(), self.key, f"atlas:{DAY}".encode()), ["synthetic"])

    def check_published(self, stop):
        self.restart(DAY, stop=stop)
        archive, = self.trial.archives("atlas")
        before = archive.stat()
        data = archive.read_bytes()
        self.assertNotIn(b"synthetic", data)
        self.assertEqual(before.st_mode & 0o777, 0o600)
        self.restart(DAY + 1, "reconciled" if stop == "published" else "skip")
        self.restart(DAY + 2, "skip")
        self.assertEqual(self.policy(), (DAY, "saved"))
        self.assertEqual(self.trial.archives("atlas"), [archive])
        self.assertEqual(archive.stat().st_ino, before.st_ino)
        self.assertEqual(archive.read_bytes(), data)

    def test_reconcile_after_publication(self):
        self.check_published("published")

    def test_no_replay_after_completion(self):
        self.check_published("recorded")

    def test_long_outage_after_claim_publishes_only_one_catchup(self):
        self.restart(DAY, stop="claimed")
        self.restart(8 * DAY)
        self.restart(8 * DAY, "skip")
        self.assertEqual(self.policy(), (8 * DAY, "saved"))
        self.assertEqual(len(self.trial.archives("atlas")), 1)

    def test_long_outage_after_publish_preserves_previous_and_catches_up_once(self):
        self.restart(DAY, stop="published")
        self.restart(8 * DAY)
        self.restart(8 * DAY, "skip")
        self.assertEqual(self.policy(), (8 * DAY, "saved"))
        self.assertEqual(len(self.trial.archives("atlas")), 2)

    def test_swapped_archive_never_confirms_pending_slot(self):
        self.restart(DAY, stop="published")
        self.assertEqual(run(self.root, self.key, "beta", DAY), "saved")
        archive, = self.trial.archives("atlas")
        foreign, = self.trial.archives("beta")
        archive.write_bytes(foreign.read_bytes())
        with self.assertRaises(SystemExit) as rejected:
            run(self.root, self.key, "atlas", DAY + 1)
        self.assertEqual(rejected.exception.code, AUTH_FAILED)
        self.assertEqual(self.policy(), (DAY, "running"))
        self.assertEqual(archive.read_bytes(), foreign.read_bytes())

    def check_interrupted_publication(self, stage):
        self.restart(DAY)
        old, = self.trial.archives("atlas")
        original = old.read_bytes()
        now = 40 * DAY
        target = old.parent / f"{now}.enc"
        pending = target.with_suffix(".pending")
        unrelated = old.parent / "other.pending"
        unrelated.write_bytes(b"unrelated")
        self.restart(now, stop=stage)
        self.assertEqual(self.policy(), (now, "running"))
        self.assertEqual(pending.stat().st_mode & 0o777, 0o600)
        self.assertEqual(prune(self.root, self.key, "atlas", now), 0)
        self.assertEqual(old.read_bytes(), original)
        if stage == "linked":
            self.assertTrue(target.samefile(pending))
            inode = target.stat().st_ino
        else:
            self.assertFalse(target.exists())
        self.restart(now + 1, "reconciled" if stage == "linked" else "saved")
        self.assertFalse(pending.exists())
        self.assertEqual(unrelated.read_bytes(), b"unrelated")
        if stage == "linked":
            self.assertEqual(target.stat().st_ino, inode)
        self.assertEqual(self.trial.archives("atlas"), [target])
        self.assertEqual(read_items(target.read_bytes(), self.key, f"atlas:{now}".encode()), ["synthetic"])
        self.restart(now + 2, "skip")

    def test_killed_during_partial_write(self):
        self.check_interrupted_publication("partial")

    def test_killed_after_file_sync(self):
        self.check_interrupted_publication("synced")

    def test_killed_between_publication_and_cleanup(self):
        self.check_interrupted_publication("linked")

    def test_corrupt_linked_copy_cannot_retire_last_verified_archive(self):
        self.restart(DAY)
        old, = self.trial.archives("atlas")
        original = old.read_bytes()
        now = 40 * DAY
        self.restart(now, stop="linked")
        target = old.parent / f"{now}.enc"
        target.write_bytes(b"damaged")
        with self.assertRaises(SystemExit) as error:
            run(self.root, self.key, "atlas", now + 1)
        self.assertEqual(error.exception.code, AUTH_FAILED)
        self.assertFalse(target.with_suffix(".pending").exists())
        self.assertEqual(old.read_bytes(), original)
        self.assertEqual(self.policy(), (now, "running"))

    def test_staging_symlink_blocks_cleanup_and_preserves_destination(self):
        self.restart(DAY)
        old, = self.trial.archives("atlas")
        original = old.read_bytes()
        self.restart(2 * DAY, stop="claimed")
        pending = old.parent / f"{2 * DAY}.pending"
        pending.symlink_to(old)
        with self.assertRaises(PermissionError):
            run(self.root, self.key, "atlas", 2 * DAY + 1)
        self.assertTrue(pending.is_symlink())
        self.assertEqual(old.read_bytes(), original)

    def test_disabled_schedule_cleans_only_its_interrupted_write(self):
        self.restart(DAY, stop="partial")
        directory = self.root / "vault_backups" / "atlas"
        pending = directory / f"{DAY}.pending"
        unrelated = directory / f"{2 * DAY}.pending"
        unrelated.write_bytes(b"untouched")
        self.assertTrue(pending.exists())
        with closing(sqlite3.connect(self.root / "hejo.db", isolation_level=None)) as db:
            db.execute("UPDATE vault_backup_policy SET enabled=0 WHERE profile='atlas'")
        self.restart(DAY + 1, "skip")
        self.assertFalse(pending.exists())
        self.assertEqual(unrelated.read_bytes(), b"untouched")
        self.assertEqual(self.trial.archives("atlas"), [])
