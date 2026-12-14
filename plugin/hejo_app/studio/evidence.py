"""독립 게시 검증자가 배포한 관리자 소유의 기록과 허용 대상 정책을 매번 다시 읽는다."""
import json
import os
import re
import stat
from contextlib import ExitStack
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from ..errors import ApiError
from . import trust
from .bridge import _canonical, _digest
from .guard import require
from .ipc import LIMIT
from .service import identity, validate_manifest

# 논리 대상과 그 공개성. 실제 저장소 식별자는 소유자 관리 정책에서만 읽는다.
_VISIBILITY = {"tool": "private", "skill": "private", "public": "public"}
_FIELDS = {"repository", "visibility", "branch", "paths", "checkout"}
_REPOSITORY = re.compile(r"[A-Za-z0-9._-]{1,100}", re.ASCII)
_REF_PART = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,99}", re.ASCII)
_PATH_PART = re.compile(r"[^\x00-\x1f\\/]{1,255}")


@dataclass(frozen=True)
class Target:
    """소유자 관리 정책의 한 항목. repository는 로그·응답에 쓰지 않는다."""
    key: str
    repository: str
    visibility: str
    branch: str
    paths: tuple[str, ...]
    checkout: str


def _management() -> Path:
    return trust._ROOT / str(os.geteuid())


def _admin_file(directory: Path, filename: str) -> bytes:
    """모든 상위 폴더가 루트 소유·그룹/기타 쓰기 불가이고 파일이 관리자 배포 형식일 때만 읽는다."""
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


def _read(filename: str) -> bytes:
    return _admin_file(_management() / "Packages", filename)


def _unique(pairs):
    value = dict(pairs)
    require(len(value) == len(pairs), 403)
    return value


def _branch(value) -> bool:
    return (isinstance(value, str) and len(value) <= 200 and not value.endswith((".lock", "."))
            and ".." not in value and "@{" not in value
            and all(_REF_PART.fullmatch(part) for part in value.split("/")))


def _relative(value) -> bool:
    if not isinstance(value, str) or not value or value.startswith("/"):
        return False
    parts = value.split("/")
    return (all(_PATH_PART.fullmatch(part) and part not in (".", "..") for part in parts)
            and str(PurePosixPath(value)) == value)


def _target(key: str, entry) -> Target:
    require(isinstance(entry, dict) and {"repository", "visibility", "checkout"} <= entry.keys() <= _FIELDS, 403)
    repository, visibility = entry["repository"], entry["visibility"]
    branch, paths, checkout = entry.get("branch", "main"), entry.get("paths", []), entry["checkout"]
    require(isinstance(repository, str) and _REPOSITORY.fullmatch(repository)
            and repository not in (".", ".."), 403)
    # 공개성이 논리 대상과 다르면 파일 전체를 거부한다.
    require(visibility == _VISIBILITY[key], 403)
    require(_branch(branch), 403)
    require(isinstance(paths, list) and len(paths) <= 64 and all(map(_relative, paths))
            and len(set(paths)) == len(paths), 403)
    require(isinstance(checkout, str) and "\x00" not in checkout and os.path.isabs(checkout)
            and os.path.normpath(checkout) == checkout and len(checkout) <= 1024, 403)
    return Target(key, repository, visibility, branch, tuple(paths), checkout)


def load_targets(root: Path | None = None) -> dict[str, Target]:
    """`<관리 루트>/Targets/targets.json`을 읽는다. 없거나 틀리거나 권한이 느슨하면 빈 dict(호출 쪽이 차단)."""
    try:
        data = _admin_file((_management() if root is None else Path(root)) / "Targets", "targets.json")
        policy = json.loads(data.decode("utf-8"), object_pairs_hook=_unique)
        require(isinstance(policy, dict) and policy and policy.keys() <= _VISIBILITY.keys(), 403)
        targets = {key: _target(key, entry) for key, entry in policy.items()}
        # 한 저장소를 비공개와 공개 대상에 함께 쓰면 비공개 기록이 공개 게시에 재사용될 수 있다.
        repositories = [target.repository for target in targets.values()]
        require(len(set(repositories)) == len(repositories), 403)
        return targets
    except (ApiError, OSError, TypeError, ValueError, KeyError, RecursionError):
        return {}


def validate_record(data: bytes, requested: tuple[str, str, str]) -> dict:
    record = json.loads(data)
    require(isinstance(record, dict) and "manifest" in record, 403)
    manifest = record["manifest"]
    require(validate_manifest(manifest) == requested, 403)
    # 소유자 정책이 없으면 차단한다. 검증 기록은 비공개 대상에만 유효하다.
    target = load_targets().get(requested[0])
    require(target is not None and target.key == requested[0] and target.visibility == "private", 403)
    # 전체 바이트를 대조해 중복 키, 추가 필드, true 대신 숫자 1도 거부한다.
    expected = dict(manifest=manifest, repository=target.repository, approved=True,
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
