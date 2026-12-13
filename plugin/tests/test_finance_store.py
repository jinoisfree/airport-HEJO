"""임시 플러그인 DB에서 가계부 저장 경계와 중단된 이관을 확인한다."""

import json
import sqlite3
import stat
from contextlib import closing

import pytest

from hejo_app.clock import SystemClock
from hejo_app.finance_store import authenticated_state, state_for
from hejo_app.store import Store, StoreError


@pytest.fixture
def store(hermes_home):
    with closing(Store(hermes_home / "hejo_app" / "hejo.db", SystemClock())) as instance:
        yield instance


def rows(path):
    with closing(sqlite3.connect(path)) as db:
        assert db.execute("PRAGMA journal_mode").fetchone() == ("delete",)
        return dict(db.execute("SELECT key,value FROM meta"))


def test_unauthorized_request_never_decodes_or_migrates_ledger(store):
    store.run("INSERT INTO meta VALUES ('finance:transactions', 'invalid json')")
    with pytest.raises(PermissionError), authenticated_state(store, "x" * 43):
        pytest.fail("unexpected access")
    assert store.scalar("SELECT value FROM meta WHERE key='finance:transactions'") == "invalid json"


def test_separate_private_files_and_atomic_rollback(store):
    directory = store.path.parent / "finance"
    ledger, devices = directory / "ledger.db", directory / "devices.db"
    device = {"name": "phone", "hash": "a" * 64}
    with state_for(store) as state:
        state["devices"].append(device)
        state["transactions"].append({"amount": 10})
    assert stat.S_IMODE(directory.stat().st_mode) == 0o700
    for path in (ledger, devices):
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert rows(devices).keys() == {"devices"}
    assert json.loads(rows(devices)["devices"]) == [device]
    assert "devices" not in rows(ledger)
    assert json.loads(rows(ledger)["transactions"]) == [{"amount": 10}]
    assert not store.all("SELECT key FROM meta WHERE key GLOB 'finance:*'")

    with closing(sqlite3.connect(ledger)) as db:
        db.execute("""CREATE TRIGGER fail BEFORE INSERT ON meta
                      BEGIN SELECT RAISE(ABORT, 'ledger unavailable'); END""")
    with pytest.raises(sqlite3.IntegrityError, match="ledger unavailable"), state_for(store) as state:
        state["devices"].clear()
        state["transactions"].clear()
    with state_for(store, read_only=True) as state:
        assert state["devices"] == [device]
        assert state["transactions"] == [{"amount": 10}]


@pytest.mark.parametrize("conflict", [False, True])
def test_migration_after_failed_cleanup(store, conflict):
    store.run("INSERT INTO meta VALUES ('finance:devices', '[]')")
    store.run("INSERT INTO meta VALUES ('finance:transactions', '[1]')")
    store.run("""CREATE TRIGGER fail BEFORE DELETE ON meta
                 BEGIN SELECT RAISE(ABORT, 'cleanup failed'); END""")
    with pytest.raises(sqlite3.IntegrityError, match="cleanup failed"), state_for(store):
        pytest.fail("migration still pending")
    ledger = store.path.parent / "finance" / "ledger.db"
    assert rows(ledger) == {"transactions": "[1]"}
    assert rows(ledger.parent / "devices.db") == {"devices": "[]"}
    assert store.scalar("SELECT count(*) FROM meta WHERE key GLOB 'finance:*'") == 2
    store.run("DROP TRIGGER fail")
    if conflict:
        store.run("UPDATE meta SET value='[2]' WHERE key='finance:transactions'")
        with pytest.raises(StoreError, match="conflict"), state_for(store):
            pytest.fail("different copies")
        assert store.scalar("SELECT value FROM meta WHERE key='finance:transactions'") == "[2]"
    else:
        with state_for(store, read_only=True) as state:
            assert state["transactions"] == [1]
            state["transactions"].clear()
        assert not store.all("SELECT key FROM meta WHERE key GLOB 'finance:*'")
        assert store.scalar("SELECT value FROM meta WHERE key='db_epoch'")
    assert rows(ledger) == {"transactions": "[1]"}


@pytest.mark.parametrize("name", ["", "ledger.db", "devices.db", "ledger.db-journal"])
def test_reject_symlinks(store, name):
    directory = store.path.parent / "finance"
    target = store.path.parent / "other"
    if name:
        directory.mkdir()
        target.write_bytes(b"unchanged")
    else:
        target.mkdir()
    original_mode = target.stat().st_mode
    (directory / name).symlink_to(target)
    with pytest.raises((StoreError, OSError)), state_for(store):
        pytest.fail("followed link")
    assert target.stat().st_mode == original_mode
    if name:
        assert target.read_bytes() == b"unchanged"
    else:
        assert not list(target.iterdir())
