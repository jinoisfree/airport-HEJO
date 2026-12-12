"""앱 자체 갱신(계약 6절 **앱 자체 갱신**, 10절 릴리스 폴더): 게시 스크립트가 쓴 `latest.json`과 압축 파일을 읽기만 한다.

- 릴리스 폴더는 `$HERMES_HOME/hejo_app/app-releases/`이고 게시 스크립트(`scripts/package/publish-app.sh`)가 소유한다. 이 모듈은
  폴더를 만들거나 쓰거나 지우지 않는다.
- 소유자가 언제든 다시 게시할 수 있으므로 요청마다 새로 읽는다. 릴리스를 요청 사이에 기억하지 않는다(기억하는 것은 로그를 한 번만
  남기기 위한 사유 코드 집합뿐이다).
- 올바르지 않은 릴리스는 언제나 "게시된 빌드 없음"(404)이다. 로그에는 사유 코드만 남기고 경로·파일 이름은 남기지 않는다.
- 이 모듈의 함수는 파일을 읽는 동기 함수다. 서비스가 `asyncio.to_thread`로 부른다.
"""

from __future__ import annotations

import json
import logging
import os
import re
import stat
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Any, BinaryIO

from .constants import (
    APP_RELEASE_BUILD_PATTERN,
    APP_RELEASE_MANIFEST_MAX_BYTES,
    APP_RELEASE_MANIFEST_NAME,
    APP_RELEASE_MAX_BYTES,
    APP_RELEASE_SHA256_PATTERN,
)

log = logging.getLogger("hejo_app")

MANIFEST_KEYS = frozenset({"version", "build", "commit", "size", "sha256", "file"})
_BUILD_RE = re.compile(APP_RELEASE_BUILD_PATTERN)
_SHA256_RE = re.compile(APP_RELEASE_SHA256_PATTERN)


class ReleaseInvalid(Exception):
    """게시된 릴리스를 쓸 수 없다. `reason`은 로그용 사유 코드다(경로를 담지 않는다)."""

    def __init__(self, reason: str):
        super().__init__(reason)
        self.reason = reason


class ArchiveTruncated(Exception):
    """보내는 중에 압축 파일이 짧아졌다. 응답을 끊어 `Content-Length`보다 짧은 본문이 되게 한다."""


@dataclass(frozen=True)
class AppRelease:
    version: str
    build: str
    commit: str
    size: int
    sha256: str

    def public(self) -> dict[str, Any]:
        """계약 5절 `AppRelease`. 파일 이름과 경로는 넣지 않는다."""
        return {"version": self.version, "build": self.build, "commit": self.commit, "size": self.size, "sha256": self.sha256}


def valid_build(value: Any) -> bool:
    return isinstance(value, str) and _BUILD_RE.fullmatch(value) is not None


def _plain_zip_name(name: str) -> bool:
    return (
        bool(name) and name not in (".", "..") and "/" not in name and "\\" not in name and "\0" not in name
        and name.endswith(".zip") and len(name) > len(".zip")
    )


class AppReleases:
    """릴리스 폴더 하나를 읽는다. 상태는 로그 중복을 막는 사유 코드 집합뿐이다."""

    def __init__(self, directory: Path):
        self.directory = Path(directory)
        self._logged: set[str] = set()
        self._lock = threading.Lock()

    # -- 공개 ---------------------------------------------------------------------------------------------------------
    def current(self) -> AppRelease:
        """지금 게시된 올바른 릴리스. 없거나 올바르지 않으면 `ReleaseInvalid`."""
        release, _ = self._checked(self._load)
        return release

    def open_archive(self) -> tuple[AppRelease, BinaryIO]:
        """지금 릴리스와 그 압축 파일을 연 핸들(읽기 위치 0). 연 뒤의 크기·종류를 다시 확인한다. 핸들은 부른 쪽이 닫는다."""
        return self._checked(self._load_and_open)

    def note_truncated(self) -> None:
        self._note("archive_truncated")

    # -- 내부 ---------------------------------------------------------------------------------------------------------
    def _checked(self, fn: Any) -> Any:
        try:
            result = fn()
        except ReleaseInvalid as exc:
            self._note(exc.reason)
            raise
        except Exception as exc:  # 어떤 이상도 404로 다룬다(500 금지). 예외 문구에 경로가 있을 수 있어 종류 이름만 남긴다.
            reason = f"unexpected_{type(exc).__name__}"
            self._note(reason)
            raise ReleaseInvalid(reason) from None
        with self._lock:
            self._logged.clear()  # 고쳐진 뒤 같은 문제가 다시 생기면 다시 남긴다
        return result

    def _note(self, reason: str) -> None:
        with self._lock:
            if reason in self._logged:
                return
            self._logged.add(reason)
        log.warning("앱 릴리스를 쓸 수 없음: 사유 %s", reason)

    def _load(self) -> tuple[AppRelease, Path]:
        try:
            folder = self.directory.resolve(strict=True)
        except (FileNotFoundError, NotADirectoryError):
            raise ReleaseInvalid("not_published") from None
        except (OSError, RuntimeError):
            raise ReleaseInvalid("folder_unreadable") from None
        if not folder.is_dir():
            raise ReleaseInvalid("not_published")
        data = self._read_manifest(folder / APP_RELEASE_MANIFEST_NAME)
        release, name = self._parse_manifest(data)
        archive = self._archive_path(folder, name)
        try:
            st = os.stat(archive)
        except OSError:
            raise ReleaseInvalid("archive_missing") from None
        if not stat.S_ISREG(st.st_mode):
            raise ReleaseInvalid("archive_not_regular")
        if st.st_size != release.size:
            raise ReleaseInvalid("size_mismatch")
        return release, archive

    def _load_and_open(self) -> tuple[AppRelease, BinaryIO]:
        release, archive = self._load()
        try:
            fd = os.open(archive, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        except OSError:
            raise ReleaseInvalid("archive_missing") from None
        handle = os.fdopen(fd, "rb")
        try:
            st = os.fstat(handle.fileno())
            if not stat.S_ISREG(st.st_mode):
                raise ReleaseInvalid("archive_not_regular")
            if st.st_size != release.size:
                raise ReleaseInvalid("size_mismatch")
        except BaseException:
            handle.close()
            raise
        return release, handle

    @staticmethod
    def _read_manifest(path: Path) -> Any:
        try:
            with open(path, "rb") as fh:
                st = os.fstat(fh.fileno())
                if not stat.S_ISREG(st.st_mode):
                    raise ReleaseInvalid("manifest_not_regular")
                raw = fh.read(APP_RELEASE_MANIFEST_MAX_BYTES + 1)
        except FileNotFoundError:
            raise ReleaseInvalid("not_published") from None
        except IsADirectoryError:
            raise ReleaseInvalid("manifest_not_regular") from None
        except OSError:
            raise ReleaseInvalid("manifest_unreadable") from None
        if len(raw) > APP_RELEASE_MANIFEST_MAX_BYTES:
            raise ReleaseInvalid("manifest_too_large")
        try:
            return json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            raise ReleaseInvalid("manifest_invalid_json") from None

    @staticmethod
    def _parse_manifest(data: Any) -> tuple[AppRelease, str]:
        if not isinstance(data, dict):
            raise ReleaseInvalid("manifest_not_object")
        if set(data) != MANIFEST_KEYS:
            raise ReleaseInvalid("manifest_keys")
        for key in ("version", "build", "commit", "sha256", "file"):
            if not isinstance(data[key], str):
                raise ReleaseInvalid(f"invalid_{key}")
        size = data["size"]
        if not isinstance(size, int) or isinstance(size, bool):
            raise ReleaseInvalid("invalid_size")
        if not valid_build(data["build"]):
            raise ReleaseInvalid("invalid_build")
        if _SHA256_RE.fullmatch(data["sha256"]) is None:
            raise ReleaseInvalid("invalid_sha256")
        if not _plain_zip_name(data["file"]):
            raise ReleaseInvalid("invalid_file")
        if not 1 <= size <= APP_RELEASE_MAX_BYTES:
            raise ReleaseInvalid("size_out_of_range")
        release = AppRelease(version=data["version"], build=data["build"], commit=data["commit"], size=size, sha256=data["sha256"])
        return release, data["file"]

    @staticmethod
    def _archive_path(folder: Path, name: str) -> Path:
        """폴더 바로 안의 실제 파일 경로. 심볼릭 링크를 따라간 실제 경로의 부모가 폴더의 실제 경로여야 한다."""
        try:
            real = (folder / name).resolve(strict=True)
        except FileNotFoundError:
            raise ReleaseInvalid("archive_missing") from None
        except (OSError, RuntimeError):
            raise ReleaseInvalid("archive_unreadable") from None
        if real.parent != folder:
            raise ReleaseInvalid("archive_outside_folder")
        return real
