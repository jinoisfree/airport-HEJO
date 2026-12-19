"""06A synthetic scheduling only. Never open a host profile or launch Hermes."""
import fcntl
import os
import re
import sqlite3
import stat
import sys
import tempfile
from contextlib import closing, contextmanager
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin"))
from hejo_app.clock import SystemClock
from hejo_app.store import Store
from test_copy import AUTH_FAILED, encrypt_fixture, read_items

DAY = 86400
PROFILES = ("atlas", "beta")


class Trial:
    def __enter__(self):
        self.temp = tempfile.TemporaryDirectory(prefix="hejo-schedule-")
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


def trial_directory(root, profile, now):
    home = Path(os.environ["HOME"])
    if (profile not in PROFILES or type(now) is not int or now <= 0
            or not home.name.startswith("hejo-schedule-")
            or root != home / "hermes" / "hejo_app"
            or root != Path(os.environ["HERMES_HOME"]) / "hejo_app"
            or any(p.is_symlink() for p in (root.parent, root, root / "vault_backups", root / "hejo.db"))):
        raise ValueError("invalid trial")
    return root / "vault_backups" / profile


def cleanup_pending(target):
    # Only the outstanding DB slot can own a staging name. Never sweep a glob.
    pending = target.with_suffix(".pending")
    try:
        info = pending.lstat()
    except FileNotFoundError:
        return
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077
            or (info.st_nlink != 1 and not (info.st_nlink == 2 and not target.is_symlink()
                                           and target.exists() and pending.samefile(target)))):
        raise PermissionError("unexpected staging file")
    pending.unlink()


def publish_slot(target, data, checkpoint):
    pending = target.with_suffix(".pending")
    fd = os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as output:
            middle = len(data) // 2
            output.write(data[:middle])
            output.flush()
            checkpoint("partial")
            output.write(data[middle:])
            output.flush()
            os.fsync(output.fileno())
            checkpoint("synced")
            os.link(pending, target)
            checkpoint("linked")
    finally:
        cleanup_pending(target)


def prune_locked(db, directory, key, profile, now):
    days, state = db.execute("SELECT retention_days, last_state FROM vault_backup_policy WHERE profile=?",
                             (profile,)).fetchone()
    if type(days) is not int or days < 1 or state != "saved":
        return 0
    valid = []
    for path in directory.iterdir():
        if not re.fullmatch(r"[1-9][0-9]*\.enc", path.name):
            continue
        slot = int(path.stem)
        if slot > now:
            continue
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            continue
        try:
            verify_copy(path, key, profile, slot)
        except SystemExit as error:
            if error.code != AUTH_FAILED:
                raise
            continue
        except ValueError:
            continue
        valid.append((slot, path))
    removed = 0
    for slot, path in sorted(valid)[:-1]:
        if slot <= now - days * DAY:
            path.unlink()
            removed += 1
    return removed


def prune(root, key, profile, now):
    directory = trial_directory(root, profile, now)
    with profile_lock(directory) as acquired:
        if not acquired:
            return None
        with closing(sqlite3.connect(root / "hejo.db")) as db:
            return prune_locked(db, directory, key, profile, now)


def run(root, key, profile, now, *, manual=False, checkpoint=lambda stage: None):
    directory = trial_directory(root, profile, now)
    with profile_lock(directory) as acquired:
        if not acquired:
            return "busy"
        with closing(sqlite3.connect(root / "hejo.db", isolation_level=None)) as db:
            enabled, days, last, state = db.execute(
                "SELECT enabled, interval_days, last_run, last_state FROM vault_backup_policy "
                "WHERE profile=?", (profile,)).fetchone()
            if state == "running":
                cleanup_pending(directory / f"{last}.enc")
            if not manual and not enabled:
                return "skip"
            slot = last
            if state == "running":
                target = directory / f"{last}.enc"
                if target.exists():
                    # Reconcile a committed file before evaluating missed intervals.
                    verify_copy(target, key, profile, last)
                    db.execute("UPDATE vault_backup_policy SET last_state='saved' WHERE profile=?", (profile,))
                    prune_locked(db, directory, key, profile, now)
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
            publish_slot(target, encrypt_fixture(key, binding, b'["synthetic"]'), checkpoint)
            checkpoint("published")
            verify_copy(target, key, profile, slot)
            db.execute("UPDATE vault_backup_policy SET last_state='saved' WHERE profile=?", (profile,))
            checkpoint("recorded")
            prune_locked(db, directory, key, profile, now)
            return "saved"


def verify_copy(target, key, profile, slot):
    if not stat.S_ISREG(target.lstat().st_mode):
        raise ValueError("not a regular archive")
    if read_items(target.read_bytes(), key, f"{profile}:{slot}".encode()) != ["synthetic"]:
        raise ValueError("invalid copy")
