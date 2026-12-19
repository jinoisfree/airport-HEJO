"""06A synthetic scheduling only. Never open a host profile or launch Hermes."""
import fcntl
import os
import sqlite3
import sys
import tempfile
from contextlib import closing, contextmanager
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin"))
from hejo_app.clock import SystemClock
from hejo_app.store import Store
from test_copy import encrypt_fixture, publish_copy, read_items

DAY = 86400
PROFILES = ("atlas", "beta")


class Trial:
    def __enter__(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "hermes" / "hejo_app"
        self.root.mkdir(parents=True)
        self.env = patch.dict(os.environ, HOME=self.temp.name, HERMES_HOME=str(self.root.parent))
        self.env.start()
        self.key = AESGCM.generate_key(bit_length=256)
        with closing(Store(self.root / "hejo.db", SystemClock())) as store:
            for profile in PROFILES:
                store.run("INSERT INTO vault_backup_policy(profile, enabled, last_run) VALUES (?, 1, 0)",
                          (profile,))
                (self.root / "vault_backups" / profile).mkdir(mode=0o700, parents=True)
        return self

    def __exit__(self, *args):
        self.env.stop()
        self.temp.cleanup()

    def archives(self, profile):
        return sorted((self.root / "vault_backups" / profile).glob("*.enc"))


@contextmanager
def profile_lock(directory):
    # Lock the stable employee directory. Process death releases the descriptor.
    fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
        else:
            yield True
    finally:
        os.close(fd)


def run(root, key, profile, now, *, manual=False, checkpoint=lambda stage: None):
    if (profile not in PROFILES or type(now) is not int or now <= 0
            or root != Path(os.environ["HERMES_HOME"]) / "hejo_app"):
        raise ValueError("invalid trial")
    directory = root / "vault_backups" / profile
    with profile_lock(directory) as acquired:
        if not acquired:
            return "busy"
        with closing(sqlite3.connect(root / "hejo.db", isolation_level=None)) as db:
            enabled, days, last, state = db.execute(
                "SELECT enabled, interval_days, last_run, last_state FROM vault_backup_policy "
                "WHERE profile=?", (profile,)).fetchone()
            if not manual and not enabled:
                return "skip"
            slot = last
            if state == "running":
                target = directory / f"{last}.enc"
                if target.exists():
                    # Reconcile a committed file before evaluating missed intervals.
                    verify_copy(target, key, profile, last)
                    db.execute("UPDATE vault_backup_policy SET last_state='saved' WHERE profile=?", (profile,))
                    if now < last + days * DAY:
                        return "reconciled"
                else:
                    # No publication. Collapse an overdue claim into the latest run.
                    if now < last:
                        return "skip"
            elif last is not None and (now <= last or (not manual and now < last + days * DAY)):
                return "skip"
            if state != "running" or now >= last + days * DAY:
                if (directory / f"{now}.enc").exists():
                    return "skip"
                slot = now
                db.execute("UPDATE vault_backup_policy SET last_run=?, last_state='running' WHERE profile=?",
                           (slot, profile))
                checkpoint("claimed")

            # Authenticate both employee and run, including on reconciliation.
            target = directory / f"{slot}.enc"
            binding = f"{profile}:{slot}".encode()
            checkpoint("creating")
            publish_copy(target, encrypt_fixture(key, binding, b'["synthetic"]'))
            checkpoint("published")
            verify_copy(target, key, profile, slot)
            db.execute("UPDATE vault_backup_policy SET last_state='saved' WHERE profile=?", (profile,))
            checkpoint("recorded")
            return "saved"


def verify_copy(target, key, profile, slot):
    if read_items(target.read_bytes(), key, f"{profile}:{slot}".encode()) != ["synthetic"]:
        raise ValueError("invalid copy")
