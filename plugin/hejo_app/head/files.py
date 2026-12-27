"""헤드 저장소의 디스크 쪽(`FileStoreP` 구현): `root/<file_id>`에 파일을 두고, 행은 `MemoryStoreP`의 파일 메서드로만 다룬다.

- 폴더는 0o700, 파일은 0o600이다.
- 쓰기 순서: 임시 이름(`.tmp-…`)으로 쓴다 → 행을 넣어 id를 받는다 → `root/<id>`로 옮긴다. 실패하면 임시 파일과 행을 치운다.
- 삭제 순서: 행 먼저, 파일 다음. 행 없는 파일(쓰다 만 것 포함)은 `sweep`이 지운다.
- 도구 결과·거절 사유·로그에 저장소 경로나 파일 내용을 넣지 않는다(로그는 예외 종류 이름만).
"""

from __future__ import annotations

import logging
import mimetypes
import os
import stat
import threading
import uuid
from pathlib import Path
from typing import Any

from .. import constants
from .types import HeadFile, MemoryStoreP, Refused

log = logging.getLogger("hejo_app")

SOURCE_UPLOAD = "upload"
SOURCE_HEAD = "head"
NAME_MAX_CHARS = 255
TMP_PREFIX = ".tmp-"
DEFAULT_MIME = "application/octet-stream"
_CHUNK = 1024 * 1024

NOTE_HEADER = (constants.HEAD_FILES_MARKER + " 이 글의 첨부가 헤드 저장소에 들어갔습니다. "
               "다른 직원에게 넘기려면 connect의 file_ids에 아래 file_id를 넣으세요.")
NOTE_MISSED = "저장소가 가득 차 이번 첨부는 들어가지 못했습니다: {names} (file_delete로 비우세요)"

R_NOT_ABSOLUTE = "path는 절대 경로여야 합니다."
R_MISSING = "그 경로에 파일이 없습니다."
R_NOT_FILE = "일반 파일만 넣을 수 있습니다."
R_PRIVATE = "플러그인 개인 폴더 안의 파일은 넣을 수 없습니다."
R_EMPTY = "빈 파일은 넣을 수 없습니다."
R_TOO_LARGE = "파일이 너무 큽니다(파일 하나의 상한을 넘습니다)."
R_FULL_COUNT = "저장소의 파일 수가 상한에 닿았습니다. file_delete로 비우세요."
R_FULL_BYTES = "저장소의 전체 크기가 상한을 넘습니다. file_delete로 비우세요."
R_READ = "파일을 읽지 못했습니다."
R_WRITE = "저장소에 쓰지 못했습니다."
R_NO_FILE = "그 file_id의 파일이 저장소에 없습니다."


def _kind(mime: str) -> str:
    """`service._attachment_kind`와 같은 규칙."""
    return "image" if mime.lower().startswith("image/") else "file"


def _guess_mime(name: str) -> str:
    mime, _ = mimetypes.guess_type(name)
    return mime or DEFAULT_MIME


def _clean_name(name: Any) -> str:
    """경로 구분자를 떼어 기본 이름만 남기고 제어 문자를 빼서 최대 `NAME_MAX_CHARS`자로 자른다. 남는 게 없으면 ""."""
    if not isinstance(name, str):
        return ""
    base = name.replace("\\", "/").rsplit("/", 1)[-1]
    base = "".join(ch for ch in base if ch >= " " and ch != "\x7f").strip()
    if base in (".", ".."):
        return ""
    return base[:NAME_MAX_CHARS]


class _Limit(Exception):
    """한도·읽기 문제로 넣지 못함. `reason`은 거절 사유 문구."""

    def __init__(self, reason: str):
        super().__init__(reason)
        self.reason = reason


class HeadFiles:
    def __init__(self, mem: MemoryStoreP, root: Path, private_root: Path):
        self._mem = mem
        self._root = Path(root)
        self._private_root = Path(private_root)
        self._lock = threading.Lock()

    # -- 디스크 도우미 ----------------------------------------------------------------------------------------------------
    def _ensure_root(self) -> None:
        self._root.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self._root, 0o700)

    def _disk(self, file_id: str) -> Path | None:
        """id가 안전한 이름이면 `root/<id>`. 아니면 None."""
        if not isinstance(file_id, str) or not file_id or file_id.startswith(".") or "/" in file_id \
                or "\\" in file_id or "\x00" in file_id:
            return None
        return self._root / file_id

    def _has_disk(self, file_id: str) -> bool:
        p = self._disk(file_id)
        if p is None:
            return False
        try:
            return stat.S_ISREG(os.lstat(p).st_mode)
        except OSError:
            return False

    def _check_room(self, size: int) -> None:
        if size <= 0:
            raise _Limit(R_EMPTY)
        if size > constants.HEAD_FILE_MAX_BYTES:
            raise _Limit(R_TOO_LARGE)
        count, total = self._mem.file_totals()
        if count + 1 > constants.HEAD_FILES_MAX_COUNT:
            raise _Limit(R_FULL_COUNT)
        if total + size > constants.HEAD_FILES_MAX_TOTAL_BYTES:
            raise _Limit(R_FULL_BYTES)

    def _copy_to_tmp(self, src: Path) -> tuple[Path, int]:
        """원본을 임시 파일로 복사한다(파일 하나의 상한까지만 읽는다). (임시 경로, 바이트 수)."""
        self._ensure_root()
        tmp = self._root / (TMP_PREFIX + uuid.uuid4().hex)
        limit = constants.HEAD_FILE_MAX_BYTES
        size = 0
        try:
            with open(src, "rb") as fin:
                fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
                with os.fdopen(fd, "wb") as fout:
                    os.fchmod(fout.fileno(), 0o600)
                    while True:
                        chunk = fin.read(_CHUNK)
                        if not chunk:
                            break
                        size += len(chunk)
                        if size > limit:
                            raise _Limit(R_TOO_LARGE)
                        fout.write(chunk)
                    fout.flush()
                    os.fsync(fout.fileno())
        except BaseException:
            _unlink(tmp)
            raise
        return tmp, size

    def _store(self, src: Path, *, name: str, mime: str, kind: str, source: str, origin_topic_id: str | None = None,
               origin_message_id: str | None = None, attachment_id: str | None = None,
               expected_size: int | None = None) -> HeadFile:
        """한도를 확인하고 임시 파일 → 행 → 제자리 순으로 넣는다. 한도·읽기 문제는 `_Limit`, 그 밖은 `OSError` 등."""
        with self._lock:
            if expected_size is not None:
                self._check_room(expected_size)
            try:
                tmp, size = self._copy_to_tmp(src)
            except _Limit:
                raise
            except OSError:
                raise _Limit(R_READ) from None
            row: HeadFile | None = None
            try:
                self._check_room(size)
                row = self._mem.file_add(name=name, mime=mime, size=size, kind=kind, source=source,
                                         origin_topic_id=origin_topic_id, origin_message_id=origin_message_id,
                                         attachment_id=attachment_id)
                dest = self._disk(row.id)
                if dest is None:
                    raise ValueError("bad file id")
                os.replace(tmp, dest)
                return row
            except BaseException:
                _unlink(tmp)
                if row is not None:
                    try:
                        self._mem.file_delete(row.id)
                    except Exception as exc:  # noqa: BLE001 - 치우기 실패는 sweep이 아니라 목록 검사가 막는다
                        log.warning("head files: row cleanup failed (%s)", type(exc).__name__)
                raise

    # -- FileStoreP ------------------------------------------------------------------------------------------------------
    def register_upload(self, topic_id: str, message_id: str,
                        attachments: list[dict[str, Any]]) -> tuple[list[HeadFile], list[str]]:
        added: list[HeadFile] = []
        missed: list[str] = []
        for att in attachments or []:
            name = ""
            try:
                if not isinstance(att, dict):
                    continue
                name = _clean_name(att.get("name")) or "file"
                aid = att.get("id") if isinstance(att.get("id"), str) and att.get("id") else None
                if aid is not None:
                    existing = self._mem.file_by_attachment(aid)
                    if existing is not None:
                        added.append(existing)
                        continue
                path = att.get("path")
                if not path:
                    missed.append(name)
                    continue
                mime = att.get("mime") if isinstance(att.get("mime"), str) and att.get("mime") else _guess_mime(name)
                kind = att.get("kind") if att.get("kind") in ("image", "file") else _kind(mime)
                src = Path(path)
                try:
                    st = os.stat(src)
                except OSError:
                    missed.append(name)
                    continue
                if not stat.S_ISREG(st.st_mode):
                    missed.append(name)
                    continue
                row = self._store(src, name=name, mime=mime, kind=kind, source=SOURCE_UPLOAD,
                                  origin_topic_id=topic_id, origin_message_id=message_id, attachment_id=aid,
                                  expected_size=st.st_size)
                added.append(row)
            except _Limit:
                missed.append(name or "file")
            except Exception as exc:  # noqa: BLE001 - 예외를 밖으로 내지 않는다
                log.warning("head files: upload register failed (%s)", type(exc).__name__)
                missed.append(name or "file")
        return added, missed

    def save(self, path: str, name: str | None) -> HeadFile:
        if not isinstance(path, str) or not path or "\x00" in path or not os.path.isabs(path):
            raise Refused(R_NOT_ABSOLUTE)
        try:
            real = Path(path).resolve(strict=True)
        except (OSError, RuntimeError):
            raise Refused(R_MISSING) from None
        try:
            private = self._private_root.resolve()
        except (OSError, RuntimeError):
            private = self._private_root.absolute()
        if real == private or real.is_relative_to(private):
            raise Refused(R_PRIVATE)
        try:
            st = os.stat(real)
        except OSError:
            raise Refused(R_MISSING) from None
        if not stat.S_ISREG(st.st_mode):
            raise Refused(R_NOT_FILE)
        clean = _clean_name(name) or _clean_name(real.name) or "file"
        mime = _guess_mime(clean)
        try:
            return self._store(real, name=clean, mime=mime, kind=_kind(mime), source=SOURCE_HEAD,
                               expected_size=st.st_size)
        except _Limit as exc:
            raise Refused(exc.reason) from None
        except Exception as exc:  # noqa: BLE001
            log.warning("head files: save failed (%s)", type(exc).__name__)
            raise Refused(R_WRITE) from None

    def list(self) -> list[HeadFile]:
        return [f for f in self._mem.files(constants.HEAD_FILES_LIST_MAX) if self._has_disk(f.id)]

    def get(self, file_id: str) -> HeadFile:
        if self._disk(file_id) is None:
            raise Refused(R_NO_FILE)
        row = self._mem.file_get(file_id)
        if row is None or not self._has_disk(file_id):
            raise Refused(R_NO_FILE)
        return row

    def path(self, file_id: str) -> Path:
        self.get(file_id)
        p = self._disk(file_id)
        assert p is not None
        return p

    def read(self, file_id: str) -> tuple[str, bytes]:
        """(이름, 내용). 답에 붙일 수 있는 크기까지만 읽는다(계약 6절 **파일 사본**)."""
        row = self.get(file_id)
        try:
            with open(os.open(self._root / file_id, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)), "rb") as f:
                data = f.read(constants.ARTIFACT_FILE_MAX_BYTES + 1)
        except OSError:
            raise Refused(R_READ) from None
        if len(data) > constants.ARTIFACT_FILE_MAX_BYTES:
            raise Refused(R_TOO_LARGE)
        return row.name, data

    def delete(self, file_id: str) -> bool:
        p = self._disk(file_id)
        if p is None:
            return False
        with self._lock:
            removed_row = bool(self._mem.file_delete(file_id))
            removed_file = _unlink(p)
        return removed_row or removed_file

    def note(self, message_id: str, missed: tuple[str, ...] = ()) -> str:
        files = self._mem.files_of_message(message_id)
        names = [n for n in (_clean_name(m) for m in missed) if n]
        if not files and not names:
            return ""
        lines = [NOTE_HEADER]
        for f in files:
            lines.append(f"- {f.id} · {_clean_name(f.name) or 'file'} · {f.size}B")
        if names:
            lines.append(NOTE_MISSED.format(names=", ".join(names)))
        return "\n".join(lines)

    def sweep(self) -> int:
        if not self._root.is_dir():
            return 0
        with self._lock:
            keep = self._mem.file_ids()
            removed = 0
            try:
                entries = list(os.scandir(self._root))
            except OSError as exc:
                log.warning("head files: sweep scan failed (%s)", type(exc).__name__)
                return 0
            for entry in entries:
                if entry.name in keep:
                    continue
                try:
                    if entry.is_dir(follow_symlinks=False):
                        continue
                except OSError:
                    continue
                if _unlink(Path(entry.path)):
                    removed += 1
            return removed


def _unlink(p: Path) -> bool:
    try:
        os.unlink(p)
        return True
    except FileNotFoundError:
        return False
    except OSError as exc:
        log.warning("head files: unlink failed (%s)", type(exc).__name__)
        return False
