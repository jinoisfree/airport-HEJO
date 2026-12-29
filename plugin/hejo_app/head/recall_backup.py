"""등록 SSD의 복구본 폴더. 외부 대화와 HEJO 자료(`data_backup.py`)가 이름만 다른 파일로 함께 쓴다.

서명과 복원 시점의 권한 판정은 RecallStore가 소유한다."""

import hashlib
import json
import os
import re
import stat
from collections.abc import Callable, Iterator
from contextlib import ExitStack, contextmanager
from datetime import date, timedelta
from pathlib import Path
from uuid import uuid4

from .memory_store import RecallStore


_NAME = re.compile(r"(?:(?:auto|data)-[0-9-]{10}|manual-[0-9-]{10}-[a-f0-9]{32})\.bin")
_DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
_RETENTION = timedelta(days=7)


def _private(info: os.stat_result) -> bool:
    return info.st_uid == os.getuid() and not info.st_mode & 0o077


def _regular(info: os.stat_result) -> bool:
    return _private(info) and stat.S_ISREG(info.st_mode) and info.st_nlink == 1


def _entries(folder: int, kinds: tuple[str, ...]) -> dict[str, date]:
    entries = {}
    for name in os.listdir(folder):
        if not _NAME.fullmatch(name) or name.split("-", 1)[0] not in kinds:
            continue
        try:
            day = date.fromisoformat(name.split("-", 1)[1][:10])
            info = os.stat(name, dir_fd=folder, follow_symlinks=False)
        except (ValueError, FileNotFoundError):
            continue
        if _regular(info):
            entries[name] = day
    return entries


def _read(folder: int, name: str) -> bytes:
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    with os.fdopen(fd, "rb") as stream:
        if not _regular(os.fstat(fd)):
            raise OSError
        return stream.read()


class RecallBackup:
    """한 자료의 사본만 다룬다. `store`는 담을 바이트를 주고 확인하는 쪽(`root`·`snapshot`·`verify_snapshot`), `kinds`는 그 자료의
    파일 앞 이름(첫째가 하루 한 벌의 자동본), `manifest`는 업로드 지시 파일이다."""

    def __init__(self, root: Path, store: RecallStore, guard: Callable[[], bool],
                 kinds: tuple[str, ...] = ("auto", "manual"), manifest: str = "current.json"):
        self._root = root
        self._store = store
        self._guard = guard
        self._kinds = kinds
        self._manifest = manifest

    def _check(self) -> None:
        if not self._guard() or not self._root.is_absolute() or self._root != self._store.root:
            raise OSError

    @contextmanager
    def _directory(self, *, create: bool = False) -> Iterator[int]:
        # 볼륨 경로가 바뀌어도 열린 폴더 밖에는 파일을 만들지 않는다.
        self._check()
        if create:
            self._root.mkdir(mode=0o700, exist_ok=True)  # 외부 대화를 승인한 적이 없으면 아직 없다
        with ExitStack() as stack:
            root = os.open(self._root, _DIRECTORY)
            stack.callback(os.close, root)
            if not _private(os.fstat(root)):
                raise OSError
            self._check()
            if create:
                try:
                    os.mkdir("backups", mode=0o700, dir_fd=root)
                except FileExistsError:
                    pass
            folder = os.open("backups", _DIRECTORY, dir_fd=root)
            stack.callback(os.close, folder)
            info = os.fstat(folder)
            if not _private(info) or info.st_dev != os.fstat(root).st_dev:
                raise OSError
            yield folder

    def names(self) -> list[str]:
        try:
            with self._directory() as folder:
                entries = _entries(folder, self._kinds)
                return sorted(entries, key=lambda n: (entries[n], n), reverse=True)
        except FileNotFoundError:
            return []

    def advertised(self) -> str | None:
        """업로드 지시가 가리키는, 지금 있는 사본."""
        try:
            with self._directory() as folder:
                name = json.loads(_read(folder, self._manifest))["name"]
                return name if name in _entries(folder, self._kinds) else None
        except (FileNotFoundError, ValueError):
            return None

    def _publish(self, folder: int, name: str, payload: bytes) -> None:
        # 한 자료는 한 번에 하나만 쓴다. 이름이 늘 같아야 쓰다 꺼져 남은 파일을 다음 번에 치운다(지운 대화가 들어 있을 수 있다).
        temp = f".{self._kinds[0]}.tmp"
        self._check()
        try:
            os.unlink(temp, dir_fd=folder)
        except FileNotFoundError:
            pass
        fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(payload)
                stream.flush()
                os.fsync(fd)
            if _read(folder, temp) != payload:
                raise OSError
            self._check()
            os.replace(temp, name, src_dir_fd=folder, dst_dir_fd=folder)
        except BaseException:
            os.unlink(temp, dir_fd=folder)
            raise
        os.fsync(folder)

    def invalidate(self) -> None:
        """철회나 수정에 앞서 기기가 읽을 수 있는 업로드 지시부터 지운다."""
        try:
            with self._directory() as folder:
                os.unlink(self._manifest, dir_fd=folder)
                os.fsync(folder)
        except FileNotFoundError:
            pass

    def _advertise(self, folder: int, name: str, payload: bytes) -> None:
        manifest = {"name": name, "sha256": hashlib.sha256(payload).hexdigest()}
        self._publish(folder, self._manifest, json.dumps(manifest).encode())

    def create(self, revision: int, manual: bool = False) -> str:
        self._check()
        payload = self._store.snapshot(revision)
        if payload[32:] == b"[]":  # v1 서명 뒤에 승인한 원문 행이 하나도 없다.
            raise ValueError
        today = date.today()
        with self._directory(create=True) as folder:
            if manual:
                name = f"manual-{today}-{uuid4().hex}.bin"
                self._publish(folder, name, payload)
                return name
            name = f"{self._kinds[0]}-{today}.bin"
            automatic = _entries(folder, self._kinds[:1])
            if name in os.listdir(folder) and name not in automatic:
                raise OSError
            reuse = False
            if automatic:
                latest = max(automatic)
                previous = _read(folder, latest)
                if automatic[latest] > today:
                    raise OSError
                if previous == payload and today - automatic[latest] < _RETENTION:
                    name = latest
                    reuse = True
                if latest == name and not self._store.verify_snapshot(previous):
                    raise OSError
            if not reuse:
                self._publish(folder, name, payload)
            self._advertise(folder, name, payload)
            for old, day in automatic.items():
                if today - day >= _RETENTION and self._store.verify_snapshot(_read(folder, old)):
                    self._check()
                    os.unlink(old, dir_fd=folder)
            return name

    def restore(self, revision: int, name: str) -> None:
        with self._directory() as folder:
            if name not in _entries(folder, self._kinds):
                raise ValueError
            payload = _read(folder, name)
        self._check()
        self._store.restore(revision, payload)
