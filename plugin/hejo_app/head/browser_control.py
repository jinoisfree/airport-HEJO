"""SecureInputs의 잠금 안에서만 다루는 요청별 화면 제어권."""

import re
import secrets
from dataclasses import dataclass, field

from .secure_screen_protocol import ScreenStale

IDLE_SECONDS = 15


@dataclass
class BrowserControl:
    _owner: str | None = field(default=None, repr=False)
    _last: float = 0

    def expired(self, now: float) -> bool:
        return self._owner is not None and not self._last <= now < self._last + IDLE_SECONDS

    def verify(self, control: str | None, *, first_get: bool, now: float) -> None:
        if not isinstance(control, str) or not re.fullmatch("[0-9a-f]{64}", control):
            raise ScreenStale
        if self._owner is None and first_get:
            self._owner = control
            self._last = now
        elif self._owner is None or not secrets.compare_digest(self._owner, control):
            raise ScreenStale

    def renew(self, started: float) -> float:
        """전송 직전에도 이번 요청 시각을 검사한다. 거절되면 이전 시각으로 되돌린다."""
        previous, self._last = self._last, started
        return previous
