"""Hermes 학습 알림. 현재 헤드의 HEJO 세션으로 출처를 확인한다."""

from __future__ import annotations

import logging
from threading import Lock
from typing import TYPE_CHECKING, Callable

from ..runner import HermesAdmin

if TYPE_CHECKING:
    from . import Head

log = logging.getLogger("hejo_app")


class Learning:
    def __init__(self, head: Head):
        self._head = head
        # 압축된 세션이 개발팀장의 것이면 그 읽은 곳을 비우는 함수(프로필, 세션, 옛 세션). 조립이 넣어 준다(개발실을 import하지 않는다)
        self.lead: Callable[[str, str | None, str | None], None] | None = None
        self._lock = Lock()
        self._new: set[tuple[str, str]] = set()
        self._compacted: set[str] = set()

    def _session(self, profile: str, session_id: str | None):
        if isinstance(session_id, str) and session_id.strip():
            return self._head.mem.head_session(profile, session_id)
        return None

    def on_compaction(self, profile: str, session_id: str | None, old_session_id: str | None = None) -> None:
        if self.lead is not None:
            try:
                self.lead(profile, session_id, old_session_id)  # 다른 연결로 쓰므로 아래 트랜잭션 밖에서 부른다
            except Exception as exc:  # noqa: BLE001 - 헤드의 압축 처리를 막지 않는다
                log.warning("개발팀장이 읽은 곳을 비우지 못했습니다: %s", type(exc).__name__)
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
