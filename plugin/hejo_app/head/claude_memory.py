"""Claude 소유 폴더의 유일한 읽기 경계. 읽기 실패는 폴더 상태 또는 개별 파일 누락으로만 나타낸다."""

from __future__ import annotations

import hashlib
import os
import stat
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock

from ..clock import Clock, format_ts
from ..constants import (
    HEAD_CLAUDE_FILE_MAX_BYTES, HEAD_CLAUDE_MAX_FILES, HEAD_CLAUDE_PATH_MAX_CHARS, HEAD_CLAUDE_SCAN_SECONDS,
    HEAD_LINE_MAX_CHARS,
)
from .screen import mask
from .search import tokenize
from .types import ClaudeFolder, ClaudeMemory, MemoryStoreP

_READ_ERRORS = (OSError, ValueError, OverflowError, RuntimeError)
_PREFIX = "cm_"


def is_claude_id(value: str) -> bool:
    return value.startswith(_PREFIX)


def _hash(path: str) -> str:
    return hashlib.sha256(path.encode()).hexdigest()[:12]


def _label(path: Path) -> str:
    return path.parent.name if path.parent.parent.name == "projects" else path.name


def _parse(path: Path, text: str, mtime: float) -> ClaudeMemory:
    fields = {}
    lines = text.splitlines(keepends=True)
    if lines and lines[0].rstrip("\r\n") == "---":
        end = next((i for i, line in enumerate(lines[1:], 1) if line.rstrip("\r\n") == "---"), None)
        if end is not None:
            metadata = False
            for line in lines[1:end]:
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                key, sep, value = line.strip().partition(":")
                indented = line[0].isspace()
                if not indented:
                    metadata = line.strip() == "metadata:"
                if sep and ((not indented and key in ("name", "description"))
                            or (metadata and indented and key in ("type", "modified"))):
                    value = value.strip()
                    if len(value) >= 2 and value[0] in "'\"" and value[0] == value[-1]:
                        value = value[1:-1]
                    fields[key] = value
            text = "".join(lines[end + 1:])
    body = mask(text.strip())
    description = fields.get("description") or next((s.strip() for s in body.splitlines() if s.strip()), "")
    kind = fields.get("type")
    try:
        dt = datetime.fromisoformat(fields.get("modified", ""))
        modified = format_ts(dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc))
    except (ValueError, OverflowError):
        modified = format_ts(datetime.fromtimestamp(mtime, timezone.utc))
    return ClaudeMemory(_PREFIX + _hash(str(path)), "cf_" + _hash(str(path.parent)),
                        mask(fields.get("name") or path.stem), mask(description)[:HEAD_LINE_MAX_CHARS],
                        kind if kind in ("user", "feedback", "project", "reference") else "other", body, modified)


@dataclass(frozen=True)
class _File:
    name: str
    mtime_ns: int
    size: int
    item: ClaudeMemory


@dataclass(frozen=True)
class _Scan:
    at: datetime
    state: str
    files: dict[str, _File]


class ClaudeMemoryReader:
    def __init__(self, mem: MemoryStoreP, clock: Clock, home: Path):
        self.mem, self.clock, self.home = mem, clock, home.resolve()
        self._home_identity = self.home.stat() if self.home.exists() else None
        self._cache: dict[Path, _Scan] = {}
        self._counts: dict[Path, tuple[datetime, str, int]] = {}
        self._lock = RLock()
        self._revision = -1

    def clear(self) -> None:
        with self._lock:
            self._cache.clear()
            self._counts.clear()

    def normalize(self, path: str) -> str | None:
        if not isinstance(path, str) or len(path) > HEAD_CLAUDE_PATH_MAX_CHARS or not os.path.isabs(path):
            return None
        try:
            p = Path(path).resolve(strict=True)
            if len(str(p)) > HEAD_CLAUDE_PATH_MAX_CHARS or p.is_relative_to(self.home) or not p.is_dir():
                return None
            if self._home_identity and any(os.path.samestat(self._home_identity, part.stat()) for part in (p, *p.parents)):
                return None
            str(p).encode()
            return str(p)
        except _READ_ERRORS:
            return None

    @contextmanager
    def _directory(self, path: Path):
        # 정규화해 저장한 절대 경로를 구성 요소마다 고정해, 이후 조상 폴더를 링크로 바꿔도 따라가지 않는다.
        if not path.is_absolute() or ".." in path.parts or path.is_relative_to(self.home):
            raise PermissionError
        flags = os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW
        fd = os.open(path.anchor, flags)
        try:
            for part in path.parts[1:]:
                child = os.open(part, flags, dir_fd=fd)
                os.close(fd)
                fd = child
                if self._home_identity and os.path.samestat(self._home_identity, os.fstat(fd)):
                    raise PermissionError
            yield fd
        finally:
            os.close(fd)

    @staticmethod
    def _file(fd: int, path: Path, old: _File | None = None) -> _File | None:
        try:
            raw = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
            with os.fdopen(raw, "rb") as stream:
                info = os.fstat(raw)
                if not stat.S_ISREG(info.st_mode) or info.st_size > HEAD_CLAUDE_FILE_MAX_BYTES:
                    return None
                if old and (info.st_mtime_ns, info.st_size) == (old.mtime_ns, old.size):
                    return old
                data = stream.read(HEAD_CLAUDE_FILE_MAX_BYTES + 1)
                if len(data) != info.st_size:
                    return None
                return _File(path.name, info.st_mtime_ns, info.st_size,
                             _parse(path, data.decode("utf-8"), info.st_mtime))
        except _READ_ERRORS:
            return None

    @staticmethod
    def _names(fd: int) -> list[tuple[int, str]]:
        names = []
        for name in os.listdir(fd):
            if not name.endswith(".md") or name == "MEMORY.md":
                continue
            try:
                name.encode()
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISREG(info.st_mode) and info.st_size <= HEAD_CLAUDE_FILE_MAX_BYTES:
                    names.append((-info.st_mtime_ns, name))
            except _READ_ERRORS:
                continue
        return names

    def _count(self, path: Path) -> tuple[str, int]:
        """후보와 끈 폴더는 파일 이름·크기까지만 확인한다."""
        now = self.clock.now()
        with self._lock:
            cached = self._counts.get(path)
            if cached and 0 <= (now - cached[0]).total_seconds() < HEAD_CLAUDE_SCAN_SECONDS:
                return cached[1:]
            try:
                with self._directory(path) as fd:
                    result = "ok", min(len(self._names(fd)), HEAD_CLAUDE_MAX_FILES)
            except FileNotFoundError:
                result = "missing", 0
            except _READ_ERRORS:
                result = "unreadable", 0
            while self._counts:
                first = next(iter(self._counts))
                if 0 <= (now - self._counts[first][0]).total_seconds() < HEAD_CLAUDE_SCAN_SECONDS:
                    break
                self._counts.pop(first)
            self._counts[path] = (now, *result)
            return result

    def _scan(self, path: Path) -> _Scan:
        now = self.clock.now()
        previous = self._cache.get(path)
        if previous and 0 <= (now - previous.at).total_seconds() < HEAD_CLAUDE_SCAN_SECONDS:
            return previous
        files = {}
        try:
            with self._directory(path) as fd:
                for _, name in sorted(self._names(fd)):
                    entry = self._file(fd, path / name, previous.files.get(name) if previous else None)
                    if entry:
                        files[name] = entry
                        if len(files) == HEAD_CLAUDE_MAX_FILES:
                            break
            result = _Scan(now, "ok", files)
        except FileNotFoundError:
            result = _Scan(now, "missing", {})
        except _READ_ERRORS:
            result = _Scan(now, "unreadable", {})
        self._cache[path] = result
        return result

    def _scans(self):
        settings = self.mem.claude_settings()
        with self._lock:
            if self._revision != settings["revision"]:
                self.clear()
                self._revision = settings["revision"]
            return {Path(f["path"]): self._scan(Path(f["path"])) for f in settings["folders"] if f["enabled"]}

    def folders(self) -> list[ClaudeFolder]:
        scans = self._scans()
        result = []
        for f in self.mem.claude_settings()["folders"]:
            p = Path(f["path"])
            scan = scans.get(p)
            state, count = (scan.state, len(scan.files)) if scan else self._count(p)
            result.append(ClaudeFolder("cf_" + _hash(str(p)), str(p), _label(p), f["enabled"], state, count))
        return result

    def _files(self):
        for path, scan in self._scans().items():
            for entry in scan.files.values():
                yield path, entry

    @staticmethod
    def _ordered(items):
        return sorted(sorted(items, key=lambda i: i.id), key=lambda i: i.modified_at, reverse=True)

    def items(self, folder_id: str | None = None) -> list[ClaudeMemory]:
        return self._ordered(e.item for _, e in self._files() if not folder_id or e.item.folder_id == folder_id)

    def get(self, memory_id: str, *, fresh: bool = False) -> ClaudeMemory | None:
        for path, entry in self._files():
            if entry.item.id != memory_id:
                continue
            if not fresh:
                return entry.item
            # 위임 전달은 목록 캐시가 남아 있어도 해당 파일을 다시 확인한다.
            try:
                with self._directory(path) as fd:
                    current = self._file(fd, path / entry.name)
                    return current.item if current else None
            except _READ_ERRORS:
                return None
        return None

    def search(self, query: str, limit: int) -> list[ClaudeMemory]:
        terms = tokenize(query)
        hits = []
        if terms:
            for item in self.items():
                text = "\n".join((item.name, item.description, item.body)).lower()
                score = sum(term in text for term in terms)
                if score:
                    hits.append((score, item))
        hits.sort(key=lambda hit: hit[0], reverse=True)
        return [item for _, item in hits[:limit]]

    def changed_after(self, previous: dict[str, int]) -> tuple[list[ClaudeMemory], dict[str, int]]:
        # 파일별 실제 스캔 값을 사용한다. 목록 캐시가 유지되는 동안 지난 턴 시각이 앞서가도 변경을 놓치지 않는다.
        current = {}
        changed = []
        for _, entry in self._files():
            mid = entry.item.id
            current[mid] = entry.mtime_ns
            if mid not in previous or entry.mtime_ns > previous[mid]:
                changed.append(entry.item)
        return self._ordered(changed), current

    def discover(self, root: str | None = None) -> list[dict]:
        roots = [root] if root is not None else [os.getenv("CLAUDE_CONFIG_DIR", ""), str(Path.home() / ".claude")]
        excluded = set() if root is not None else {f["path"] for f in self.mem.claude_settings()["folders"]}
        candidates = {}
        for raw in roots:
            normalized = self.normalize(raw)
            if not normalized:
                continue
            path = Path(normalized)
            try:
                if path.name == "memory":
                    paths = [path]
                else:
                    projects = path if path.name == "projects" else path / "projects"
                    with self._directory(projects) as fd:
                        paths = [projects / name / "memory" for name in sorted(os.listdir(fd))]
                for folder in paths:
                    if str(folder) in excluded or str(folder) in candidates or self.normalize(str(folder)) != str(folder):
                        continue
                    state, count = self._count(folder)
                    if state == "ok":
                        candidates[str(folder)] = dict(path=str(folder), label=_label(folder), count=count)
            except _READ_ERRORS:
                continue
        return list(candidates.values())
