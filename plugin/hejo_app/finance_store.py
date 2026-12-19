"""가계부와 수신 기기 데이터의 원자적 저장 및 기존 meta 이관."""

import json
import os
import sqlite3
import stat
from contextlib import closing, contextmanager

from .finance_ingress import authenticate
from .store import StoreError


def _private_file(path):
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise StoreError("unsafe finance file")
        os.fchmod(fd, 0o600)
    finally:
        os.close(fd)


@contextmanager
def _transaction(directory):
    directory.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)
    try:
        os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    ledger = directory / "ledger.db"
    devices = directory / "devices.db"
    for path in (ledger, devices):
        _private_file(path)
        for suffix in ("-journal", "-wal", "-shm"):
            if path.with_name(path.name + suffix).is_symlink():
                raise StoreError("unsafe finance journal")

    # 두 파일의 커밋을 묶으려면 main도 디스크 DB여야 하고 WAL을 쓰면 안 된다.
    with closing(sqlite3.connect(ledger, isolation_level=None, timeout=10)) as db, db:
        db.execute("ATTACH DATABASE ? AS devices", (str(devices),))
        for schema in ("main", "devices"):
            if db.execute(f"PRAGMA {schema}.journal_mode=DELETE").fetchone()[0] != "delete":
                raise StoreError("finance journal mode unavailable")
            db.execute(f"PRAGMA {schema}.synchronous=FULL")
        db.execute("BEGIN IMMEDIATE")
        for schema in ("main", "devices"):
            db.execute(f"CREATE TABLE IF NOT EXISTS {schema}.meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        yield db


def _save(db, key, encoded):
    schema = "devices" if key == "devices" else "main"
    result = db.execute(f"INSERT OR REPLACE INTO {schema}.meta(key,value) VALUES (?,?)", (key, encoded))
    if result.rowcount != 1:
        raise StoreError("finance write failed")


# 장부 판 번호(ledger_version)를 올리지 않는 키. `finance_chat`은 금융 총괄 지정(profile·revision)의 원본이고,
# `finance_topics`·`finance_entry_results`와 `finance_chat`의 나머지 값은 옛 금융 대화 기록이다(읽지 않고 그대로 보존한다).
# `finance_changes`는 금융 총괄이 도구로 한 장부 변경의 기록이다.
NON_LEDGER = frozenset({"finance_topics", "finance_chat", "finance_entry_results", "finance_changes", "devices"})


def _encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _write_changes(db, state, old, defaults):
    changed = False
    for key, value in state.items():
        if key == "ledger_version":
            continue
        encoded = _encode(value)
        if old.get(key) != encoded:
            _save(db, key, encoded)
            if key not in NON_LEDGER and defaults.get(key) != encoded:
                changed = True
    if changed:
        _save(db, "ledger_version", _encode(state["ledger_version"] + 1))


@contextmanager
def state_for(store, *, read_only=False):
    with _state(store, read_only=read_only) as (state, _):
        yield state


@contextmanager
def authenticated_state(store, token):
    if not token:
        raise PermissionError
    with _state(store, token=token) as result:
        yield result


@contextmanager
def _state(store, *, read_only=False, token=None):
    directory = store.path.parent / "finance"
    while True:
        with store.txn():
            legacy_devices = store.scalar("SELECT value FROM meta WHERE key='finance:devices'")
            with _transaction(directory) as db:
                devices = dict(db.execute("SELECT key,value FROM devices.meta"))
                # 같은 잠금 안에서 키부터 검증한다. 거부한 요청은 장부를 읽거나 이관하지 않는다.
                device_id = None
                if token is not None:
                    encoded = legacy_devices if legacy_devices is not None else devices.get("devices", "[]")
                    device_id = authenticate(json.loads(encoded), token)
                legacy = {key.removeprefix("finance:"): value for key, value in
                          store.all("SELECT key,value FROM meta WHERE key GLOB 'finance:*'")}
                old = dict(db.execute("SELECT key,value FROM main.meta"))
                if "devices" in old or devices.keys() - {"devices"}:
                    raise StoreError("misplaced finance data")
                old.update(devices)
                if legacy and old and old != legacy:
                    raise StoreError("finance migration conflict")

                state = dict(ledger_version=0, accounts=[], movements=[], devices=[], inbox=[],
                             transactions=[], rules={}, budgets={}, allocations={}, receipts={},
                             reports=[], settings=dict(profile="", daily="false", weekly="false",
                                                       monthly="false", budget_alert="false"))
                for key, value in (legacy or old).items():
                    state[key] = json.loads(value)
                for row in state["movements"]:
                    if row["kind"] == "deposit":
                        row.setdefault("income_kind", "unclassified")
                if not legacy:
                    if not read_only:
                        # 첫 저장 시 기본 행 생성만으로 미리보기 지문을 만료시키지 않는다.
                        defaults = {k: _encode(v) for k, v in state.items() if k not in old}
                    yield state, device_id
                    if not read_only:
                        _write_changes(db, state, old, defaults)
                    return
                if not old:
                    for key, value in legacy.items():
                        _save(db, key, value)
            # 복사본 커밋 뒤에만 원본을 지운다. 삭제 실패 시 같은 복사본만 재사용한다.
            if store.run("DELETE FROM meta WHERE key GLOB 'finance:*'").rowcount != len(legacy):
                raise StoreError("finance migration cleanup failed")
        # 기존 DB의 삭제까지 확정된 뒤 새 트랜잭션에서 호출자 변경을 받는다.
