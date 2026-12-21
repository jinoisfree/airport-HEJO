"""`GET`·`PUT /head/proactive`(먼저 말 걸기 설정과 상태, 계약 5절 **HeadProactive**·6절 **먼저 말 걸기**)의 입력 검증과 응답 모양.

SQL을 쓰지 않는다(저장은 `head/memory_store.py`). 본문·설정 값을 로그에 남기지 않는다.
"""

from __future__ import annotations

import re
from typing import Any, Callable

from .. import errors
from ..clock import Clock, in_zone
from ..constants import HEAD_TIMEZONE, HEAD_WAKE_DAILY_LIMIT_MAX
from .types import MemoryStoreP

_VALUE_KEYS = ("enabled", "daily_limit", "quiet_start", "quiet_end")
_ALLOWED_KEYS = ("revision",) + _VALUE_KEYS
_TIME_RE = re.compile(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]")

Hold = Callable[[], "str | None"]


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _invalid(message: str, field: str) -> errors.ApiError:
    # 값 키가 하나도 없을 때도 `details.field`를 싣는다(빈 문자열, `PATCH /head/memory`의 빈 본문과 같은 관례)
    return errors.ApiError(400, "invalid_request", message, {"field": field})


def parse_proactive_put(body: Any) -> tuple[int, dict[str, Any]]:
    """`PUT /head/proactive` 본문 → (revision, 바꿀 값). 틀리면 `400 invalid_request`(`details.field`)."""
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    for key in body:
        if key not in _ALLOWED_KEYS:
            raise _invalid(f"알 수 없는 필드입니다: {key}", key)
    revision = body.get("revision")
    if not _is_int(revision) or revision < 0:
        raise _invalid("revision은 0 이상의 정수여야 합니다.", "revision")
    changes = {k: body[k] for k in _VALUE_KEYS if k in body}
    if not changes:
        raise _invalid("enabled, daily_limit, quiet_start, quiet_end 중 하나 이상이 필요합니다.", "")
    if "enabled" in changes and not isinstance(changes["enabled"], bool):
        raise _invalid("enabled는 true 또는 false여야 합니다.", "enabled")
    if "daily_limit" in changes:
        limit = changes["daily_limit"]
        if not _is_int(limit) or not 0 <= limit <= HEAD_WAKE_DAILY_LIMIT_MAX:
            raise _invalid(f"daily_limit은 0~{HEAD_WAKE_DAILY_LIMIT_MAX}의 정수여야 합니다.", "daily_limit")
    for key in ("quiet_start", "quiet_end"):
        if key in changes and (not isinstance(changes[key], str) or not _TIME_RE.fullmatch(changes[key])):
            raise _invalid(f"{key}는 HH:MM(00:00~23:59) 형식이어야 합니다.", key)
    return revision, changes


class ProactiveApi:
    """`mem`은 헤드 기억 저장소, `clock`은 오늘(`HEAD_TIMEZONE` 날짜)을 정하는 시계, `hold`는 깨우기 보류 까닭
    (`"guard_unavailable"`·`"retry_wait"`·`None`)을 돌려주는 함수다(없으면 항상 `None`)."""

    def __init__(self, mem: MemoryStoreP, clock: Clock, hold: Hold | None = None):
        self.mem, self.clock, self.hold = mem, clock, hold

    def _today(self) -> str:
        return in_zone(self.clock.now(), HEAD_TIMEZONE).strftime("%Y-%m-%d")

    def get(self) -> dict:
        """HeadProactive 모양(키 순서는 계약 예시 그대로)."""
        s = self.mem.proactive_settings()
        return {
            "revision": int(s.revision), "enabled": bool(s.enabled), "daily_limit": int(s.daily_limit),
            "quiet_start": s.quiet_start, "quiet_end": s.quiet_end, "sent_today": int(self.mem.wake_day(self._today())),
            "hold": self.hold() if self.hold is not None else None,
        }

    def put(self, body: Any) -> dict:
        """검증을 모두 마친 뒤에만 저장한다(실패한 요청은 저장값을 바꾸지 않는다). 판이 다르면 저장소가 `409 revision_conflict`."""
        revision, changes = parse_proactive_put(body)
        self.mem.save_proactive_settings(revision, **changes)
        return self.get()
