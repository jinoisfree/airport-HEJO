"""계약 9.3절: 한 직원의 Hermes 세션이 아직 보지 못한 다른 발화를 `context_block`으로 앞에 붙인다.

최대 글자 수는 계약 상수 `CONTEXT_ATTACH_MAX_CHARS`(constants.py) 하나에서만 정의한다.
"""

from __future__ import annotations

import json
import re
import sqlite3
from dataclasses import dataclass, field

from .constants import CONTEXT_ATTACH_MAX_CHARS
from .ids import PREFIXES
from .schedules.book import result_messages
from .store import Store

USER_LABEL = "사용자"
_WHITESPACE_LINE = re.compile(r"\s*\n\s*")


@dataclass
class ContextPlan:
    block: str | None
    seen_ids: set[str] = field(default_factory=set)  # 이번 턴을 시작할 때 맥락 후보로 본 메시지 id


def _sent_to(row: sqlite3.Row, profile: str) -> bool:
    return bool(row["recipients"]) and profile in json.loads(row["recipients"])


def _outside_turns(store: Store, topic_id: str) -> set[str]:
    """이 세션의 차례가 쓰지 않은 본인 글의 id: 다른 세션에서 끝난 예약 결과와, Hermes를 부르지 않고 남긴 정해진 글."""
    return result_messages(store, topic_id) | {r["reply_message_id"] for r in store.all(
        f"SELECT reply_message_id FROM deliveries WHERE topic_id = ? AND head_wake GLOB '{PREFIXES['note']}*'", (topic_id,))}


def _unseen(row: sqlite3.Row, profile: str, own_message_id: str, outside: set[str]) -> bool:
    """이 세션 안에 없는 발화인가. 깨우기 전달은 앞서 남긴 글을 기준 글로 삼으므로 `outside`를 기준 글보다 먼저 본다."""
    if row["id"] in outside:
        return True
    return (row["id"] != own_message_id and row["author_profile"] != profile
            and not (row["author_kind"] == "user" and _sent_to(row, profile)))


def _line(row: sqlite3.Row) -> str:
    author = USER_LABEL if row["author_kind"] == "user" else row["author_profile"]
    return f"{author}: {_WHITESPACE_LINE.sub(' ', row['text']).strip()}"


def plan_context(store: Store, topic_id: str, profile: str, last_seen_seq: int, own_message_id: str) -> ContextPlan:
    """(주제, 직원) 세션의 `last_seen_seq`보다 `seq`가 큰, 작성자가 수신자 본인이 아닌 완료 메시지를 모은다.

    포함: 다른 직원의 답, 이 직원에게 보내지 않은 사용자 메시지. 제외: 이번 전달의 사용자 메시지, 이 직원이 쓴 답,
    이 직원이 받았던 사용자 메시지(이미 그 세션 안에 있다), 완료되지 않은 답. 예약 결과와 정해진 글은 이 세션의 차례가 쓴 글이 아니므로
    본인 글이어도 넣는다.
    """
    rows = store.all(
        "SELECT * FROM messages WHERE topic_id = ? AND seq > ? AND state = 'completed' ORDER BY seq",
        (topic_id, last_seen_seq),
    )
    outside = _outside_turns(store, topic_id)
    candidates = [r for r in rows if _unseen(r, profile, own_message_id, outside) and r["text"].strip()]
    seen = {r["id"] for r in candidates}
    if not candidates:
        return ContextPlan(block=None, seen_ids=seen)
    lines = [_line(r) for r in candidates]
    # 블록 전체가 한도를 넘으면 오래된 발화부터 통째로 버린다.
    while len(lines) > 1 and len("\n".join(lines)) > CONTEXT_ATTACH_MAX_CHARS:
        lines.pop(0)
    block = "\n".join(lines)
    if len(block) > CONTEXT_ATTACH_MAX_CHARS:  # 가장 최근 발화 하나가 혼자 넘으면 앞에서부터 한도만큼만 남긴다
        block = block[:CONTEXT_ATTACH_MAX_CHARS]
    return ContextPlan(block=block, seen_ids=seen)


def next_last_seen_seq(
    store: Store, topic_id: str, profile: str, old_last_seen: int, own_message_id: str, reply_seq: int, plan: ContextPlan
) -> int:
    """전달이 끝난 뒤의 `last_seen_seq`. 보통은 그 직원 답의 `seq`다(계약 9.3절).

    다만 이번 턴이 도는 동안 끝난(또는 아직 도는) 다른 사람의 발화가 `reply_seq`보다 앞선 `seq`에 있으면 이 세션은
    그것을 못 봤으므로, 그 가운데 가장 앞선 것의 바로 앞까지만 올려 다음 전달에서 맥락으로 붙게 한다.
    """
    rows = store.all(
        "SELECT * FROM messages WHERE topic_id = ? AND seq > ? AND seq < ? AND state IN ('completed','streaming') ORDER BY seq",
        (topic_id, old_last_seen, reply_seq),
    )
    outside = _outside_turns(store, topic_id)
    for r in rows:
        if r["id"] in plan.seen_ids or not _unseen(r, profile, own_message_id, outside):
            continue
        if r["state"] == "completed" and not r["text"].strip():
            continue  # 본문 없는 완료 메시지는 맥락으로 붙지 않으므로 막지 않는다
        return max(old_last_seen, r["seq"] - 1)
    return max(old_last_seen, reply_seq)
