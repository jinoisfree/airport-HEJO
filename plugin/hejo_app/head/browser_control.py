"""요청별 화면 제어권과 수동 조작 중 프로필별 도구 대기."""

import fcntl
import hashlib
import os
import re
import secrets
import stat
from dataclasses import dataclass, field
from typing import BinaryIO

from ..runner import HermesUnavailable
from .secure_screen_protocol import ScreenStale

IDLE_SECONDS = 15


class ScrollGrant:
    """호출 측이 제어권과 같은 잠금 안에서 연결·문서별 순번을 관리한다."""

    def __init__(self):
        self.connection = None
        self._target = None
        self._id = None
        self._seq = 0

    def clear(self, connection=None) -> None:
        if connection is None or connection is self.connection:
            self.connection = self._target = self._id = None
            self._seq = 0

    def frame(self, connection, target) -> dict:
        if connection is None or target is None:
            self.clear()
            return {}
        if not self.matches(connection, target):
            self.connection, self._target = connection, target
            self._id = secrets.token_hex(16)
            self._seq = 0
        return self.snapshot(connection)

    def matches(self, connection, target) -> bool:
        return self._id is not None and connection is self.connection and target == self._target

    def snapshot(self, connection) -> dict:
        if connection is None or connection is not self.connection:
            return {}
        return {"scroll_id": self._id, "scroll_seq": self._seq}

    def ident(self, connection) -> str | None:
        """표시 전용 그림에 붙일 증명 id. 순번은 화면에 반영이 확인된 것을 호출자가 붙인다."""
        if connection is None or connection is not self.connection:
            return None
        return self._id

    def consume(self, body: dict) -> None:
        token, seq = body.get("scroll_id"), body.get("scroll_seq")
        if (self._id is None or not isinstance(token, str) or not token.isascii()
                or not secrets.compare_digest(token, self._id)
                or type(seq) is not int or seq != self._seq + 1 or seq > 2147483647):
            raise ScreenStale
        self._seq = seq


@dataclass
class BrowserControl:
    _owner: str | None = field(default=None, repr=False)
    _last: float = 0
    _screen_key: str | None = None

    @property
    def claimed(self) -> bool:
        return self._owner is not None

    def expired(self, now: float) -> bool:
        return self.claimed and not self._last <= now < self._last + IDLE_SECONDS

    def remaining(self, now: float) -> float:
        return 0 if self.expired(now) else self._last + IDLE_SECONDS - now

    def verify(self, control: str | None, *, first_get: bool, now: float) -> None:
        if not isinstance(control, str) or not re.fullmatch("[0-9a-f]{64}", control):
            raise ScreenStale
        if self._owner is None and first_get:
            self._owner = control
            self._last = now
        elif self._owner is None or not secrets.compare_digest(self._owner, control):
            raise ScreenStale

    def renew(self, started: float) -> float:
        """전송 직전에도 이번 요청 시각을 검사한다. 거절된 입력만 이전 시각으로 되돌린다."""
        previous, self._last = self._last, started
        return previous

    def screen_received(self, frame: dict) -> None:
        """화면 카드의 최근 조회에서 허용한 조작 종류만 기억한다."""
        self._screen_key = None
        if frame.get("state") == "confirm" and frame.get("confirmation_id"):
            self._screen_key = "confirmation_id"
        elif "state" not in frame and frame.get("frame_id"):
            self._screen_key = "frame_id"

    def require_screen(self, key: str) -> None:
        if self._screen_key != key:
            raise ScreenStale


def _lock_file(profile: str) -> BinaryIO:
    """웹 UI와 프로필별 게이트웨이가 같은 빈 파일을 잠근다. 대기자가 있어 파일을 교체하지 않는다."""
    from ..hermes_gateway import profile_home

    if not isinstance(profile, str) or not profile.strip():
        raise ValueError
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
        folder.mkdir(mode=0o700, exist_ok=True)
        info = folder.lstat()
        if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & (0o077 if name == "browser-locks" else 0o022)):
            raise PermissionError
    path = folder / hashlib.sha256(profile.encode()).hexdigest()
    fd = os.open(path, os.O_CREAT | os.O_NOFOLLOW | os.O_RDONLY | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size):
            raise PermissionError
        return os.fdopen(fd, "rb")
    except BaseException:
        os.close(fd)
        raise


def take_browser(profile: str) -> BinaryIO:
    """반환한 파일을 닫거나 프로세스가 종료되면 제어권도 해제된다."""
    try:
        stream = _lock_file(profile)
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            stream.close()
            raise
        return stream
    except (OSError, ValueError, HermesUnavailable):
        raise ScreenStale from None


def wait_for_browser(profile: str) -> bool:
    """대기한 도구는 전 화면에 기반한 동작을 버리고 새 판단을 받도록 False를 반환한다."""
    try:
        with _lock_file(profile) as stream:
            try:
                fcntl.flock(stream, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                fcntl.flock(stream, fcntl.LOCK_SH)
                return False
            return True
    except (OSError, ValueError, HermesUnavailable):
        return False
