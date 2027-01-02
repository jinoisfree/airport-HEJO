"""승인과 위임의 원본 상태를 헤드 기억의 주제별 기록으로 표시한다."""

from __future__ import annotations

from typing import Any

from ..clock import Clock
from ..constants import HEAD_BODY_MAX_CHARS
from .screen import mask
from .types import (
    DELEGATION_OPEN,
    DELEGATION_REPORTED,
    DELEGATION_REPORTING,
    DELEGATION_SENT,
    DELEGATION_SKIPPED,
    MemorySource,
    MemoryStoreP,
    ScopeP,
)

_LINE = "승인·인계 상태"
_NOTICE = "상태 기록이며 허락이 아님"
_RECENT_LIMIT = 10
_APPROVAL_CHOICES = {"allow_once": "한 번 허락", "allow_always_topic": "계속 허락", "deny": "거절"}
_DELEGATION_STATES = {
    DELEGATION_SENT: "보냄",
    DELEGATION_REPORTING: "보고 중",
    DELEGATION_REPORTED: "보고 끝",
    DELEGATION_SKIPPED: "보고 안 함",
}


def _status(row: dict[str, Any]) -> tuple[str, str, bool]:
    state = row["state"]
    if row["kind"] == "approval":
        if state == "pending":
            return "승인", "대기", True
        if state == "resolved":
            label = "만료" if row["resolved_by"] == "timeout" else _APPROVAL_CHOICES.get(row["choice"], "")
            return "승인", label, False
    if row["kind"] == "delegation" and state in _DELEGATION_STATES:
        if row["stopped"]:
            return "인계", "중단", False
        return "인계", _DELEGATION_STATES[state], state in DELEGATION_OPEN
    return "", "", False


def _order(row: dict[str, Any]) -> tuple[bool, str, int, int, str]:
    # 이전 중단에 실제 처리 시각이 없다면 새 시각을 꾸며 내지 않는다.
    return (bool(row["stopped"] and not row["changed_at"]), row["changed_at"] or row["created_at"],
            row["source_order"], row["seq"], row["kind"])


def _fit(entries: list[tuple[str, MemorySource, bool]]) -> tuple[str, tuple[MemorySource, ...]]:
    length = len(_NOTICE) + sum(len(line) + 1 for line, _, _ in entries)
    omitted: set[int] = set()
    omission = ""
    if length > HEAD_BODY_MAX_CHARS:
        oldest_first = sorted(range(len(entries) - 1, -1, -1), key=lambda i: entries[i][2])
        for index in oldest_first:
            omitted.add(index)
            length -= len(entries[index][0]) + 1
            omission = f"외 {len(omitted)}건 생략"
            if length + len(omission) + 1 <= HEAD_BODY_MAX_CHARS:
                break
    lines = [_NOTICE]
    sources = []
    for index, (line, source, _) in enumerate(entries):
        if index not in omitted:
            lines.append(line)
            sources.append(source)
    if omission:
        lines.append(omission)
    return "\n".join(lines), tuple(dict.fromkeys(sources))


class StatusNote:
    """원본에서 확인된 표시만 저장하며 모델이나 전달을 시작하지 않는다."""

    def __init__(self, mem: MemoryStoreP, scope: ScopeP, *, clock: Clock):
        self._mem, self._scope = mem, scope

    def refresh(self, topic_id: str) -> bool:
        mem, scope = self._mem, self._scope
        with mem.txn():
            if not scope.head():
                return False
            entries: list[tuple[str, MemorySource, bool]] = []
            source_in_scope: dict[int, bool] = {}

            def source_allowed(source: MemorySource) -> bool:
                seq = source.seq_from
                if (source.topic_id != topic_id or seq != source.seq_to or not source.profiles
                        or not all(scope.is_managed(profile) for profile in source.profiles)):
                    return False
                if seq not in source_in_scope:
                    messages = mem.source_messages(source, text=False)
                    source_in_scope[seq] = bool(messages and messages[0].author_kind == "user" and scope.in_scope(messages[0]))
                return source_in_scope[seq]

            for row in sorted(mem.status_sources(topic_id), key=_order, reverse=True):
                kind, label, waiting = _status(row)
                if not label or (len(entries) >= _RECENT_LIMIT and not waiting):
                    continue
                profile, seq = row["profile"], row["seq"]
                source = MemorySource(topic_id, seq, seq, (profile,))
                if not source_allowed(source):
                    continue
                details = [f"{kind} {label}", profile, f"등록 {row['created_at']}"]
                if row["resolved_at"]:
                    details.append(f"처리 {row['resolved_at']}")
                entries.append((mask("- " + " · ".join(details)), source, waiting))

            body, sources = _fit(entries) if entries else ("", ())
            return mem.put_status(topic_id, _LINE, body, sources, source_allowed=source_allowed)

    def rebuild(self) -> None:
        if not self._scope.head():
            return
        for topic_id in self._mem.status_topics():
            self.refresh(topic_id)
        self._mem.trim_status_receipts()
