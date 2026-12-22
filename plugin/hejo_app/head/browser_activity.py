"""AI 브라우저 도구 구간 표시(설계 5.5 **AI 조작 구간**): 게이트웨이 프로세스가 (프로필, Hermes 세션)별
빈 잠금 파일에 공유 잠금을 잡고, 웹앱 프로세스는 그 잠금이 잡혀 있는지만 읽는다.

- 파일은 `<HERMES 홈>/hejo_app/browser-locks/` 아래 `sha256(프로필 + "\\0" + 세션).tool`이다. 내용은 늘 비어 있고,
  구간 시작 시각은 파일 수정 시각 하나로만 전한다. 세션 id·좌표 등 어떤 내용도 쓰지 않는다.
- 쓰는 쪽(`enter`·`leave`·`leave_session`·`leave_all`)은 게이트웨이의 훅만 부른다. 웹앱은 `started`로 읽기만 한다.
  `started`는 배타 잠금을 잠깐 시도해 보므로 읽는 프로세스는 웹앱 하나라고 본다(같은 프로세스 안의 조회는 차례로 한다).
- 잠금은 이 프로세스가 연 fd에 묶여 있다. 프로세스가 죽으면 커널이 fd를 닫으므로 구간도 자동으로 닫힌다.
  fd는 상속되지 않고(exec 때 닫힘), fork한 자식에서는 바로 닫아 자식이 구간을 붙잡지 않게 한다.
- 디렉터리·파일 안전 검사는 `browser_control._lock_file`과 같다(소유자·권한·심볼릭 링크·링크 수·크기 0).
"""

from __future__ import annotations

import fcntl
import hashlib
import os
import stat
import threading
import time
from pathlib import Path

from ..runner import HermesUnavailable

_SUFFIX = ".tool"
# 웹앱의 `started`가 잠깐 잡는 배타 잠금과 부딪혔을 때만 다시 시도한다(무한 대기 없음).
_RETRIES = 20
_RETRY_SECONDS = 0.001

_lock = threading.Lock()
_probe_lock = threading.Lock()
# (프로필, 세션) → [fd, 중첩 횟수]. 메모리에만 둔다.
_held: dict[tuple[str, str], list[int]] = {}


def _valid(profile: object, session: object) -> bool:
    return isinstance(profile, str) and bool(profile.strip()) and isinstance(session, str) and bool(session)


def _folder(create: bool) -> Path:
    """잠금 폴더. 홈을 얻는 방식과 권한 검사는 `browser_control._lock_file`과 같다. `create=False`면 만들지 않는다."""
    from ..hermes_gateway import profile_home

    try:
        root = profile_home("default")
    except HermesUnavailable:
        # Hermes 패키지 없이 실행할 때도 프로세스가 지정한 홈만 쓴다.
        from ..adapter import process_hermes_home
        root = process_hermes_home()
    if not root.is_absolute():
        raise ValueError
    folder = root.resolve(strict=True)
    for name in ("hejo_app", "browser-locks"):
        folder = folder / name
        if create:
            folder.mkdir(mode=0o700, exist_ok=True)
        info = folder.lstat()
        if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & (0o077 if name == "browser-locks" else 0o022)):
            raise PermissionError
    return folder


def _open(profile: str, session: str, create: bool) -> int:
    name = hashlib.sha256((profile + "\0" + session).encode()).hexdigest() + _SUFFIX
    flags = os.O_NOFOLLOW | os.O_RDONLY | os.O_NONBLOCK | (os.O_CREAT if create else 0)
    fd = os.open(_folder(create) / name, flags, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size):
            raise PermissionError
        return fd
    except BaseException:
        os.close(fd)
        raise


def _close(fd: int) -> None:
    try:
        os.close(fd)
    except OSError:
        pass


def enter(profile: str, session: str) -> None:
    """게이트웨이 `pre_tool_call`(관문이 허용한 브라우저 도구): 구간을 열고 시작 시각을 파일 수정 시각으로 남긴다.
    이미 열려 있으면 중첩 횟수만 올리고 시작 시각은 그대로 둔다. 실패하면 조용히 아무것도 열지 않는다."""
    if not _valid(profile, session):
        return
    key = (profile, session)
    with _lock:
        entry = _held.get(key)
        if entry is not None:
            entry[1] += 1
            return
        try:
            fd = _open(profile, session, create=True)
        except Exception:
            return
        try:
            # 잠금보다 먼저 시각을 바꾼다. 그 사이에 읽으면 '닫힘'으로 보일 뿐 이전 시각이 새 구간에 붙지 않는다.
            os.utime(fd)
            for attempt in range(_RETRIES):
                try:
                    fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if attempt == _RETRIES - 1:
                        raise
                    time.sleep(_RETRY_SECONDS)
        except Exception:
            _close(fd)
            return
        _held[key] = [fd, 1]


def leave(profile: str, session: str) -> None:
    """게이트웨이 `post_tool_call`: 중첩 횟수를 내리고 0이 되면 fd를 닫아 구간을 닫는다. 없는 키면 아무 일도 없다."""
    with _lock:
        entry = _held.get((profile, session))
        if entry is None:
            return
        entry[1] -= 1
        if entry[1] > 0:
            return
        del _held[(profile, session)]
    _close(entry[0])


def leave_session(profile: str, session: str) -> None:
    """게이트웨이 `pre_llm_call`·`on_session_end`: 중첩과 무관하게 그 세션의 구간을 닫는다."""
    with _lock:
        entry = _held.pop((profile, session), None)
    if entry is not None:
        _close(entry[0])


def leave_all(profile: str) -> None:
    """게이트웨이 `agent_loop_stopped`: 이 프로세스가 잡은 그 프로필의 구간을 모두 닫는다."""
    with _lock:
        keys = [key for key in _held if key[0] == profile]
        entries = [_held.pop(key) for key in keys]
    for entry in entries:
        _close(entry[0])


def started(profile: str, session: str) -> float | None:
    """웹앱: 그 (프로필, 세션)의 구간이 열려 있으면 시작 시각(에포크 초), 아니면 None. 파일·폴더를 만들지 않는다.
    배타 잠금을 비차단으로 시도해 성공하면(아무도 잡고 있지 않음) 바로 풀고 None이다. 오류도 None이다."""
    if not _valid(profile, session):
        return None
    try:
        fd = _open(profile, session, create=False)
    except Exception:
        return None
    try:
        # 같은 프로세스의 두 조회가 서로의 배타 잠금을 '열림'으로 읽지 않게 조회끼리는 차례로 한다.
        with _probe_lock:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return os.fstat(fd).st_mtime
            fcntl.flock(fd, fcntl.LOCK_UN)
        return None
    except Exception:
        return None
    finally:
        _close(fd)


def _after_fork_in_child() -> None:
    # fork한 자식이 부모의 구간을 붙잡지 않게 한다(같은 열린 파일을 가리키므로 자식이 닫아도 부모의 잠금은 그대로다).
    global _lock, _probe_lock
    _lock = threading.Lock()
    _probe_lock = threading.Lock()
    for fd, _count in _held.values():
        _close(fd)
    _held.clear()


os.register_at_fork(after_in_child=_after_fork_in_child)
