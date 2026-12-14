"""임시 플러그인 DB에서 가계부 저장 경계와 중단된 이관을 확인한다."""

import hashlib
import json
import sqlite3
import stat
from contextlib import closing

import pytest

from hejo_app.clock import SystemClock
from hejo_app import finance_chat_history as history, finance_chat_topics as topics, finance_store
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


def old_chat(store, count):
    chat = dict(profile="nova", revision=17, pairs=[], requests={"stopped": None})
    for number in range(count):
        request = str(number)
        question = f"예산 {number}"
        chat["pairs"].append(dict(id=request, month="2026-01", user=question, assistant=f"답변 {number}"))
        chat["requests"][request] = hashlib.sha256(("2026-01" + question).encode()).hexdigest()
    with state_for(store) as state:
        state["devices"].append({"name": "phone", "hash": "a" * 64})
        state["finance_chat"] = chat
    return chat


@pytest.mark.parametrize("count", [0, 1, 50])
def test_topic_migration_and_restart_preserve_order_and_fingerprints(store, count):
    original = old_chat(store, count)
    directory = store.path.parent / "finance"
    paths = [directory / name for name in ("ledger.db", "devices.db")]
    before = [rows(path) for path in paths]
    with state_for(store, read_only=True) as state:
        first, = topics.rows(state)
        assert state["finance_chat"] == original
    with state_for(store) as state:
        assert topics.rows(state) == [first]
        topics.change(state, "chat_new")
        history.append(state, dict(request_id="0", month="2026-01", text="다른 질문"), "다른 답변")
        topics.change(state, "chat_select", first["topic_id"])
        state["transactions"].append({"id": "after-migration"})
    backup, = directory.glob("before-topics-*")
    assert stat.S_IMODE(backup.stat().st_mode) == 0o700
    for path, snapshot in zip(paths, before):
        copy = backup / path.name
        assert stat.S_IMODE(copy.stat().st_mode) == 0o600
        assert rows(copy) == snapshot

    # 구버전과 같은 키만 읽는다. 하향 전환 점검 중 원본을 과거 백업으로 덮지 않는다.
    ledger = rows(paths[0])
    assert json.loads(ledger["finance_chat"]) == dict(original, revision=19)
    assert json.loads(ledger["transactions"]) == [{"id": "after-migration"}]
    with closing(Store(store.path, SystemClock())) as restarted:
        with state_for(restarted) as state:
            assert state["finance_chat"] == dict(original, revision=19)
            other, current = topics.rows(state)
            assert current == first
            assert other["selected"] == "false"
            history.append(state, dict(request_id="next", month="2026-01", text="새 질문"), "새 답변")
            assert state["finance_chat"]["pairs"][:-1] == original["pairs"][-49:]
            assert original["requests"].items() <= state["finance_chat"]["requests"].items()
            topics.change(state, "chat_select", other["topic_id"])
            assert [row["text"] for row in history.rows(state)] == ["다른 질문", "다른 답변"]
        with state_for(restarted, read_only=True) as state:
            assert state["transactions"] == [{"id": "after-migration"}]
    assert list(directory.glob("before-topics-*")) == [backup]


@pytest.mark.parametrize("failure", ["backup", "mismatch", "after_write"])
def test_topic_migration_failure_preserves_both_originals(store, monkeypatch, failure):
    original = old_chat(store, 50)
    paths = [store.path.parent / "finance" / name for name in ("ledger.db", "devices.db")]
    before = [(hashlib.sha256(p.read_bytes()).digest(), rows(p)) for p in paths]
    save = finance_store._save
    signature = finance_store._signature

    def fail_backup(*args, **kwargs):
        raise OSError("backup unavailable")

    def fail_save(*args):
        save(*args)
        raise sqlite3.OperationalError("migration interrupted")

    def mismatch(db, schema):
        count, digest = signature(db, schema)
        return count, b"wrong" if schema == "devices" else digest

    with monkeypatch.context() as patch:
        if failure == "backup":
            patch.setattr(finance_store.tempfile, "mkdtemp", fail_backup)
        elif failure == "mismatch":
            patch.setattr(finance_store, "_signature", mismatch)
        else:
            patch.setattr(finance_store, "_save", fail_save)
        with pytest.raises(StoreError, match="finance topic migration failed"), state_for(store):
            pytest.fail("migration still pending")
    assert [(hashlib.sha256(p.read_bytes()).digest(), rows(p)) for p in paths] == before
    with state_for(store, read_only=True) as state:
        assert state["finance_chat"] == original
        assert len(topics.rows(state)) == 1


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
