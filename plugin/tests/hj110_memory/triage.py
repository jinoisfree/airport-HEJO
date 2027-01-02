"""검토 시점과 문맥 전달을 시험하는 순수 모형. 의미 판단은 별도 책임이다."""

from dataclasses import dataclass, field
from datetime import datetime, timedelta
from enum import Enum, auto
from typing import Literal, Sequence

from .batch import summary_due
from .review import Original


class Kind(Enum):
    DECISION = auto()
    DIRECTION = auto()
    CORRECTION = auto()
    SCHEDULE = auto()
    DEADLINE = auto()
    REMEMBER = auto()
    POSSIBLE_CONFLICT = auto()


class Usage(Enum):
    DIRECT = auto()
    TITLE = auto()
    QUOTED = auto()
    HYPOTHETICAL = auto()
    UNCERTAIN = auto()
    QUESTION = auto()


@dataclass(frozen=True)
class Cue:
    kind: Kind
    usage: Usage = Usage.DIRECT


@dataclass(frozen=True)
class Observation:
    """범위 안 직접 사용자 원문과 시험자가 부여한 발화 단서."""

    original: Original
    cues: tuple[Cue, ...] = ()


@dataclass(frozen=True)
class ReviewPlan:
    due: bool
    immediate: tuple[tuple[Original, Kind], ...]
    targets: tuple[Original, ...]
    context: tuple[Original, ...]
    meaning: Literal["unassessed"] = field(default="unassessed", init=False)


def plan_review(observations: Sequence[Observation], *, topic_id: str, reviewed_through: int,
                first_at: datetime, now: datetime, window: timedelta) -> ReviewPlan | None:
    """원문을 검토할 시점과 범위를 정한다. 커서는 이미 처리가 끝난 위치다."""
    topic = sorted(
        (row for row in observations if row.original.topic_id == topic_id),
        key=lambda row: row.original.seq,
    )
    context = tuple(row.original for row in topic)
    if len({original.seq for original in context}) != len(context):
        raise ValueError("duplicate source sequence in topic")
    pending = tuple(row for row in topic if row.original.seq > reviewed_through)
    if not pending:
        return None

    immediate = tuple(
        (row.original, kind)
        for row in pending
        for kind in dict.fromkeys(cue.kind for cue in row.cues if cue.usage is Usage.DIRECT)
    )
    return ReviewPlan(
        due=summary_due(first_at, now, window, urgent=bool(immediate)),
        immediate=immediate,
        targets=tuple(row.original for row in pending),
        context=context,
    )
