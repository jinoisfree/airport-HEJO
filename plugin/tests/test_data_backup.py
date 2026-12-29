"""HEJO 자료 백업(계약 10절): 하루 한 벌과 보관, 담지 않는 값, 되지 않을 때의 까닭과 알림, 되살리기 스크립트.

실제 외장 볼륨은 쓰지 않는다. 임시 폴더와 diskutil 대역은 `head/test_recall_volume.py`와 같은 방식이다.
"""

from __future__ import annotations

import asyncio
import errno
import hashlib
import io
import json
import os
import plistlib
import sqlite3
import stat
import subprocess
import sys
import tarfile
import threading
from contextlib import closing
from datetime import date, datetime, timedelta, timezone
from importlib.util import find_spec, module_from_spec, spec_from_file_location
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import pytest
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from fake_hermes import Complete, Delta, ToolEnd, ToolStart
from harness import REPO_ROOT, TestClock, async_test, make_env, messages, new_topic, send
from hejo_app import data_backup, secret
from hejo_app.clock import format_ts, parse_ts
from hejo_app.finance_store import state_for
from hejo_app.head import recall_backup
from hejo_app.head.files import HeadFiles
from hejo_app.head.memory_store import MemoryStore, RecallStore
from hejo_app.head.recall_service import RecallService
from hejo_app.schedules.book import Book
from hejo_app.schedules.restore import recover
from hejo_app.store import Store

SCRIPT = REPO_ROOT / "scripts" / "hermes" / "hejo-data.py"
# 앱의 `RecallArchive(password:).seal`이 아래 암호로 잠근 `DataBackup.snapshot`의 묶음(가짜 대화·헤드 파일·원장)이다.
SAMPLE = Path(__file__).parent / "fixtures" / "hejo-data-sample.hejo"
PASSWORD = "sample passphrase"
DAY = date(2026, 3, 1)


@pytest.fixture
def ssd(tmp_path, monkeypatch):
    """등록한 전용 SSD. `meta`를 바꾸면 다른 볼륨이 된다."""
    mount = tmp_path.resolve() / "external"
    folder = mount / "hejo_app"
    folder.mkdir(mode=0o700, parents=True)
    identity = str(uuid4())
    meta = dict(VolumeUUID=identity, Internal=False, FileVault=True, SolidState=True, MountPoint=str(mount),
                GlobalPermissionsEnabled=True)
    run = subprocess.run

    def diskutil(args, **kwargs):
        if args[0] != "/usr/sbin/diskutil":
            return run(args, **kwargs)
        return SimpleNamespace(stdout=plistlib.dumps(meta))

    monkeypatch.setattr(subprocess, "run", diskutil)
    monkeypatch.setattr(Path, "is_mount", lambda path: path == mount)
    monkeypatch.setenv("HEJO_RECALL_MOUNT", str(mount))
    monkeypatch.setenv("HEJO_RECALL_VOLUME_UUID", identity)
    return SimpleNamespace(mount=mount, folder=folder, backups=folder / "recall" / "backups", meta=meta)


@pytest.fixture
def calendar():
    """백업이 보는 오늘. `calendar(n)`은 첫날에서 n일 뒤로 옮긴다."""
    with patch.object(recall_backup, "date", wraps=date) as kept, patch.object(data_backup, "date", wraps=date) as made:
        def move(days: int) -> None:
            kept.today.return_value = made.today.return_value = DAY + timedelta(days=days)

        move(0)
        yield move


@pytest.fixture
def store(hermes_home):
    with closing(Store(hermes_home / "hejo_app" / "hejo.db", TestClock())) as store:
        yield store


def started(store) -> SimpleNamespace:
    """서버를 새로 켠 것. `told`에는 관제실에 남기려고 부른 글이 모인다."""
    service = RecallService(store.path.parent, MemoryStore(store), store.clock)
    told: list[str] = []
    service.data.tell = told.append
    return SimpleNamespace(service=service, data=service.data, told=told, tick=lambda: asyncio.run(service.data.tick()))


def everything(folder: Path) -> set[str]:
    return {str(path.relative_to(folder)) for path in folder.rglob("*")}


def unpacked(payload: bytes) -> dict[str, bytes]:
    with tarfile.open(fileobj=io.BytesIO(payload[32:]), mode="r:gz") as tar:
        return {member.name: tar.extractfile(member).read() for member in tar}


def keep_file(store, folder: Path, name: str, data: bytes) -> str:
    source = folder / name
    source.write_bytes(data)
    home = store.path.parent
    return HeadFiles(MemoryStore(store), home / "head_files", home).save(str(source), None).id


# -- 하루 한 벌과 보관 ---------------------------------------------------------------------------------------------
def test_first_run_makes_the_folder_and_keeps_one_copy_a_day(store, ssd, calendar):
    assert not (ssd.folder / "recall").exists()
    server = started(store)
    server.tick()
    copy = ssd.backups / "data-2026-03-01.bin"
    assert everything(ssd.folder) == {"recall", "recall/backups", "recall/backups/data-2026-03-01.bin", "recall/backups/data.json"}
    assert [stat.S_IMODE(path.stat().st_mode) for path in (ssd.backups.parent, ssd.backups, copy, ssd.backups / "data.json")] == [
        0o700, 0o700, 0o600, 0o600]
    payload = copy.read_bytes()
    assert json.loads((ssd.backups / "data.json").read_bytes()) == {
        "name": "data-2026-03-01.bin", "sha256": hashlib.sha256(payload).hexdigest()}
    assert payload[:32] == hashlib.sha256(payload[32:]).digest()
    assert server.service.status()["data_backup"] == {"day": "2026-03-01", "cloud": None, "trouble": None}

    written = copy.stat().st_ino
    server.tick()
    started(store).tick()  # 서버를 다시 켬
    assert copy.stat().st_ino == written and len(os.listdir(ssd.backups)) == 2
    calendar(1)
    server.tick()
    assert sorted(os.listdir(ssd.backups)) == ["data-2026-03-01.bin", "data-2026-03-02.bin", "data.json"]
    assert json.loads((ssd.backups / "data.json").read_bytes())["name"] == "data-2026-03-02.bin"
    assert server.told == []


@pytest.mark.parametrize("fault", ["write", "read back"])
def test_old_copies_stay_until_the_new_one_is_checked(store, ssd, calendar, fault):
    server = started(store)
    for day in range(7):
        calendar(day)
        server.tick()
    others = {"auto-2026-01-01.bin", "manual-2026-01-01-" + "0" * 32 + ".bin", "current.json"}  # 외부 대화의 파일
    for name in others:
        (ssd.backups / name).touch(mode=0o600)
    kept = set(os.listdir(ssd.backups))
    calendar(7)
    read = recall_backup._read
    broken = {"write": patch.object(os, "replace", side_effect=OSError),
              "read back": patch.object(recall_backup, "_read", lambda folder, name: read(folder, name)[:-1])}[fault]
    with broken:
        server.tick()
    assert set(os.listdir(ssd.backups)) == kept
    assert server.service.status()["data_backup"] == {"day": "2026-03-07", "cloud": None, "trouble": "백업을 만들지 못했어요"}
    server.tick()
    assert set(os.listdir(ssd.backups)) == kept - {"data-2026-03-01.bin"} | {"data-2026-03-08.bin"}
    assert server.data.trouble is None


def test_file_left_by_a_killed_server_is_gone_after_the_next_copy(store, ssd, calendar):
    """쓰던 중에 꺼지면 임시 파일을 지울 틈이 없다. 지운 대화가 들어 있을 수 있어 다음 사본을 만들 때 치운다."""
    with patch.object(os, "replace", side_effect=OSError), patch.object(os, "unlink", side_effect=FileNotFoundError):
        started(store).tick()
    left, = os.listdir(ssd.backups)
    assert left.endswith(".tmp") and (ssd.backups / left).stat().st_size > 32
    calendar(1)
    started(store).tick()
    assert sorted(os.listdir(ssd.backups)) == ["data-2026-03-02.bin", "data.json"]


def test_copy_without_its_upload_order_is_ordered_the_same_day(store, ssd, calendar):
    """사본은 저장됐는데 iCloud에 올릴 지시를 쓰지 못했다. 다음 주기에 다시 한다."""
    server = started(store)
    server.tick()
    calendar(1)
    with patch.object(recall_backup.RecallBackup, "_advertise", side_effect=OSError(errno.ENOSPC, "full")):
        server.tick()
    assert (ssd.backups / "data-2026-03-02.bin").is_file() and server.data.trouble == "SSD에 남은 공간이 없어요"
    server.tick()
    order, copy = json.loads((ssd.backups / "data.json").read_bytes()), ssd.backups / "data-2026-03-02.bin"
    assert order == {"name": copy.name, "sha256": hashlib.sha256(copy.read_bytes()).hexdigest()} and server.data.trouble is None


def test_broken_conversation_store_does_not_stop_it(store, ssd, calendar):
    """외부 대화의 저장소가 깨졌고 그쪽 일이 잠금을 쥐고 있어도 HEJO 자료는 백업된다."""
    recall = ssd.folder / "recall"
    recall.mkdir(mode=0o700)
    (recall / "recall.db").touch(mode=0o600)
    (recall / "recall.db").write_bytes(b"broken" * 1000)
    server = started(store)
    work = threading.Thread(target=server.tick, daemon=True)
    with server.service.lock:
        work.start()
        work.join(timeout=10)
        assert not work.is_alive()
    state = server.service.handle({"op": "status"})
    assert state["storage"] == "unavailable"
    assert state["data_backup"] == {"day": "2026-03-01", "cloud": None, "trouble": None}


@async_test
async def test_message_to_the_head_starts_while_the_copy_is_being_made(hermes_home, ssd, monkeypatch):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_head"] = True
        await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))
        _, topic = await new_topic(env, members=("default",), lead="default")
        env.fake.script("default", Delta("바로 답함"), Complete())
        making, go = threading.Event(), threading.Event()
        packed = data_backup._packed

        def slow(db):
            making.set()
            assert go.wait(10)
            return packed(db)

        monkeypatch.setattr(data_backup, "_packed", slow)
        tick = asyncio.create_task(env.runtime.head.external.data.tick())
        try:
            assert await asyncio.to_thread(making.wait, 5)
            await send(env, topic, "백업하는 동안 보낸 글", ["default"])
            await env.idle()
            assert (await messages(env, topic))[-1]["text"] == "바로 답함"
            assert not tick.done()
        finally:
            go.set()
        await tick
        assert [name for name in os.listdir(ssd.backups) if name.startswith("data-")]


# -- 되지 않는 까닭과 알림 -----------------------------------------------------------------------------------------
@pytest.mark.parametrize("gone", ["other volume", "unplugged", "settings lost"])
def test_missing_volume_writes_nowhere_and_tells_once(store, ssd, calendar, monkeypatch, gone):
    good = dict(ssd.meta)
    if gone == "settings lost":  # 한 번 되던 서버에서 볼륨 값이 사라짐
        started(store).tick()
        monkeypatch.delenv("HEJO_RECALL_MOUNT")
    elif gone == "other volume":
        ssd.meta["VolumeUUID"] = str(uuid4())
    else:
        monkeypatch.setattr(Path, "is_mount", lambda path: False)
    before = everything(ssd.mount)
    texts = []
    for day in range(1, 5):
        calendar(day)
        server = started(store)  # 날마다 다시 켜도 같다
        server.tick()
        server.tick()
        texts.append(server.told)
        assert server.service.status()["data_backup"] == {
            "day": None, "cloud": None, "trouble": "전용 SSD를 쓸 수 없어요. 연결과 준비 상태를 확인해 주세요"}
    assert everything(ssd.mount) == before
    assert {path.name for path in store.path.parent.iterdir()} <= {"hejo.db", "hejo.db-wal", "hejo.db-shm"}
    since = "2026-03-01" if gone == "settings lost" else "2026-03-02"  # 뒤의 것은 처음 시도한 날
    quiet = 1 if gone == "settings lost" else 2
    said = {text for told in texts for text in told}
    assert [len(told) for told in texts] == [0] * quiet + [2] * (4 - quiet)
    assert len(said) == 1 and said.pop().startswith(f"HEJO 자료 백업이 {since} 뒤로 되지 않았어요")

    if gone == "other volume":  # 다시 꽂으면 저절로 이어진다
        ssd.meta.update(good)
        server = started(store)
        server.tick()
        assert server.told == [] and server.data.trouble is None
        assert (ssd.backups / "data-2026-03-05.bin").is_file()


def test_full_volume_has_its_own_reason(store, ssd, calendar):
    server = started(store)
    with patch.object(os, "fsync", side_effect=OSError(errno.ENOSPC, "full")):
        server.tick()
    assert server.data.trouble == "SSD에 남은 공간이 없어요"
    assert os.listdir(ssd.backups) == []


@pytest.mark.parametrize("kept", [None, "HEJO_RECALL_VOLUME_UUID", "HEJO_RECALL_MOUNT"])
def test_never_configured_server_does_nothing(store, ssd, calendar, monkeypatch, kept):
    """볼륨 값 하나만 있는 옛 설정도 켠 것이 아니다. 그때의 폴더는 이 서버의 폴더라 사본을 두면 안 된다."""
    for name in {"HEJO_RECALL_VOLUME_UUID", "HEJO_RECALL_MOUNT"} - {kept}:
        monkeypatch.delenv(name)
    monkeypatch.setattr(Path, "is_mount", lambda path: path in (ssd.mount, store.path.parent))
    ssd.meta["MountPoint"] = str(store.path.parent)
    before = everything(ssd.mount)
    server = started(store)
    for day in range(4):
        calendar(day)
        server.tick()
    assert "data_backup" not in server.service.status()
    assert store.one("SELECT 1 FROM meta WHERE key = 'data_backup'") is None
    assert server.told == [] and everything(ssd.mount) == before
    assert not (store.path.parent / "recall").exists()


def test_stale_cloud_copy_is_told_only_while_the_volume_is_fine(store, ssd, calendar):
    server = started(store)
    server.tick()
    checked = ssd.backups / "icloud"
    checked.touch(mode=0o600)
    at = datetime(2026, 3, 1, 23, 50).timestamp()
    os.utime(checked, (at, at))
    for day in (1, 2):
        calendar(day)
        server.tick()
    assert server.told == []
    for day in (3, 4):
        calendar(day)
        server.tick()
    assert server.service.status()["data_backup"] == {"day": "2026-03-05", "cloud": "2026-03-01", "trouble": None}
    assert len(server.told) == 2 and len(set(server.told)) == 1
    assert server.told[0].startswith("iCloud 백업이 2026-03-01 뒤로 멈췄어요")
    server.told.clear()
    calendar(5)
    with patch.object(os, "replace", side_effect=OSError):
        server.tick()
    assert server.told == []
    checked.unlink()  # 앱에서 iCloud 백업을 끔
    server.tick()
    assert server.told == []


# -- 담는 것과 담지 않는 것 ----------------------------------------------------------------------------------------
def test_head_files_newest_first_up_to_the_limit(store, ssd, calendar, tmp_path, monkeypatch):
    monkeypatch.setattr(data_backup, "_FILES_MAX_BYTES", 10)
    ids = [keep_file(store, tmp_path, f"{n}.txt", bytes([n]) * 4) for n in range(6)]
    folder = store.path.parent / "head_files"
    (folder / ids[5]).unlink()
    (folder / ids[4]).unlink()
    (folder / ids[4]).symlink_to(tmp_path / "4.txt")
    (folder / ids[3]).write_bytes(b"12345")  # 목록의 크기와 다름
    server = started(store)
    server.tick()
    assert unpacked((ssd.backups / "data-2026-03-01.bin").read_bytes()).keys() == {
        "hejo.db", f"head_files/{ids[2]}", f"head_files/{ids[1]}"}
    calendar(1)
    server.tick()
    assert len(server.told) == 2 and len(set(server.told)) == 1
    assert server.told[0].startswith("헤드가 보관한 파일이 512MB를 넘어 오래된 것은 백업에 담기지 않아요")


@async_test
async def test_deleted_text_and_credentials_leave_no_trace(hermes_home, ssd, tmp_path):
    """지운 글, 지운 헤드 기억의 색인 조각, 알림 등록과 가계부 기기 값이 사본의 어디에도 없다. 원본은 그대로다."""
    async with make_env(hermes_home) as env:
        store, mem = env.runtime.store, env.runtime.head.mem
        project, topic = await new_topic(env)
        env.fake.script("mira", Delta("쌻뗗봵 답"), Complete())
        await send(env, topic, "쀍뛟쮋 비밀 이야기", ["mira"])
        await env.idle()
        await env.ok(await env.delete(f"/projects/{project}"))
        assert "쀍뛟쮋" in "".join(row["data"] for row in store.all("SELECT data FROM events"))
        kept = mem.add(kind="user_fact", line="남길 기억 바다거북").id
        gone = mem.add(kind="user_fact", line="퀑뷁쫡뽥 QZXWVK").id
        store.run("DELETE FROM head_memory WHERE id = ?", (gone,))
        store.run("INSERT INTO push_subscriptions(id, endpoint, p256dh, auth, key_id, kinds, created_at, seen_at) VALUES "
                  "('push_1', 'https://push.example.com/fake-endpoint', 'fake-p256dh', 'fake-auth', 'key', '[]', ?, ?)",
                  (store.now_ts(), store.now_ts()))
        for key in ("push_gate", "finance:devices"):
            store.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", (key, f"fake-value-of-{key}"))
        await env.runtime.head.external.data.tick()

        name, = [name for name in os.listdir(ssd.backups) if name.startswith("data-")]
        copy = unpacked((ssd.backups / name).read_bytes())["hejo.db"]
        words = ["쀍뛟쮋", "쌻뗗봵", "퀑뷁쫡", "뷁쫡뽥", "qzx", "zxw", "xwv", "wvk", "QZXWVK", "fake-endpoint", "fake-p256dh",
                 "fake-auth", "fake-value-of"]
        assert [word for word in words if word.encode() in copy] == []
        path = tmp_path / "copy.db"
        path.write_bytes(copy)
        with closing(sqlite3.connect(path)) as db:
            assert db.execute("SELECT COUNT(*) FROM events").fetchone() == (0,)
            found = db.execute("SELECT m.id FROM head_memory_fts f JOIN head_memory m ON m.seq = f.rowid "
                               "WHERE head_memory_fts MATCH '\"바다거북\"'").fetchall()
        assert found == [(kept,)]
        assert store.scalar("SELECT COUNT(*) FROM push_subscriptions") == 1
        assert store.scalar("SELECT COUNT(*) FROM events") > 0
        assert store.scalar("SELECT value FROM meta WHERE key = 'push_gate'") == "fake-value-of-push_gate"


@async_test
async def test_secret_topics_are_not_in_the_copy(hermes_home, ssd, tmp_path):
    """시크릿 대화의 글과 번호가 사본의 어디에도 없고 일반 대화는 그대로 있다. 원본은 바뀌지 않는다. 장부만 담아, 되살리면 Hermes의
    기록도 지워지게 한다. 표식은 JSON 안에서도 그대로 보이도록 영문으로 쓴다."""
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        project, _ = await new_topic(env, lead="mira")

        async def talk(mark: str, **body) -> str:
            env.fake.script("mira", ToolStart("t1", "web_search", f"{mark} search"), ToolEnd("t1", "web_search"),
                            Delta(f"{mark} answer"), Complete())
            started = await env.ok(await env.post(f"/projects/{project}/topics/start", {
                "text": f"{mark} question", "client_message_id": f"{mark}-start", **body}), 201)
            topic = started["topic"]["id"]
            await env.idle()
            await env.ok(await env.post(f"/topics/{topic}/messages", {"text": f"{mark} again", "client_message_id": f"{mark}-next"}), 201)
            await env.idle()
            await env.ok(await env.request("PATCH", f"/topics/{topic}", body={"title": f"{mark} title"}))
            # 시크릿 대화에는 생기지 않는 기억도, 있다면 색인까지 함께 빠져야 한다
            store.run("INSERT INTO head_memory(id, kind, topic_id, line, created_at, updated_at) VALUES (?, 'decision', ?, ?, ?, ?)",
                      (f"mem-{mark}", topic, f"{mark} memory", store.now_ts(), store.now_ts()))
            return topic

        plain, hidden = await talk("PLAINQZ"), await talk("HIDDENXW", secret=True)
        session = store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (hidden,))
        secret.remember(store, "mira", session)
        numbers = [hidden, *(row["id"] for table in ("messages", "deliveries", "topic_sessions")
                             for row in store.all(f"SELECT id FROM {table} WHERE topic_id = ?", (hidden,)))]
        before = list(store.conn.iterdump())
        assert len(numbers) == 1 + 4 + 2 + 1 and "HIDDENXW" in "".join(before)
        payload = env.runtime.head.external.data.snapshot(0)
        assert list(store.conn.iterdump()) == before

    files = unpacked(payload)
    everything_in = b"".join(files.values()).lower()
    # 글자 조각 색인은 소문자 세 글자씩 담는다
    assert [word for word in ("hiddenxw", "hid", "nxw", *numbers) if word.lower().encode() in everything_in] == []
    path = tmp_path / "copy.db"
    path.write_bytes(files["hejo.db"])
    with closing(sqlite3.connect(path)) as db:
        assert db.execute("SELECT id FROM topics WHERE title = 'PLAINQZ title'").fetchall() == [(plain,)]
        assert db.execute("SELECT text FROM messages WHERE topic_id = ? ORDER BY seq", (plain,)).fetchall() == [
            ("PLAINQZ question",), ("PLAINQZ answer",), ("PLAINQZ again",), ("mira의 답: PLAINQZ again",)]
        assert db.execute("SELECT m.id FROM head_memory_fts f JOIN head_memory m ON m.seq = f.rowid "
                          "WHERE head_memory_fts MATCH 'plainqz'").fetchall() == [("mem-PLAINQZ",)]
        assert db.execute("SELECT DISTINCT topic_id FROM topic_departures").fetchall() == [(plain,)]
        assert db.execute("SELECT profile, hermes_session_id, deleted_at FROM secret_sessions").fetchall() == [("mira", session, None)]
        assert db.execute("PRAGMA foreign_key_check").fetchall() == []


# -- 되살리기 ------------------------------------------------------------------------------------------------------
def restore(source: Path, folder: Path, password: str = "") -> subprocess.CompletedProcess:
    """터미널이 없는 새 세션에서 돌려 암호를 표준 입력으로 준다."""
    return subprocess.run([sys.executable, str(SCRIPT), "restore", str(source), str(folder)], input=password + "\n",
                          capture_output=True, text=True, timeout=60, start_new_session=True)


def locked(payload: bytes, password: str = PASSWORD) -> bytes:
    """앱의 `RecallArchive.seal`과 같은 모양."""
    header = b"HEJO-RECALL-1" + bytes(range(16))
    key = hashlib.pbkdf2_hmac("sha256", password.encode(), header[13:], 600_000)
    return header + bytes(12) + AESGCM(key).encrypt(bytes(12), payload, header)


def rows(db: sqlite3.Connection) -> dict[str, list]:
    """담지 않는 것, 되살릴 때 바뀌는 것, 다시 만드는 색인을 뺀 모든 표."""
    skip = {"events", "push_subscriptions", "daily_jobs", "sqlite_sequence"}
    names = [name for name, in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")
             if name not in skip and not name.startswith("head_memory_fts")]
    tables = {name: [tuple(row) for row in db.execute(f"SELECT * FROM {name} ORDER BY rowid")] for name in names}
    changed = {"db_epoch", "push_gate", "data_backup"}
    tables["meta"] = [row for row in tables["meta"] if row[0] not in changed]
    return tables


@async_test
async def test_restored_folder_has_the_same_data(hermes_home, ssd, tmp_path):
    folder = tmp_path / "new" / "hejo_app"
    folder.parent.mkdir()
    async with make_env(hermes_home) as env:
        store, mem = env.runtime.store, env.runtime.head.mem
        _, topic = await new_topic(env)
        env.fake.script("mira", Delta("남길 답"), Complete())
        await send(env, topic, "남길 글", ["mira"])
        await env.idle()
        mem.add(kind="decision", line="남길 기억", body="본문", topic_id=topic)
        kept = keep_file(store, tmp_path, "계약서.txt", "보관한 파일".encode())
        lost = keep_file(store, tmp_path, "사라진 파일.txt", b"lost")
        (store.path.parent / "head_files" / lost).unlink()
        with state_for(store) as state:
            state["accounts"] = [dict(id="acc", name="생활비")]
        now = datetime.now(timezone.utc).replace(microsecond=0)
        ago = {"today": timedelta(hours=3), "old": timedelta(days=5, hours=3), "ahead": -timedelta(hours=2)}
        for job, late in ago.items():
            store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, 'mira', ?, ?)",
                      (job, topic, job, format_ts(now - late)))
        await env.runtime.head.external.data.tick()
        name, = [name for name in os.listdir(ssd.backups) if name.startswith("data-")]
        done = await asyncio.to_thread(restore, ssd.backups / name, folder)
        assert done.returncode == 0, done.stderr
        assert "- 사라진 파일.txt" in done.stdout and "계약서.txt" not in done.stdout
        assert "finance/devices.db" in done.stdout and "attachments/" in done.stdout
        assert "같은 시점" in done.stdout

        store.run("DELETE FROM head_files WHERE id = ?", (lost,))
        expected = {"today": format_ts(now - ago["today"] + timedelta(days=1)),
                    "old": format_ts(now - ago["old"] + timedelta(days=6)), "ahead": format_ts(now - ago["ahead"])}
        with closing(sqlite3.connect(folder / "hejo.db")) as db:
            assert rows(db) == rows(store.conn)
            epoch = db.execute("SELECT value FROM meta WHERE key = 'db_epoch'").fetchone()[0]
            assert len(epoch) == 8 and epoch != store.epoch
            assert dict(db.execute("SELECT id, due FROM daily_jobs")) == expected
        with (closing(sqlite3.connect(folder / "finance" / "ledger.db")) as new,
              closing(sqlite3.connect(store.path.parent / "finance" / "ledger.db")) as old):
            assert new.execute("SELECT * FROM meta ORDER BY key").fetchall() == old.execute(
                "SELECT * FROM meta ORDER BY key").fetchall()
        assert (folder / "head_files" / kept).read_bytes() == "보관한 파일".encode()
    assert everything(folder) == {"hejo.db", "finance", "finance/ledger.db", "head_files", f"head_files/{kept}"}
    assert {stat.S_IMODE(path.stat().st_mode) for path in [folder, *folder.rglob("*")] if path.is_dir()} == {0o700}
    assert {stat.S_IMODE(path.stat().st_mode) for path in folder.rglob("*") if path.is_file()} == {0o600}
    with closing(Store(folder / "hejo.db", TestClock())) as opened:  # 되살린 DB를 서버가 연다
        assert opened.scalar("SELECT text FROM messages WHERE author_kind = 'user'") == "남길 글"
        assert Book(opened).reconcile() == []
        assert {r["id"]: r["due"] for r in opened.all("SELECT id, due FROM daily_jobs")} == expected


def bundle(**files: bytes) -> bytes:
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:gz") as tar:
        for name, data in files.items():
            info = tarfile.TarInfo(name.replace("__", "."))
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    return hashlib.sha256(out.getvalue()).digest() + out.getvalue()


@pytest.mark.parametrize("legacy_table", [False, True])
def test_restore_without_current_daily_jobs_still_settles_epoch_and_missing_files(store, tmp_path, legacy_table):
    previous = store.scalar("SELECT value FROM meta WHERE key = 'db_epoch'")
    lost = keep_file(store, tmp_path, "사라진 파일.txt", b"lost")
    (store.path.parent / "head_files" / lost).unlink()
    store.run("DROP TABLE IF EXISTS daily_jobs")
    if legacy_table:
        store.run("CREATE TABLE daily_jobs (id TEXT PRIMARY KEY, due TEXT NOT NULL)")
        store.run("INSERT INTO daily_jobs VALUES ('old', '2000-01-01T03:00:00Z')")
    before = datetime.now(timezone.utc)
    source, folder = tmp_path / "backup", tmp_path / "new"
    source.write_bytes(started(store).data.snapshot(0))
    done = restore(source, folder)
    assert done.returncode == 0, done.stderr
    assert "- 사라진 파일.txt" in done.stdout
    with closing(sqlite3.connect(folder / "hejo.db")) as db:
        epoch, = db.execute("SELECT value FROM meta WHERE key = 'db_epoch'").fetchone()
        assert epoch and epoch != previous
        assert db.execute("SELECT id FROM head_files").fetchall() == []
        if legacy_table:
            due, = db.execute("SELECT due FROM daily_jobs WHERE id = 'old'").fetchone()
            assert due.endswith("T03:00:00Z")
            assert format_ts(before) < due <= format_ts(datetime.now(timezone.utc) + timedelta(days=1))
        else:
            assert db.execute("SELECT name FROM sqlite_master WHERE name = 'daily_jobs'").fetchall() == []


def test_restore_does_not_ignore_broken_daily_jobs(store, tmp_path):
    store.run("ALTER TABLE daily_jobs RENAME COLUMN due TO invalid_due")
    source, folder = tmp_path / "backup", tmp_path / "new"
    source.write_bytes(started(store).data.snapshot(0))
    done = restore(source, folder)
    assert done.returncode == 1 and "되살리지 못했어요" in done.stderr
    assert not folder.exists()


def signal_row(store, key, state, due, draft, *, signal="finance"):
    now = store.now_ts()
    kind = "finance" if signal == "finance" else "general"
    store.run("INSERT OR IGNORE INTO projects(id, name, kind, created_at, updated_at) VALUES ('p', '예시', ?, ?, ?)", (kind, now, now))
    store.run("INSERT OR IGNORE INTO topics(id, project_id, flight_no, title, created_at, updated_at) "
              "VALUES ('t', 'p', 1, '대화', ?, ?)", (now, now))
    artifact_id = key if signal == "artifact" else None
    if artifact_id:
        store.run("INSERT INTO artifacts(id, topic_id, profile, slug, kind, title, created_at, updated_at, updated_ord) "
                  "VALUES (?, 't', 'mira', 'doc', 'document', '문서', ?, ?, 1)", (artifact_id, now, now))
    book = Book(store)
    book.begin(key, profile="mira", owner="head", name="예시", draft=draft, topic_id="t",
               signal=signal, due=due, artifact_id=artifact_id)
    if state != "making":
        book.created(key, key)
    if state == "ready":
        book.ready(key)
    return book.by_key(key)


@async_test
async def test_restore_keeps_original_schedule_but_marks_the_cutoff_for_the_server(store, tmp_path):
    original = signal_row(store, "a", "ready", "2000-01-01T03:00:00Z", {"schedule": "every 2h", "signal_prompt": "원문"})
    Book(store).put("mira", "other", {"name": "보통 예약"})
    source, folder = tmp_path / "backup", tmp_path / "new" / "hejo_app"
    folder.parent.mkdir()
    source.write_bytes(started(store).data.snapshot(0))
    before = format_ts(datetime.now(timezone.utc))
    done = await asyncio.to_thread(restore, source, folder)
    assert done.returncode == 0, done.stderr
    with closing(sqlite3.connect(folder / "hejo.db")) as db:
        assert db.execute("SELECT draft FROM schedule_jobs WHERE signal IS NULL").fetchone() == (None,)
        due, raw = db.execute("SELECT due, draft FROM schedule_jobs WHERE signal = 'finance'").fetchone()
        draft = json.loads(raw)
        cutoff = draft.pop("restored_at")
        assert before <= cutoff <= format_ts(datetime.now(timezone.utc))
        assert due == "2000-01-01T03:00:00Z" and draft == original.draft
    async with make_env(folder.parent, clock=TestClock(cutoff)) as restored:
        row = restored.runtime.service.schedules.book.by_key("a")
        assert row.due == format_ts(parse_ts(cutoff) + timedelta(hours=2))
        assert row.draft == dict(original.draft, consumed_at=cutoff)


@pytest.mark.parametrize("bad_draft", ["broken", "null", "[]", None])
def test_restore_does_not_ignore_broken_signals(store, tmp_path, bad_draft):
    signal_row(store, "a", "ready", "2000-01-01T03:00:00Z", {"schedule": "every 2h"})
    store.run("UPDATE schedule_jobs SET draft = ? WHERE key = 'a'", (bad_draft,))
    source, folder = tmp_path / "backup", tmp_path / "new"
    source.write_bytes(started(store).data.snapshot(0))
    done = restore(source, folder)
    assert done.returncode == 1 and "되살리지 못했어요" in done.stderr
    assert not folder.exists()


def test_first_boot_skips_only_signal_slots_through_restore_time(store):
    # 기동 시각이 복원보다 늦어도 그 사이에 도래한 차례는 평소처럼 처리해야 한다.
    restored = "2026-01-01T00:00:00Z"
    future = "2026-01-01T00:00:01Z"
    past = "2025-12-31T00:00:00Z"
    rows = [("once", "ready", restored, restored), ("making", "making", past, past),
            ("later", "ready", future, future), ("repeat", "created", past, "every 3h"),
            ("done", "ready", None, past)]
    for key, state, due, schedule in rows:
        signal_row(store, key, state, due, dict(schedule=schedule, timezone="Asia/Seoul", first=due))
    book = Book(store)
    book.patch("once", supplement=restored)
    for key, *_ in rows:
        recover(book, key)
    assert book.by_key("once").due == restored and book.by_key("repeat").due == past
    spec = spec_from_file_location("hejo_data", SCRIPT)
    script = module_from_spec(spec)
    spec.loader.exec_module(script)
    with patch.object(script, "datetime", wraps=datetime) as clock:
        clock.now.return_value = store.clock.now()
        script.settle(store.path.parent)
    store.clock.advance(24 * 3600)
    for key, *_ in rows:
        recover(book, key)
    for key in ("once", "making", "repeat"):
        row = book.by_key(key)
        assert row.draft["consumed_at"] == restored
        assert "restored_at" not in row.draft and "tell" not in row.draft
        assert row.due == row.draft["first"] == ("2026-01-01T03:00:00Z" if key == "repeat" else None)
    assert book.by_key("making").draft["hold"] is True
    assert "supplement" not in book.by_key("once").draft
    assert book.by_key("later").due == future and "consumed_at" not in book.by_key("later").draft
    assert book.by_key("done").due is None
    before = [book.by_key(key) for key, *_ in rows]
    store.clock.advance(24 * 3600)
    assert book.reconcile() == []
    assert [book.by_key(key) for key, *_ in rows] == before


def test_restored_cron_waits_for_clock_and_uses_restore_time_on_retry(store, monkeypatch):
    cutoff = "2026-01-01T23:00:00Z"
    draft = dict(schedule="0 8 * * 1-5", timezone="Asia/Seoul", restored_at=cutoff)
    original = signal_row(store, "a", "ready", "2025-12-31T23:00:00Z", draft, signal="artifact")
    book = Book(store)
    with monkeypatch.context() as missing:
        missing.setitem(sys.modules, "croniter", None)
        recover(book, "a")
        assert book.by_key("a") == original and book.signals() == []
    if find_spec("croniter") is None:
        def iterator(expression, wall):
            assert (expression, wall) == ("0 8 * * 1-5", datetime(2026, 1, 2, 8))
            return SimpleNamespace(get_next=lambda kind: kind(2026, 1, 5, 8))

        monkeypatch.setitem(sys.modules, "croniter", SimpleNamespace(croniter=iterator))
    store.clock.advance(5 * 86400)
    recover(book, "a")
    row = book.by_key("a")
    assert row.due == "2026-01-04T23:00:00Z"
    assert row.draft["consumed_at"] == cutoff and "restored_at" not in row.draft
    assert book.signals() == [row]


@pytest.mark.parametrize("case, says", [
    ("wrong password", "암호가 틀렸거나"), ("cut", "손상된 파일"), ("changed", "손상된 파일"), ("cut and locked", "암호가 틀렸거나"),
    ("header only", "암호가 틀렸거나"), ("conversations", "HEJO 자료 백업이 아니거나"),
    ("conversations locked", "HEJO 자료 백업이 아니거나"), ("broken database", "되살리지 못했어요"), ("empty bundle", "되살리지 못했어요"),
])
def test_refused_files_leave_no_folder(store, tmp_path, case, says):
    payload = started(store).data.snapshot(0)
    chats = RecallStore(tmp_path / "recall", lambda: True)
    chats.configure(0, "app", "claude_app", "local", False, True)
    chats.ingest(1, "app", "local", [dict(id="a", conversation="chat", branch="main", role="user", at="2026-01-01T00:00:00Z",
                                          modified="2026-01-01T00:00:00Z", text="외부 대화")], "2026-01-01T00:00:00Z")
    conversations = chats.snapshot(1)
    source = tmp_path / "source"
    source.write_bytes({
        "wrong password": lambda: locked(payload), "cut": lambda: payload[:-1],
        "changed": lambda: payload[:-9] + bytes([payload[-9] ^ 1]) + payload[-8:],
        "cut and locked": lambda: locked(payload)[:-1], "header only": lambda: locked(payload)[:20],
        "conversations": lambda: conversations, "conversations locked": lambda: locked(conversations),
        "broken database": lambda: bundle(hejo__db=b"broken" * 1000), "empty bundle": lambda: bundle(),
    }[case]())
    done = restore(source, tmp_path / "new", "wrong passphrase" if case == "wrong password" else PASSWORD)
    assert (done.returncode, done.stdout) == (1, "") and says in done.stderr
    assert "Traceback" not in done.stderr and not (tmp_path / "new").exists()


def test_existing_folder_is_left_alone(store, tmp_path):
    source, folder = tmp_path / "source", tmp_path / "old"
    source.write_bytes(started(store).data.snapshot(0))
    folder.mkdir()
    (folder / "hejo.db").write_bytes(b"mine")
    done = restore(source, folder)
    assert done.returncode == 1 and "이미 있는 폴더" in done.stderr
    assert everything(folder) == {"hejo.db"} and (folder / "hejo.db").read_bytes() == b"mine"


def test_script_opens_the_file_locked_by_the_app(tmp_path):
    folder = tmp_path / "new"
    done = restore(SAMPLE, folder, PASSWORD)
    assert done.returncode == 0, done.stderr
    with closing(sqlite3.connect(folder / "hejo.db")) as db:
        assert db.execute("SELECT text FROM messages ORDER BY seq").fetchall() == [("예시 질문",), ("예시 답",)]
        (file_id, name), = db.execute("SELECT id, name FROM head_files").fetchall()
    assert name == "sample.txt" and (folder / "head_files" / file_id).read_bytes() == "예시 파일".encode()
    with closing(sqlite3.connect(folder / "finance" / "ledger.db")) as db:
        assert "예시 계좌" in db.execute("SELECT value FROM meta WHERE key = 'accounts'").fetchone()[0]
