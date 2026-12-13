"""독립 게시 검증자가 배포한 관리자 소유의 기록을 매번 다시 읽는다."""
import json
import os
import stat
from contextlib import ExitStack

from ..errors import ApiError
from . import trust
from .bridge import _canonical, _digest
from .guard import require
from .ipc import LIMIT
from .service import identity, validate_manifest

_REPOSITORIES = {"tool": "HEJO-tools-private", "skill": "HEJO-skills-private"}


def _read(filename: str) -> bytes:
    directory = trust._ROOT / str(os.geteuid()) / "Packages"
    require(directory.is_absolute(), 403)
    with ExitStack() as stack:
        parent = None
        for part in directory.parts:
            parent = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            stack.callback(os.close, parent)
            info = os.fstat(parent)
            require(info.st_uid == 0 and not info.st_mode & 0o022, 403)
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        stack.callback(os.close, fd)
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o440
                and info.st_uid == 0 and info.st_gid == os.getegid()
                and info.st_nlink == 1 and 0 < info.st_size <= LIMIT, 403)
        data = os.read(fd, info.st_size + 1)
        after = os.fstat(fd)
        require(len(data) == info.st_size and info.st_ctime_ns == after.st_ctime_ns
                and info.st_mtime_ns == after.st_mtime_ns, 403)
        return data


def validate_record(data: bytes, requested: tuple[str, str, str]) -> dict:
    record = json.loads(data)
    require(isinstance(record, dict) and "manifest" in record, 403)
    manifest = record["manifest"]
    require(validate_manifest(manifest) == requested, 403)
    # 전체 바이트를 대조해 중복 키, 추가 필드, true 대신 숫자 1도 거부한다.
    expected = dict(manifest=manifest, repository=_REPOSITORIES[requested[0]], approved=True,
                    private=True, checks=dict(privacy=True, history=True, tests=True, review=True),
                    commit=manifest["commit"], sha256=manifest["sha256"])
    require(data == _canonical(expected), 403)
    return manifest


def load_manifest(kind: str, name: str, version: str) -> dict:
    try:
        key = dict(kind=kind, name=name, version=version)
        requested = identity(key, set())
        data = _read(_digest(_canonical(key)) + ".json")
        return validate_record(data, requested)
    except FileNotFoundError:
        status = 503
    except (ApiError, OSError, TypeError, ValueError, RecursionError):
        status = 403
    require(False, status)
