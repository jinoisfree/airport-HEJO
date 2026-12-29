"""HEJO 자료(대화·헤드 기억·가계부 원장·헤드 파일)의 하루 한 벌 사본(계약 10절 **HEJO 자료 백업**).

서버의 원본은 읽기만 하고, 담지 않을 값은 메모리 사본에서만 지운다. 볼륨 확인, 쓴 뒤 다시 읽기, 7일 정리는 외부 대화와 같은
`RecallBackup`이 하고 여기는 담을 것, 되지 않는 까닭, 알림만 맡는다. 되살리기는 `scripts/hermes/hejo-data.py`가 한다.
"""

from __future__ import annotations

import asyncio
import errno
import hashlib
import io
import logging
import os
import sqlite3
import stat
import tarfile
import time
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
from datetime import date, timedelta
from pathlib import Path
from typing import BinaryIO

from .constants import HEAD_FILES_DIR
from .head.memory_store import MemoryStore
from .head.recall_backup import RecallBackup

log = logging.getLogger("hejo_app")

_FILES_MAX_BYTES = 512 * 1024 * 1024  # 헤드 파일은 새것부터 여기까지만 담는다
_TWO_DAYS = timedelta(days=2)
# 이 서버에서만 쓰는 인증값, 지운 대화의 글이 남아 있을 수 있는 이벤트 기록, 시크릿 대화(글을 담은 시작 멱등 기록까지).
# 시크릿 세션의 장부는 담는다. 되살리면 주인 주제가 없으므로 Hermes에 남은 기록도 지워진다.
_LEFT_OUT = (
    "DELETE FROM push_subscriptions",
    "DELETE FROM meta WHERE key IN ('push_gate', 'finance:devices')",
    "DELETE FROM events",
    "PRAGMA foreign_keys = ON",  # 주제의 글, 전달, 세션이 함께 지워진다
    "DELETE FROM topic_departures WHERE topic_id IN (SELECT id FROM topics WHERE secret = 1)",  # 주제를 가리키는 외래 키가 없다
    "DELETE FROM topics WHERE secret = 1",
    "DELETE FROM meta WHERE key LIKE 'topic_start:%'",
)


@contextmanager
def _copied(path: Path) -> Iterator[sqlite3.Connection]:
    """원본을 읽기 전용으로 열어 통째로 옮긴 메모리 사본. 원본은 옮기자마자 닫아 대화를 막지 않는다."""
    with closing(sqlite3.connect(":memory:", isolation_level=None)) as db:
        db.execute("PRAGMA temp_store = MEMORY")  # VACUUM이 대화를 임시 파일에 쓰지 않게 한다
        with closing(sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True)) as source:
            source.backup(db)
        yield db


def _packed(db: sqlite3.Connection) -> bytes:
    """지운 글의 흔적까지 없앤 뒤 확인한 DB 파일 하나."""
    if db.execute("SELECT 1 FROM sqlite_master WHERE name = 'head_memory_fts'").fetchone():
        # 색인은 지운 기억의 글자 조각을 한동안 들고 있다. 먼저 다시 만들어야 VACUUM이 그 자리까지 비운다.
        db.execute("INSERT INTO head_memory_fts(head_memory_fts) VALUES ('rebuild')")
    db.execute("VACUUM")
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise sqlite3.DatabaseError("integrity_check")
    return db.serialize()


class DataBackup:
    """`guard`는 등록한 볼륨의 확인 함수이고 백업을 켜지 않은 서버에서는 None이다."""

    def __init__(self, mem: MemoryStore, root: Path, guard: Callable[[], bool] | None):
        self.root = root  # 볼륨의 `recall` 폴더
        self.trouble: str | None = None  # 지금 백업하지 못하는 까닭 한 문장. 다시 켜면 첫 `tick`이 다시 적는다
        self.tell: Callable[[str], object] = lambda text: None  # 관제실에 글을 남기는 쪽. 같은 글은 그쪽이 한 번만 남긴다
        self._mem = mem
        self._store = mem.store
        self._on = guard is not None
        self._guard = guard or (lambda: False)
        self._backups = RecallBackup(root, self, self._guard, kinds=("data",), manifest="data.json")

    # -- 담기 (`RecallBackup`이 부른다) ---------------------------------------------------------------------
    def snapshot(self, revision: int) -> bytes:
        """묶음 하나: 뒤 내용의 SHA-256 32바이트와 tar.gz. 만든 시각이 들어 있어 내용이 그대로여도 날마다 다른 묶음이다."""
        out = io.BytesIO(bytes(32))
        out.seek(32)
        with tarfile.open(fileobj=out, mode="w:gz") as tar:
            now = int(time.time())

            def put(name: str, size: int, stream: BinaryIO) -> None:
                info = tarfile.TarInfo(name)
                info.size, info.mode, info.mtime = size, 0o600, now
                tar.addfile(info, stream)

            with _copied(self._store.path) as db:
                for statement in _LEFT_OUT:
                    db.execute(statement)
                files = db.execute("SELECT id, size FROM head_files ORDER BY seq DESC").fetchall()
                data = _packed(db)
            put("hejo.db", len(data), io.BytesIO(data))
            home = self._store.path.parent
            ledger = home / "finance" / "ledger.db"
            if ledger.exists():
                with _copied(ledger) as db:
                    data = _packed(db)
                put("finance/ledger.db", len(data), io.BytesIO(data))
            room = _FILES_MAX_BYTES
            for file_id, size in files:
                try:
                    fd = os.open(home / HEAD_FILES_DIR / file_id, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                except OSError:
                    continue
                with open(fd, "rb") as stream:
                    info = os.fstat(fd)
                    if not stat.S_ISREG(info.st_mode) or info.st_size != size:
                        continue
                    room -= size
                    if room < 0:
                        break
                    put(f"{HEAD_FILES_DIR}/{file_id}", size, stream)
        digest = hashlib.sha256(out.getbuffer()[32:]).digest()
        out.seek(0)
        out.write(digest)
        return out.getvalue()

    @staticmethod
    def verify_snapshot(payload: bytes) -> bool:
        return hashlib.sha256(memoryview(payload)[32:]).digest() == payload[:32]

    # -- 주기와 알림 ----------------------------------------------------------------------------------------
    def _good_day(self) -> date | None:
        """이날까지는 괜찮았다(한 번도 되지 않았으면 처음 시도한 날). 백업을 켠 적이 없으면 None."""
        value = self._store.scalar("SELECT value FROM meta WHERE key = 'data_backup'")
        return date.fromisoformat(value) if value else None

    def _cloud_day(self) -> date | None:
        """맥 앱이 iCloud에서 다시 받아 확인할 때마다 시각만 고치는 빈 파일. iCloud를 켜지 않았으면 없다."""
        try:
            return date.fromtimestamp((self.root / "backups" / "icloud").lstat().st_mtime)
        except FileNotFoundError:
            return None

    def _ensure(self, today: date) -> str | None:
        """오늘 사본과 그 업로드 지시가 없으면 만든다. 되지 않으면 까닭을 돌려준다."""
        try:
            if self._backups.advertised() != f"data-{today}.bin":
                self._backups.create(0)
        except Exception as exc:  # noqa: BLE001 - 무엇이 잘못돼도 까닭을 적고 다음 주기에 다시 한다
            log.warning("HEJO 자료 백업을 만들지 못했습니다: %s", type(exc).__name__)
            if not self._guard():
                return "전용 SSD를 쓸 수 없어요. 연결과 준비 상태를 확인해 주세요"
            if isinstance(exc, OSError) and exc.errno == errno.ENOSPC:
                return "SSD에 남은 공간이 없어요"
            return "백업을 만들지 못했어요"
        return None

    async def tick(self) -> None:
        """한 시간마다 돈다(`RecallSync`). 디스크 일만 작업 스레드로 보내고 알림은 이벤트 루프에서 남긴다."""
        good = self._good_day()
        if not self._on and good is None:
            return
        today = date.today()
        self.trouble = await asyncio.to_thread(self._ensure, today)
        if self.trouble is None or good is None:
            good = today
            self._store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('data_backup', ?)", (str(today),))
        # 같은 고장이면 글이 날마다 같아야 한 번만 남는다. 그래서 바뀌는 값(오늘, 까닭)은 글에 넣지 않는다.
        if today - good >= _TWO_DAYS:
            self.tell(f"HEJO 자료 백업이 {good} 뒤로 되지 않았어요. 설정의 '승인한 대화 기억'에서 까닭을 확인해 주세요.")
        if self.trouble is not None:
            return
        cloud = await asyncio.to_thread(self._cloud_day)
        if cloud is not None and today - cloud > _TWO_DAYS:
            self.tell(f"iCloud 백업이 {cloud} 뒤로 멈췄어요. 서버 맥에서 HEJO 앱이 켜져 있는지와 iCloud에 남은 공간을 확인해 주세요.")
        if self._mem.file_totals()[1] > _FILES_MAX_BYTES:
            self.tell("헤드가 보관한 파일이 512MB를 넘어 오래된 것은 백업에 담기지 않아요. 필요 없는 파일은 헤드에게 지워 달라고 해 주세요.")

    def status(self) -> dict[str, str | None] | None:
        """기억 상태 응답의 `data_backup`(계약 6절). 백업을 켠 적이 없으면 None."""
        if not self._on and self._good_day() is None:
            return None
        day = cloud = None
        try:
            if names := self._backups.names():
                day = names[0].removeprefix("data-").removesuffix(".bin")
            cloud = self._cloud_day()
        except OSError:
            pass  # 볼륨을 읽지 못하는 까닭은 `trouble`이 말한다
        return {"day": day, "cloud": str(cloud) if cloud else None, "trouble": self.trouble}
