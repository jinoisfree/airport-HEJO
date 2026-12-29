"""자료 복원 때 표시한 차례만 건너뛴다. 평소 재시작의 늦은 실행은 그대로 둔다."""

from __future__ import annotations

import logging

from ..clock import format_ts, parse_ts
from ..constants import HEAD_TIMEZONE
from .book import Book
from .timing import next_due

log = logging.getLogger("hejo_app")


def recover(book: Book, key: str) -> None:
    """복원 시각과 겹친 마지막 신호가 60초 안의 다음 차례에도 쓰이지 않게 소비 시각을 함께 남긴다."""
    with book.store.txn():
        row = book.by_key(key)
        if row and row.draft and "restored_at" in row.draft:
            draft = dict(row.draft)
            restored = draft.pop("restored_at")
            try:
                after = next_due(parse_ts(restored), draft["schedule"], draft.get("timezone") or HEAD_TIMEZONE)
            except (KeyError, TypeError, ValueError, RuntimeError, OverflowError) as exc:
                # 계산할 수 없는 신호는 표식을 남겨 전달하지 않는다. 다음 기동 때 같은 기준으로 다시 시도한다.
                log.warning("신호 예약 복원 보류(예약 %s): %s", row.job_id, type(exc).__name__)
                return
            due = format_ts(after) if after else None
            draft["consumed_at"] = restored
            draft.pop("supplement", None)
            if draft.get("first"):
                draft["first"] = due
            if due is None and row.state != "ready":
                draft["hold"] = True  # 이미 지난 한 번짜리를 다시 만들거나 켜지 않는다.
            book.update(row.key, draft=draft, due=due)
