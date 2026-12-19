"""Retention checks for synthetic encrypted copies under the temporary policy DB."""
import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parent))
from schedule_fixture import DAY, Trial, profile_lock, prune, run
from test_copy import encrypt_fixture


class RetentionTests(unittest.TestCase):
    def setUp(self):
        self.trial = self.enterContext(Trial())
        self.root = self.trial.root
        self.key = self.trial.key

    def save(self, day, profile="atlas"):
        slot = day * DAY
        self.assertEqual(run(self.root, self.key, profile, slot), "saved")
        return self.root / "vault_backups" / profile / f"{slot}.enc"

    def retention(self, days):
        with closing(sqlite3.connect(self.root / "hejo.db", isolation_level=None)) as db:
            db.execute("UPDATE vault_backup_policy SET retention_days=? WHERE profile='atlas'", (days,))

    def test_policy_boundary_and_other_profile(self):
        first, latest = self.save(1), self.save(2)
        peer = self.save(1, "beta")
        self.save(2, "beta")
        peer_data = peer.read_bytes()
        self.retention(2)
        self.assertEqual(prune(self.root, self.key, "atlas", 3 * DAY - 1), 0)
        self.assertTrue(first.exists())
        self.assertEqual(prune(self.root, self.key, "atlas", 3 * DAY), 1)
        self.assertEqual(self.trial.archives("atlas"), [latest])
        self.assertEqual(peer.read_bytes(), peer_data)

    def test_keep_newest_verified_even_when_all_expired(self):
        # Numeric order of the slots differs from filename order.
        self.save(1)
        self.save(9)
        latest = self.save(12)
        data = latest.read_bytes()
        self.assertEqual(prune(self.root, self.key, "atlas", 45 * DAY), 2)
        self.assertEqual(prune(self.root, self.key, "atlas", 46 * DAY), 0)
        self.assertEqual(self.trial.archives("atlas"), [latest])
        self.assertEqual(latest.read_bytes(), data)

    def test_invalid_copies_never_displace_verified_copy(self):
        self.save(1)
        verified, damaged, swapped, malformed = [self.save(day) for day in range(2, 6)]
        damaged.write_bytes(damaged.read_bytes()[:-1])
        swapped.write_bytes(self.save(4, "beta").read_bytes())
        malformed.write_bytes(encrypt_fixture(self.key, f"atlas:{5 * DAY}".encode(), b"{}"))
        keep = {p: p.read_bytes() for p in (verified, damaged, swapped, malformed)}
        self.assertEqual(prune(self.root, self.key, "atlas", 40 * DAY), 1)
        self.assertEqual({p: p.read_bytes() for p in self.trial.archives("atlas")}, keep)

    def test_future_and_linked_copies_do_not_count(self):
        verified, link, future = self.save(1), self.save(2), self.save(5)
        outside = link.rename(self.root / "outside")
        data = outside.read_bytes()
        link.symlink_to(outside)
        self.retention(1)
        self.assertEqual(prune(self.root, self.key, "atlas", 4 * DAY), 0)
        self.assertTrue(verified.exists())
        self.assertTrue(future.exists())
        self.assertTrue(link.is_symlink())
        self.assertEqual(outside.read_bytes(), data)

    def test_wrong_key_or_invalid_policy_never_deletes(self):
        copies = [self.save(1), self.save(2)]
        other = AESGCM.generate_key(bit_length=256)
        self.assertEqual(prune(self.root, other, "atlas", 40 * DAY), 0)
        for days in (0, -1, 1.5, "unknown"):
            with self.subTest(days=days):
                self.retention(days)
                self.assertEqual(prune(self.root, self.key, "atlas", 40 * DAY), 0)
                self.assertCountEqual(self.trial.archives("atlas"), copies)

    def test_prune_excluded_during_publication_and_runs_on_success(self):
        first = self.save(1)
        self.save(2)
        with profile_lock(first.parent) as acquired:
            self.assertTrue(acquired)
            self.assertIsNone(prune(self.root, self.key, "atlas", 40 * DAY))
            self.assertEqual(len(self.trial.archives("atlas")), 2)
        latest = self.save(40)
        self.assertEqual(self.trial.archives("atlas"), [latest])
