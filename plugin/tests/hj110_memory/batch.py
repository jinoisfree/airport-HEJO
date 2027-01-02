"""HJ109 BATCH에서 떼어낸 오프라인 묶음과 읽기 위치 계산."""

from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Sequence


@dataclass(frozen=True)
class SummaryBatch:
    parts: tuple[str, ...]
    completed: int
    next_offset: int


def summary_due(first_at: datetime, now: datetime, window: timedelta, *, urgent: bool = False) -> bool:
    """범위 확인을 마친 주제의 첫 미처리 글로 묶음 시각을 계산한다."""
    return now >= first_at and (urgent or now - first_at >= window)


def summary_batch(messages: Sequence[str], *, limit: int, offset: int = 0) -> SummaryBatch:
    """순서대로 담고, 너무 긴 첫 글은 다음 호출에서 이어 읽을 위치를 돌려준다."""
    if limit <= 0:
        raise ValueError("summary character limit must be positive")
    if not 0 <= offset <= (len(messages[0]) if messages else 0):
        raise ValueError("summary offset outside message")

    parts: list[str] = []
    used = 0
    for text in messages:
        remaining = len(text) - offset
        if parts and used + remaining > limit:
            break
        part = text[offset:offset + limit]
        parts.append(part)
        if len(part) < remaining:
            return SummaryBatch(tuple(parts), len(parts) - 1, offset + len(part))
        used += remaining
        offset = 0
    return SummaryBatch(tuple(parts), len(parts), 0)
