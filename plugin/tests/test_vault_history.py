import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing

import pytest

from harness import TestClock
from hejo_app.store import Store, StoreError


def test_scope_retention_and_atomic_claim(tmp_path):
    clock = TestClock()
    path = tmp_path / "history.db"
    store = Store(path, clock)
    with ThreadPoolExecutor(max_workers=4) as pool:
        assert sum(pool.map(store.vault_claim, ["call"] * 8)) == 1
    store.vault_record("a", "atlas", "lock", "approved", "running")
    result = store.vault_record("a", "atlas", "lock", "approved", "succeeded")
    store.vault_record("b", "beta", "vault.unlock", "denied", "not_started")
    with pytest.raises(ValueError):
        store.vault_record("b", "beta", "vault.unlock", "approved", "succeeded")
    store.close()
    store = Store(path, clock)
    assert store.schema_version == 3
    assert not store.vault_claim("call")
    assert store.vault_results(["atlas"]) == [result]
    assert not store.vault_results([])
    clock.advance(30 * 86400 - 1)
    assert len(store.vault_results(["atlas", "beta"])) == 2
    clock.advance(1)
    assert store.vault_results(["atlas"]) == []
    assert not store.vault_claim("call")
    store.close()


def test_backup_policy_defaults_and_profile_isolation_after_reopen(hermes_home):
    # Exercise the policy table only. No scheduler, archive or real Vault source.
    directory = hermes_home / "hejo_app"
    directory.mkdir(exist_ok=True)
    path = directory / "hejo.db"
    clock = TestClock()
    with closing(Store(path, clock)) as store:
        with store.txn():
            for profile in ("atlas", "beta"):
                store.run("INSERT INTO vault_backup_policy(profile) VALUES (?)", (profile,))
            store.run("UPDATE vault_backup_policy SET enabled=1, interval_days=2, retention_days=60, "
                      "last_run=100, last_state='failed' WHERE profile='atlas'")

    with closing(Store(path, clock)) as store:
        query = "SELECT * FROM vault_backup_policy WHERE profile=?"
        assert dict(store.one(query, ("beta",))) == dict(
            profile="beta", enabled=0, interval_days=1, retention_days=30, last_run=None, last_state=None)
        assert dict(store.one(query, ("atlas",))) == dict(
            profile="atlas", enabled=1, interval_days=2, retention_days=60, last_run=100, last_state="failed")
    assert not (directory / "vault_backups").exists()


def test_incompatible_schema_rolls_back_additions(tmp_path):
    path = tmp_path / "conflict.db"
    with sqlite3.connect(path) as db:
        db.execute("CREATE TABLE vault_backup_policy(other TEXT)")
    with pytest.raises(StoreError):
        Store(path, TestClock())
    with sqlite3.connect(path) as db:
        assert not db.execute("SELECT name FROM sqlite_master WHERE name='vault_audit'").fetchall()


def test_crash_during_action_is_not_reported_as_running_after_restart(tmp_path):
    clock = TestClock()
    path = tmp_path / "interrupted.db"
    store = Store(path, clock)
    assert store.vault_claim("original")
    store.vault_record("a", "atlas", "vault.unlock", "approved", "running")
    store.close()
    store = Store(path, clock)
    assert store.vault_results(["atlas"])[0]["state"] == "unknown"
    assert not store.vault_claim("original")
    store.close()
