"""내장 금융 공간(계약 6절): 금융 주제를 담는 프로젝트 행 하나(`projects.kind = 'finance'`).

- 금융 창을 처음 쓸 때(`chat_state`·`chat_assign`) 하나만 만든다. 작업 폴더는 다른 프로젝트와 같은 기본 폴더 규칙이다.
- 구성원과 담당은 금융 총괄 지정(금융 DB가 원본, `finance_lead`)을 따라 맞춘다. 일반 프로젝트 경로로는 바꾸지 못한다.
- 만들기·따라가기·수정 거절의 규칙은 내장 공간 공통(`builtin_space`)이다.
"""

from __future__ import annotations

from . import builtin_space
from .constants import FINANCE_PROJECT_KIND, FINANCE_PROJECT_META_KEY, FINANCE_PROJECT_NAME
from .store import Store


def project_id(store: Store) -> str | None:
    return builtin_space.project_id(store, FINANCE_PROJECT_KIND)


def is_finance(store: Store, project: str) -> bool:
    return builtin_space.kind_of(store, project) == FINANCE_PROJECT_KIND


def ensure(store: Store) -> str:
    """금융 공간의 프로젝트 id. 없으면 만든다(여러 번 불러도 하나)."""
    return builtin_space.ensure(store, FINANCE_PROJECT_KIND, FINANCE_PROJECT_NAME, FINANCE_PROJECT_META_KEY)


def follow_lead(store: Store, project: str, profile: str, identity: dict | None) -> bool:
    """구성원·담당을 금융 총괄 지정에 맞춘다(`builtin_space.follow`)."""
    return builtin_space.follow(store, project, profile, identity)


def session_topic(store: Store, profile: str, hermes_session_id: str) -> str | None:
    """그 직원의 Hermes 세션이 금융 공간 주제의 (주제, 직원) 세션이면 그 주제 id(도구 hejo_finance의 신원 대조)."""
    return store.scalar(
        "SELECT s.topic_id FROM topic_sessions s JOIN topics t ON t.id = s.topic_id JOIN projects p ON p.id = t.project_id "
        "WHERE s.profile = ? AND s.hermes_session_id = ? AND p.kind = ?",
        (profile, hermes_session_id, FINANCE_PROJECT_KIND),
    )
