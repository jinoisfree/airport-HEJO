import asyncio
import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from threading import Event
from types import SimpleNamespace

import pytest

from harness import TestClock, async_test, make_env
from hejo_app.head.vault_requests import VaultRequests
from hejo_app.store import Store, StoreError
from test_vault_approval import _payment


@async_test
async def test_staff_eligibility_with_local_studio_in_write_transaction(hermes_home, monkeypatch):
    from hejo_app import runtime
    from hejo_app.vault_staff_sync import VaultStaffSync

    async with make_env(hermes_home) as env:
        runtime._attach_local_studio(env.runtime)
        service = env.runtime.service
        staff = VaultStaffSync(service, all_managed=True)
        scope = SimpleNamespace(head=lambda: "atlas", is_managed=lambda profile: True)
        connect = sqlite3.connect

        def immediate(*args, **kwargs):
            kwargs["timeout"] = 0
            return connect(*args, **kwargs)

        monkeypatch.setattr(sqlite3, "connect", immediate)
        with service.store.txn():
            assert staff._eligible(scope, "beta")
            assert not staff._eligible(scope, "atlas")
            assert service.store.conn.in_transaction


def test_payment_audit_projects_only_minimal_fields(tmp_path):
    clock = TestClock()
    path = tmp_path / "audit.db"
    # 합성 결제 요청을 기록 경계에만 전달한다. 결제 실행이나 승인 경로는 호출하지 않는다.
    request = SimpleNamespace(**_payment(), password="protected-marker", signature="signature-marker",
                              settled=Event())
    expected = dict(id=request.id, profile=request.profile, action="payment.use",
                    decision="denied", state="not_started", at=int(clock.now().timestamp()))
    with closing(Store(path, clock)) as store:
        requests = VaultRequests(SimpleNamespace(store=store))
        assert requests._record(request, "denied", "not_started") == expected
    with closing(Store(path, clock)) as store:
        assert [dict(row) for row in store.all("SELECT * FROM vault_audit")] == [expected]
        assert store.vault_results([request.profile]) == [expected]


@pytest.mark.parametrize("trigger", ["restart", "empty_scope", "write"])
def test_retention_removes_only_due_rows(tmp_path, trigger):
    clock = TestClock()
    path = tmp_path / "history.db"
    with closing(Store(path, clock)) as store:
        assert store.vault_claim("unresolved")
        store.vault_record("old", "atlas", "lock", "approved", "failed")
        clock.advance(1)
        store.vault_record("new", "beta", "vault.unlock", "denied", "not_started")
        clock.advance(30 * 86400 - 2)

    with closing(Store(path, clock)) as store:
        assert store.scalar("SELECT COUNT(*) FROM vault_audit") == 2
        clock.advance(1)
        if trigger == "empty_scope":
            assert store.vault_results([]) == []
        elif trigger == "write":
            store.vault_record("current", "beta", "lock", "expired", "not_started")
        if trigger != "restart":
            assert store.one("SELECT id FROM vault_audit WHERE id='old'") is None

    with closing(Store(path, clock)) as store:
        assert store.one("SELECT id FROM vault_audit WHERE id='old'") is None
        assert store.one("SELECT id FROM vault_audit WHERE id='new'") is not None
        assert not store.vault_claim("unresolved")


@async_test
async def test_retention_without_approval_traffic(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        service.store.vault_record("old", "atlas", "lock", "approved", "succeeded")
        env.clock.advance(30 * 86400 - 1)
        env.runtime.engine._maintain()
        assert service.store.scalar("SELECT COUNT(*) FROM vault_audit") == 1
        env.clock.advance(1)
        env.runtime.engine._maintain()
        assert service.store.scalar("SELECT COUNT(*) FROM vault_audit") == 0


@pytest.mark.parametrize("failed", ["tick_daily", "expire_vault_history", "purge"])
@async_test
async def test_cleanup_runs_independently_and_stops_with_the_engine(hermes_home, monkeypatch, failed):
    async with make_env(hermes_home) as env:
        engine = env.runtime.engine
        calls = []

        async def runner():
            run("tick_daily")

        def run(name):
            calls.append(name)
            if name == failed:
                raise RuntimeError("정리 중단")

        monkeypatch.setattr(engine.store, "expire_vault_history", lambda: run("expire_vault_history"))
        monkeypatch.setattr(engine.artifacts, "purge", lambda: run("purge"))
        engine.tick_daily = runner
        engine.start_daily()
        task = engine.daily_task
        engine.start_daily()
        await asyncio.sleep(0)
        assert calls == ["tick_daily", "expire_vault_history", "purge"]
        assert engine.daily_task is task and not task.done()
    assert task.done() and engine.daily_task is None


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
    assert store.schema_version == 4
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
