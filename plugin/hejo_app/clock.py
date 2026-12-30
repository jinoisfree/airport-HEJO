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


def in_zone(value: datetime, name: str) -> datetime:
    """`name` 시간대(IANA 이름)의 현지 시각. 시간대 자료가 없는 환경에서는 고정 +9시간(한국 시간)으로 대신한다."""
    try:
        from zoneinfo import ZoneInfo

        return value.astimezone(ZoneInfo(name))
    except Exception:  # noqa: BLE001 - tzdata가 없는 환경
        return value.astimezone(timezone(timedelta(hours=9)))


def next_daily(now: datetime, at: str, zone: str) -> datetime:
    """`zone`(IANA 이름)에서 `now` 뒤에 처음 오는 `at`(HH:MM). 오늘 그 시각이 지났거나 바로 지금이면 내일이다."""
    if now.utcoffset() is None:
        raise ValueError("현재 시각에 시간대가 필요합니다.")
    local = in_zone(now, zone)
    hour, minute = map(int, at.split(":"))
    today = local.replace(hour=hour, minute=minute, second=0, microsecond=0)
    return today if today > local else today + timedelta(days=1)


def next_cron(now: datetime, expression: str, zone: str) -> datetime:
    """Hermes와 같이 현지 벽시계에서 다섯 칸을 맞추고, 실제로도 `now`보다 뒤인 시각을 고른다."""
    from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

    if now.utcoffset() is None:
        raise ValueError("현재 시각에 시간대가 필요합니다.")
    if len(expression.split()) != 5:
        raise ValueError("cron식은 다섯 칸이어야 합니다.")
    try:
        tz = ZoneInfo(zone)
    except ZoneInfoNotFoundError:
        raise ValueError("예약 시간대를 찾을 수 없습니다.") from None
    try:
        from croniter import croniter
    except ImportError as exc:
        raise RuntimeError("croniter가 없어 예약 시각을 계산할 수 없습니다.") from exc

    wall = now.astimezone(tz).replace(tzinfo=None)
    candidate = croniter(expression, wall).get_next(datetime)
    # 서머타임이 끝나는 날에는 같은 현지 시각이 두 번 온다.
    for fold in (0, 1):
        at = candidate.replace(tzinfo=tz, fold=fold)
        if at.timestamp() > now.timestamp():
            return at
    raise ValueError("다음 예약 시각이 현재 시각보다 늦지 않습니다.")


def normalize_ts(text: object, zone: str) -> str | None:
    """사람이나 모델이 준 ISO-8601 시각을 API 시각(초 단위 UTC `...Z`)으로 맞춘다. 오프셋이 없으면 `zone`의 현지 시각으로 읽는다.
    날짜만 준 값(`YYYY-MM-DD`)은 그 날 0시다. 시각으로 읽을 수 없으면 `None`."""
    if not isinstance(text, str) or not text.strip():
        return None
    raw = text.strip()
    if raw.endswith(("Z", "z")):
        raw = raw[:-1] + "+00:00"
    try:
        value = datetime.fromisoformat(raw)
        if value.tzinfo is None:
            value = value.replace(tzinfo=in_zone(datetime.now(timezone.utc), zone).tzinfo)
        return format_ts(value)
    except (ValueError, OverflowError):  # UTC 변환으로 표현 가능한 연도 범위를 벗어날 수 있다.
        return None


__all__ = ["Clock", "SystemClock", "format_ts", "parse_ts", "local_date", "in_zone", "next_daily", "next_cron", "normalize_ts", "time"]
