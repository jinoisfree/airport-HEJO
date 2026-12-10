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


def is_forbidden(path: object) -> bool:
    if getattr(_busy, "on", False):  # realpath가 부르는 os.lstat가 다시 이 검사를 부르지 않게 한다
        return False
    _busy.on = True
    try:
        return _is_forbidden(path)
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


def _hook(event: str, args: tuple) -> None:
    index = _AUDITED_PATH_EVENTS.get(event)
    if index is None or len(args) <= index:
        return
    if is_forbidden(args[index]):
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
        if is_forbidden(path):
            _record("os.stat", path)
        return real_stat(path, *args, **kwargs)

    def guarded_lstat(path, *args, **kwargs):
        if is_forbidden(path):
            _record("os.lstat", path)
        return real_lstat(path, *args, **kwargs)

    def guarded_access(path, *args, **kwargs):
        if is_forbidden(path):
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
