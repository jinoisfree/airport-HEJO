"""시간 출처. 시험이 주입할 수 있게 `Clock`으로 분리한다. API 시각은 초 단위 UTC ISO-8601(`...Z`)이다."""

from __future__ import annotations

import time
from datetime import datetime, timedelta, timezone
from typing import Protocol


class Clock(Protocol):
    def now(self) -> datetime: ...


class SystemClock:
    def now(self) -> datetime:
        return datetime.now(timezone.utc)


def format_ts(value: datetime) -> str:
    return value.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_ts(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def local_date(value: datetime, utc_offset_minutes: int) -> str:
    """`utc_offset_minutes` 기준 달력 날짜(YYYY-MM-DD)."""
    return (value.astimezone(timezone.utc) + timedelta(minutes=utc_offset_minutes)).strftime("%Y-%m-%d")


__all__ = ["Clock", "SystemClock", "format_ts", "parse_ts", "local_date", "time"]
