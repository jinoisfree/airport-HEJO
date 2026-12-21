"""Hermes 학습 알림. 현재 헤드의 HEJO 세션으로 출처를 확인한다."""

from __future__ import annotations

from threading import Lock
from typing import TYPE_CHECKING

from ..runner import HermesAdmin

if TYPE_CHECKING:
    from . import Head


class Learning:
    def __init__(self, head: Head):
        self._head = head
        self._lock = Lock()
        self._new: set[tuple[str, str]] = set()
        self._compacted: set[str] = set()

    def _session(self, profile: str, session_id: str | None):
        if isinstance(session_id, str) and session_id.strip():
            return self._head.mem.head_session(profile, session_id)
        return None

    def on_compaction(self, profile: str, session_id: str | None, old_session_id: str | None = None) -> None:
        with self._head.mem.txn():
            if not profile or profile != self._head.scope.head():
                return
            flags = self._session(profile, session_id) or self._session(profile, old_session_id)
            if flags is None:
                return
            self._head.reset_session(flags.topic_session_id)
            # 러너의 시작 확인이 뒤늦게 와서 압축 전 계획을 기록할 수 있다.
            with self._lock:
                self._compacted.add(flags.topic_session_id)

    def before_delivery(self, topic_session_id: str) -> None:
        with self._lock:
            if topic_session_id not in self._compacted:
                return
            self._compacted.remove(topic_session_id)
        self._head.reset_session(topic_session_id)

    def on_skill(self, profile: str, session_id: str | None, action: str, skill_name: str) -> None:
        if action not in ("created", "updated", "modified") or not isinstance(skill_name, str) or not skill_name.strip():
            return
        with self._head.mem.txn():
            if not profile or profile != self._head.scope.head() or not self._session(profile, session_id):
                return
            with self._lock:
                self._new.add((profile, skill_name))

    def skills(self, admin: HermesAdmin, profile: str) -> dict:
        # 공개 목록으로는 기본 제공 여부를 구분할 수 없어 비활성 항목도 포함한다.
        items = admin.list_skills(profile)
        with self._lock:
            return {"items": [
                {"name": item.name, "description": item.description, "is_new": (profile, item.name) in self._new}
                for item in items
            ]}
