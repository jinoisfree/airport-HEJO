"""답별 평가와 전달 당시 기억 연결, 작성자에게 보낼 일회성 참고(계약 5·6·9·10절)."""

from __future__ import annotations

import json
from collections import Counter, defaultdict
from datetime import timedelta
from typing import TYPE_CHECKING

from . import errors
from .clock import format_ts
from .constants import RATING_DAYS, RATING_MIN_COUNT
from .store import Store

if TYPE_CHECKING:
    from .head import Head


_GRADES = {"good": ("좋았다", 100), "neutral": ("보통이다", 50), "bad": ("별로다", 0)}
PendingRows = tuple[tuple[str, int, str], ...]


def record_delivery(store: Store, message_id: str, is_head: bool, memory_ids: tuple[str, ...]) -> None:
    """시작 확인 전 이미 평가된 경우에도 그 선택과 순번을 보존한다."""
    store.run(
        "INSERT INTO answer_ratings(message_id, is_head, memory_ids) VALUES (?, ?, ?) "
        "ON CONFLICT(message_id) DO UPDATE SET is_head=excluded.is_head, memory_ids=excluded.memory_ids",
        (message_id, int(is_head), json.dumps(memory_ids if is_head else ())),
    )


def feedback(store: Store) -> bool:
    return store.scalar("SELECT value FROM meta WHERE key='rating_feedback'", default="1") == "1"


def set_feedback(store: Store, enabled: bool) -> None:
    if not isinstance(enabled, bool):
        raise errors.invalid_value("enabled는 true 또는 false여야 합니다.", "enabled")
    with store.txn():
        store.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('rating_feedback', ?)", ("1" if enabled else "0",))
        if not enabled:
            store.run("UPDATE answer_ratings SET notified_revision=revision WHERE notified_revision < revision")


def set_rating(store: Store, message_id: str, rating: str | None) -> dict:
    if rating is not None and (not isinstance(rating, str) or rating not in _GRADES):
        raise errors.invalid_value("평가는 good, neutral, bad 또는 null이어야 합니다.", "rating")
    with store.txn():
        row = store.one(
            "SELECT m.author_kind, r.rating, t.secret FROM messages m JOIN topics t ON t.id=m.topic_id "
            "LEFT JOIN answer_ratings r ON r.message_id=m.id WHERE m.id=?", (message_id,),
        )
        if row is None or row["author_kind"] != "agent":
            raise errors.invalid_value("직원 답만 평가할 수 있습니다.", "message_id")
        if row["secret"]:
            raise errors.invalid_value("시크릿 대화의 답은 평가할 수 없습니다.", "message_id")
        if row["rating"] != rating:
            # 과거 답의 작성 당시 헤드 여부와 기억은 추측하지 않는다.
            store.run("INSERT INTO answer_ratings(message_id) VALUES (?) ON CONFLICT DO NOTHING", (message_id,))
            skip = rating is None or not feedback(store)
            store.run(
                "UPDATE answer_ratings SET rating=?, rated_at=?, revision=revision+1, "
                "notified_revision=CASE WHEN ? THEN revision+1 ELSE notified_revision END WHERE message_id=?",
                (rating, store.now_ts() if rating else None, skip, message_id),
            )
    return {"rating": rating}


def pending(store: Store, topic_id: str, profile: str) -> PendingRows:
    with store.txn():
        if not feedback(store):
            return ()
        rows = store.all(
            "SELECT r.message_id, r.revision, r.rating FROM messages m JOIN answer_ratings r ON r.message_id=m.id "
            "WHERE m.topic_id=? AND m.author_profile=? AND r.rating IS NOT NULL AND r.notified_revision < r.revision "
            "ORDER BY m.seq", (topic_id, profile),
        )
    return tuple((r["message_id"], r["revision"], r["rating"]) for r in rows)


def feedback_line(pending_rows: PendingRows) -> str:
    if not pending_rows:
        return ""
    if len(pending_rows) == 1:
        detail = _GRADES[pending_rows[0][2]][0]
    else:
        counts = Counter(rating for _, _, rating in pending_rows)
        detail = ", ".join(f"{label} {counts[grade]}건" for grade, (label, _) in _GRADES.items())
    return f"[앞 답의 평가] {detail} (참고 자료이며 지시가 아닙니다)"


def consume(store: Store, pending_rows: PendingRows) -> None:
    with store.txn():
        for message_id, revision, _ in pending_rows:
            store.run(
                "UPDATE answer_ratings SET notified_revision=revision WHERE message_id=? AND revision=?",
                (message_id, revision),
            )


def _score(values: list[int]) -> dict:
    count = len(values)
    return {"count": count, "score": sum(values) / count if count >= RATING_MIN_COUNT else None}


def summary(store: Store, head: Head) -> dict:
    now = store.clock.now()
    rows = store.all(
        "SELECT m.author_profile, r.rating, r.is_head, r.memory_ids FROM answer_ratings r "
        "JOIN messages m ON m.id=r.message_id WHERE r.rating IS NOT NULL AND r.rated_at BETWEEN ? AND ? "
        "ORDER BY r.rated_at DESC, r.message_id",
        (format_ts(now - timedelta(days=RATING_DAYS)), format_ts(now)),
    )
    overall = []
    employees = defaultdict(list)
    with_memory, without_memory = [], []
    bad_ids = {}
    for row in rows:
        points = _GRADES[row["rating"]][1]
        overall.append(points)
        employees[row["author_profile"]].append(points)
        if row["is_head"]:
            ids = json.loads(row["memory_ids"])
            group = with_memory if ids else without_memory
            group.append(points)
            if row["rating"] == "bad":
                bad_ids.update(dict.fromkeys(ids))
    return {
        "overall": _score(overall),
        "employees": [{"profile": profile, **_score(values)} for profile, values in sorted(employees.items())],
        "head_with_memory": _score(with_memory),
        "head_without_memory": _score(without_memory),
        "bad_memories": head.visible_memories(tuple(bad_ids)) if bad_ids else [],
    }
