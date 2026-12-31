"""주제마다 읽은 자리와 새 글(계약 6절 `GET /unread-topics`·`POST /topics/{topic_id}/read`, 10절 **읽은 자리**).

`topic_reads`에 닿는 모듈은 여기뿐이다. 표 만들기와 첫 채우기만 `store.py`가 한다."""

from __future__ import annotations

from typing import Any, Callable

from .constants import FINANCE_PROJECT_KIND
from .push.rules import SILENT_MAX_BYTES, silent
from .store import Store


def unread_topics(store: Store, sms_cards: Callable[[str], list[Any]]) -> list[dict[str, Any]]:
    """새 글이 있는 주제와 그 마지막 새 글의 순번. 읽은 자리 뒤의 글만 한 번 훑는다. `sms_cards`는 전달에 붙은 문자 카드를 준다."""
    # 침묵 표시인지만 알면 되므로 본문은 표시보다 길다는 것이 드러날 만큼만, 카드는 있는지만 읽는다.
    rows = store.all(
        "SELECT t.id AS topic_id, t.project_id, m.seq, m.author_kind, m.state, m.delivery_id, substr(m.text, 1, ?) AS text, "
        "CASE WHEN m.card IS NOT NULL THEN 1 END AS card "
        "FROM topics t JOIN projects p ON p.id = t.project_id LEFT JOIN topic_reads r ON r.topic_id = t.id "
        # SQLite가 글 전체부터 훑지 않고 주제별 읽은 자리 다음부터 (topic_id, seq) 색인을 타게 한다.
        "CROSS JOIN messages m ON m.topic_id = t.id AND m.seq > COALESCE(r.read_seq, 0) "
        "WHERE t.archived = 0 AND p.kind <> ? "
        "AND m.author_kind = 'agent' AND m.state = 'completed' AND m.reply_part_of IS NULL "
        "ORDER BY t.seq, m.seq", (SILENT_MAX_BYTES + 1, FINANCE_PROJECT_KIND))
    found: dict[str, dict[str, Any]] = {}
    for row in rows:
        # 문자 카드는 다른 표에 있어 표시뿐인 글일 때만 찾는다.
        if not silent(dict(row)) or (row["delivery_id"] and sms_cards(row["delivery_id"])):
            found[row["topic_id"]] = {"topic_id": row["topic_id"], "project_id": row["project_id"], "seq": row["seq"]}
    return list(found.values())


def mark_read(store: Store, topic_id: str, seq: int) -> int:
    """읽은 자리를 `seq`까지 앞으로만 옮기고 저장된 값을 돌려준다. 글이 없는 주제는 0이고 행을 만들지 않는다."""
    with store.txn():
        last = store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id = ?", (topic_id,), default=0)
        if not last:
            return 0
        store.run(
            "INSERT INTO topic_reads(topic_id, read_seq) VALUES (?, ?) "
            "ON CONFLICT(topic_id) DO UPDATE SET read_seq = excluded.read_seq WHERE excluded.read_seq > read_seq",
            (topic_id, min(seq, last)))
        return store.scalar("SELECT read_seq FROM topic_reads WHERE topic_id = ?", (topic_id,))
