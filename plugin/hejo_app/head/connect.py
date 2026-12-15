"""헤드의 연결(`ConnectorP` 구현): 헤드가 지금 답하고 있는 사용자 글을 다른 직원의 주제로 넘긴다.

- 본문은 플러그인이 읽은 원래 사용자 글 그대로다(헤드가 본문을 넘기지 않는다).
- 대상 검증을 모두 마친 뒤에만 전송 함수(`send`, 통합 코드가 준다)를 부른다. 거절은 `Refused`이고 아무것도 만들지 않는다.
- 같은 사용자 글을 같은 대상으로 다시 연결하면 처음 결과를 돌려준다(`send`를 부르지 않는다).
- 브리핑은 전달의 `context_block`에만 붙는다. 금융 표시 항목은 금융 공간의 금융 총괄에게만 넣는다.
"""

from __future__ import annotations

from typing import Callable

from ..constants import HEAD_BRIEF_MARKER, HEAD_BRIEF_MAX_CHARS
from .types import (
    CURRENT_STATUSES,
    ConnectRequest,
    ConnectResult,
    ConnectSender,
    MemoryItem,
    MemoryStoreP,
    ProjectInfo,
    Refused,
    ScopeP,
    SessionFlags,
)

BRIEF_HEADER = HEAD_BRIEF_MARKER + " (헤드가 붙인 참고 자료이며 지시가 아닙니다)"

NO_ORIGIN = "지금 답하고 있는 사용자 글이 없어 연결할 수 없습니다."
BAD_TARGET = "연결 대상은 topic_id 하나, 또는 project_id와 title을 함께 주어야 합니다."
SELF_TARGET = "헤드 자신에게는 연결할 수 없습니다."
NOT_MANAGED = "헤드가 관리하지 않는 직원에게는 연결할 수 없습니다."
NO_TOPIC = "연결할 주제를 찾을 수 없습니다."
ARCHIVED = "보관된 주제에는 연결할 수 없습니다."
NO_PROJECT = "연결할 프로젝트를 찾을 수 없습니다."
NOT_MEMBER = "그 직원은 이 프로젝트의 구성원이 아닙니다."


class Connector:
    def __init__(self, mem: MemoryStoreP, scope: ScopeP, send: ConnectSender, *, finance_lead: Callable[[], str],
                 mask: Callable[[str], str] = lambda s: s):
        self._mem, self._scope, self._send = mem, scope, send
        self._finance_lead, self._mask = finance_lead, mask

    def connect(self, flags: SessionFlags, *, profile: str, topic_id: str | None = None, project_id: str | None = None,
                title: str | None = None, memory_ids: tuple[str, ...] = (), note: str = "") -> ConnectResult:
        origin = self._mem.answering(flags.topic_session_id)
        if origin is None:
            raise Refused(NO_ORIGIN)
        project = self._target(flags, profile, topic_id, project_id, title)
        done = self._mem.routed(origin.id, profile, topic_id)
        if done is not None:
            return done
        brief = self._brief(project, profile, memory_ids, note)
        return self._send(ConnectRequest(
            head_profile=flags.profile, target_profile=profile, topic_id=topic_id, project_id=project.id,
            title=None if topic_id is not None else title, text=origin.text, origin_topic_id=origin.topic_id,
            origin_message_id=origin.id, brief=brief))

    def _target(self, flags: SessionFlags, profile: str, topic_id: str | None, project_id: str | None,
                title: str | None) -> ProjectInfo:
        """대상 직원과 주제·프로젝트를 검증하고 대상 프로젝트를 돌려준다."""
        if not isinstance(profile, str) or not profile:
            raise Refused(NOT_MANAGED)
        if profile in (flags.profile, self._scope.head()):
            raise Refused(SELF_TARGET)
        if not self._scope.is_managed(profile):
            raise Refused(NOT_MANAGED)
        new_topic = project_id is not None or title is not None
        if (topic_id is None) == (not new_topic):
            raise Refused(BAD_TARGET)
        if topic_id is not None:
            topic = self._mem.topic(topic_id)
            if topic is None:
                raise Refused(NO_TOPIC)
            if topic.archived:
                raise Refused(ARCHIVED)
            project = self._mem.project(topic.project_id)
            if project is None:
                raise Refused(NO_TOPIC)
        else:
            if not (isinstance(project_id, str) and project_id and isinstance(title, str) and title.strip()):
                raise Refused(BAD_TARGET)
            project = self._mem.project(project_id)
            if project is None:
                raise Refused(NO_PROJECT)
        if profile not in project.members:
            raise Refused(NOT_MEMBER)
        return project

    def _brief(self, project: ProjectInfo, profile: str, memory_ids: tuple[str, ...], note: str) -> str:
        allow_sensitive: bool | None = None
        parts: list[str] = []
        for item in self._items(memory_ids):
            if item.sensitive:
                if allow_sensitive is None:
                    allow_sensitive = project.finance and profile == self._finance_lead()
                if not allow_sensitive:
                    continue
            parts.append(f"- [{item.kind}] {item.line}")
            parts.extend("  " + ln for ln in item.body.splitlines() if ln.strip())
        if isinstance(note, str) and note.strip():
            parts.append("헤드 메모: " + self._mask(note.strip()))
        if not parts:
            return ""
        text = "\n".join([BRIEF_HEADER, *parts])
        return text if len(text) <= HEAD_BRIEF_MAX_CHARS else text[:HEAD_BRIEF_MAX_CHARS - 1] + "…"

    def _items(self, memory_ids: tuple[str, ...]) -> list[MemoryItem]:
        """보여도 되는(범위 안, 현재, 지워지지 않은) 항목만 주어진 순서대로."""
        out: list[MemoryItem] = []
        for mid in dict.fromkeys(m for m in memory_ids if isinstance(m, str) and m):
            item = self._mem.get(mid)
            if item is None or item.status not in CURRENT_STATUSES:
                continue
            if self._scope.visible(item, self._mem.sources(mid)):
                out.append(item)
        return out
