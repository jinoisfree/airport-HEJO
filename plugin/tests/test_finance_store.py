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


def old_finance_chat_keys(path):
    """옛 금융 전용 채팅이 남긴 금융 DB 키(V7.3 모양)를 장부 파일에 직접 넣는다."""
    chat = dict(profile="nova", revision=17, requests={"stopped": None},
                pairs=[dict(id="0", month="2026-01", user="예산 얼마 남았어?", assistant="답변")])
    def encode(value):  # 옛 플러그인도 같은 저장 형식(finance_store의 JSON 직렬화)을 썼다
        return json.dumps(value, ensure_ascii=False, separators=(",", ":"))

    old = {
        "finance_chat": encode(chat),
        "finance_topics": encode({"version": 1, "owners": {"nova": {"selected": "t1", "topics": []}}}),
        "finance_entry_results": encode({"r1": {"transaction_id": "x"}}),
    }
    with closing(sqlite3.connect(path)) as db, db:
        db.executemany("INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)", old.items())
    return old


def test_old_finance_chat_keys_are_read_without_errors_and_kept_untouched(store):
    """T5(AC-5.2): 옛 금융 대화가 든 금융 DB를 열어도 오류가 없고, 옛 키는 지우지도 옮기지도 않으며 장부 판 번호에 영향이 없다."""
    directory = store.path.parent / "finance"
    with state_for(store) as state:
        state["transactions"].append({"id": "before"})
    old = old_finance_chat_keys(directory / "ledger.db")
    version = json.loads(rows(directory / "ledger.db")["ledger_version"])
    with state_for(store, read_only=True) as state:
        assert state["transactions"] == [{"id": "before"}]
    with state_for(store) as state:
        state["transactions"].append({"id": "after"})
    saved = rows(directory / "ledger.db")
    assert {key: saved[key] for key in old} == old  # 값이 글자 그대로 남는다
    assert json.loads(saved["ledger_version"]) == version + 1  # 장부 변경 한 번만 판 번호를 올린다
    assert not list(directory.glob("before-topics-*"))  # 옛 대화를 옮기거나 백업하지 않는다
    with closing(Store(store.path, SystemClock())) as restarted, state_for(restarted, read_only=True) as state:
        assert state["transactions"] == [{"id": "before"}, {"id": "after"}]


def test_change_log_key_does_not_move_the_ledger_version(store):
    """T5b: `finance_changes` 키가 있는 금융 DB를 조회만 하면 ledger_version이 그대로이고, 그 키만 바뀌어도 판 번호가 오르지 않는다."""
    ledger = store.path.parent / "finance" / "ledger.db"
    with state_for(store) as state:
        state["transactions"].append({"id": "t1"})
        state["finance_changes"] = [dict(id="chg_1", at="2026-01-01T00:00:00+09:00", profile="nova", action="save",
                                         summary="거래 추가", status="undoable", diff=[])]
    version = json.loads(rows(ledger)["ledger_version"])
    with state_for(store, read_only=True):
        pass
    with state_for(store):
        pass
    assert json.loads(rows(ledger)["ledger_version"]) == version
    with state_for(store) as state:
        state["finance_changes"][0]["status"] = "undone"
    saved = rows(ledger)
    assert json.loads(saved["ledger_version"]) == version and json.loads(saved["finance_changes"])[0]["status"] == "undone"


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
