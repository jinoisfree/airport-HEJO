"""AC3 방어: 시험이 실제 홈의 `.hermes`를 읽거나 쓰면 즉시 실패시킨다.

실제 홈 위치는 환경 변수(HOME)가 아니라 `pwd.getpwuid(os.getuid()).pw_dir`로 구한다(시험이 HOME을 임시 폴더로 돌려도
방어 대상은 그대로다). 두 겹으로 막는다.
1) `sys.addaudithook`: `open`·`os.listdir`·`os.scandir`·`sqlite3.connect`와 쓰기 계열(`os.mkdir`·`os.remove`·`os.rename`·…).
2) `os.stat`·`os.lstat`·`os.access` 감싸기(감사 이벤트가 없는 읽기 접근).
막은 접근은 `violations`에 기록하고 `RealHermesAccess`를 올린다. 예외가 삼켜져도 시험 끝의 확인(conftest)이 실패시킨다.
"""

from __future__ import annotations

import contextlib
import os
import pwd
import sys
import threading
from pathlib import Path
from typing import Iterator


class RealHermesAccess(AssertionError):
    """실제 `~/.hermes`에 닿으려 했다."""


REAL_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
FORBIDDEN_ROOTS = tuple({os.path.abspath(REAL_HOME / ".hermes"), os.path.realpath(REAL_HOME / ".hermes")})

violations: list[str] = []
_expecting = 0  # 방어 자체를 시험할 때만 올린다(기록은 하되 시험 끝 확인에서 제외)
_installed = False

_AUDITED_PATH_EVENTS = {
    "open": 0,
    "os.listdir": 0,
    "os.scandir": 0,
    "sqlite3.connect": 0,
    "os.mkdir": 0,
    "os.remove": 0,
    "os.rename": 0,
    "os.rmdir": 0,
    "os.truncate": 0,
    "os.chmod": 0,
    "os.chdir": 0,
    "shutil.copyfile": 0,
    "shutil.rmtree": 0,
}


_busy = threading.local()

# 읽기 허용 라이브러리 소스 폴더(10단계 실제 라이브러리 시험). 사용자가 읽기를 허용한 Hermes 소스·team-kit 소스 폴더를 환경 변수로 넘겼을 때만
# `allow_read_only()`로 등록한다. 등록한 폴더 아래는 **읽기**(open 읽기 전용·listdir·scandir·stat·lstat·access)만 막지 않고,
# 쓰기·삭제·이름 바꾸기·권한 변경은 그대로 막는다(`.pyc` 쓰기도 막히므로 시험이 `sys.dont_write_bytecode`를 켠다).
_read_only_roots: list[str] = []


def allow_read_only(path: object) -> None:
    text = os.fspath(path)  # type: ignore[arg-type]
    _busy.on = True  # 경로를 푸는 stat이 방어에 걸리지 않게(등록 자체는 읽기 허용 폴더를 정하는 일이다)
    try:
        candidates = {os.path.abspath(text), os.path.realpath(text)}
    finally:
        _busy.on = False
    for candidate in candidates:
        if candidate not in _read_only_roots:
            _read_only_roots.append(candidate)


def clear_read_only() -> None:
    _read_only_roots.clear()


def _under_read_only_root(path: object, *, ancestors: bool = False) -> bool:
    """`path`가 허용 폴더 아래인가. `ancestors`면 허용 폴더로 가는 길의 윗 폴더(`~/.hermes` 자체 등)도 친다(경로를 푸는 stat용. 내용은 못 본다)."""
    try:
        text = os.fsdecode(os.fspath(path))  # type: ignore[arg-type]
        candidates = {os.path.abspath(text), os.path.realpath(text)}
    except (OSError, ValueError, TypeError):
        return False
    return any(
        c == root or c.startswith(root + os.sep) or (ancestors and root.startswith(c + os.sep))
        for c in candidates for root in _read_only_roots
    )


def is_forbidden(path: object, *, read: bool = False, stat: bool = False) -> bool:
    if getattr(_busy, "on", False):  # realpath가 부르는 os.lstat가 다시 이 검사를 부르지 않게 한다
        return False
    _busy.on = True
    try:
        if _is_forbidden(path):
            return not (read and _read_only_roots and _under_read_only_root(path, ancestors=stat))
        return False
    finally:
        _busy.on = False


def _is_forbidden(path: object) -> bool:
    if isinstance(path, bytes):
        path = os.fsdecode(path)
    if not isinstance(path, (str, os.PathLike)):
        return False
    try:
        text = os.fspath(path)
        if isinstance(text, bytes):
            text = os.fsdecode(text)
        candidates = {os.path.abspath(text), os.path.realpath(text)}
    except (OSError, ValueError, TypeError):
        return False
    return any(c == root or c.startswith(root + os.sep) for c in candidates for root in FORBIDDEN_ROOTS)


def _record(kind: str, path: object) -> None:
    violations.append(f"{kind}: 실제 홈의 .hermes 접근")
    raise RealHermesAccess(f"{kind}: 실제 홈의 .hermes에 접근하려 했습니다(시험은 임시 HERMES_HOME만 쓴다)")


_WRITE_FLAGS = os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC | os.O_APPEND


def _is_read_event(event: str, args: tuple) -> bool:
    if event in ("os.listdir", "os.scandir"):
        return True
    if event == "open":
        flags = args[2] if len(args) > 2 else None
        return isinstance(flags, int) and not flags & _WRITE_FLAGS
    return False


def _hook(event: str, args: tuple) -> None:
    index = _AUDITED_PATH_EVENTS.get(event)
    if index is None or len(args) <= index:
        return
    if is_forbidden(args[index], read=_is_read_event(event, args)):
        _record(event, args[index])
    if event in ("os.rename", "shutil.copyfile") and len(args) > 1 and is_forbidden(args[1]):
        _record(event, args[1])


def install() -> None:
    global _installed
    if _installed:
        return
    _installed = True
    sys.addaudithook(_hook)

    real_stat, real_lstat, real_access = os.stat, os.lstat, os.access

    def guarded_stat(path, *args, **kwargs):
        if is_forbidden(path, read=True, stat=True):
            _record("os.stat", path)
        return real_stat(path, *args, **kwargs)

    def guarded_lstat(path, *args, **kwargs):
        if is_forbidden(path, read=True, stat=True):
            _record("os.lstat", path)
        return real_lstat(path, *args, **kwargs)

    def guarded_access(path, *args, **kwargs):
        if is_forbidden(path, read=True, stat=True):
            _record("os.access", path)
        return real_access(path, *args, **kwargs)

    os.stat, os.lstat, os.access = guarded_stat, guarded_lstat, guarded_access  # type: ignore[assignment]


@contextlib.contextmanager
def expecting_violation() -> Iterator[None]:
    """방어가 실제로 작동하는지 보이는 시험에서만 쓴다: 이 안에서 난 기록은 시험 끝 확인에서 뺀다."""
    global _expecting
    before = len(violations)
    _expecting += 1
    try:
        yield
    finally:
        _expecting -= 1
        del violations[before:]


def assert_clean() -> None:
    if violations:
        raise RealHermesAccess("; ".join(violations))
