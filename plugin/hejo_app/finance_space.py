"""내장 금융 공간(계약 6절): 금융 주제를 담는 프로젝트 행 하나(`projects.kind = 'finance'`).

- 금융 창을 처음 쓸 때(`chat_state`·`chat_assign`) 하나만 만든다. 작업 폴더는 다른 프로젝트와 같은 기본 폴더 규칙이다.
- 구성원과 담당은 금융 총괄 지정(금융 DB가 원본, `finance_lead`)을 따라 이 모듈이 맞춘다. 일반 프로젝트 경로로는 바꾸지 못한다.
"""

from __future__ import annotations

from . import errors, routing, workspace as workspace_mod
from .constants import FINANCE_PROJECT_KIND, FINANCE_PROJECT_META_KEY, FINANCE_PROJECT_NAME
from .ids import new_id
from .store import Store


def project_id(store: Store) -> str | None:
    return store.scalar("SELECT id FROM projects WHERE kind = ? ORDER BY seq LIMIT 1", (FINANCE_PROJECT_KIND,))


def is_finance(store: Store, project: str) -> bool:
    return store.scalar("SELECT kind FROM projects WHERE id = ?", (project,)) == FINANCE_PROJECT_KIND


def reject_change(row) -> None:
    """일반 프로젝트 경로의 수정·삭제·구성원·담당·고객 채널 변경은 금융 공간에 쓸 수 없다(400, 아무것도 바꾸지 않는다)."""
    if row["kind"] == FINANCE_PROJECT_KIND:
        raise errors.invalid_request("내장 금융 공간은 일반 프로젝트 경로로 바꾸거나 지울 수 없습니다.")


def ensure(store: Store) -> str:
    """금융 공간의 프로젝트 id. 없으면 만든다(여러 번 불러도 하나)."""
    with store.txn():
        found = project_id(store)
        if found is None:
            found = new_id("project")
            now = store.now_ts()
            store.run(
                "INSERT INTO projects(id, name, description, lead_profile, next_flight_no, workspace_path, kind, created_at, updated_at) "
                "VALUES (?, ?, '', NULL, 1, ?, ?, ?, ?)",
                (found, FINANCE_PROJECT_NAME, workspace_mod.create_default(store, FINANCE_PROJECT_NAME), FINANCE_PROJECT_KIND, now, now),
            )
        if store.scalar("SELECT value FROM meta WHERE key = ?", (FINANCE_PROJECT_META_KEY,)) != found:
            store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                      (FINANCE_PROJECT_META_KEY, found))
    return found


def follow_lead(store: Store, project: str, profile: str, identity: dict | None) -> bool:
    """구성원·담당을 금융 총괄 지정에 맞춘다: 지정이면 그 직원 한 명이 유일한 구성원이자 담당, 해제(빈 값)면 둘 다 비운다.

    `identity`는 그 직원의 표시 이름·역할(`Service._identity`)이다. 지정된 직원인데 `identity`가 없으면(Hermes에서 사라짐)
    새 구성원 행을 만들 수 없으므로 지금 구성원을 그대로 둔다. 바꾼 것이 있으면 참."""
    lead = store.scalar("SELECT lead_profile FROM projects WHERE id = ?", (project,))
    wanted = [profile] if profile else []
    if routing.project_members(store, project) == wanted and lead == (profile or None):
        return False
    if profile and identity is None and profile not in routing.project_members(store, project):
        return False
    now = store.now_ts()
    with store.txn():
        store.run("DELETE FROM project_members WHERE project_id = ? AND profile <> ?", (project, profile))
        if profile and identity is not None:
            store.run(
                "INSERT OR IGNORE INTO project_members(project_id, profile, display_name, role, joined_at) VALUES (?, ?, ?, ?, ?)",
                (project, profile, identity["display_name"], identity["role"], now),
            )
        store.run("UPDATE projects SET lead_profile = ?, updated_at = ? WHERE id = ?", (profile or None, now, project))
    return True


def session_topic(store: Store, profile: str, hermes_session_id: str) -> str | None:
    """그 직원의 Hermes 세션이 금융 공간 주제의 (주제, 직원) 세션이면 그 주제 id(도구 hejo_finance의 신원 대조)."""
    return store.scalar(
        "SELECT s.topic_id FROM topic_sessions s JOIN topics t ON t.id = s.topic_id JOIN projects p ON p.id = t.project_id "
        "WHERE s.profile = ? AND s.hermes_session_id = ? AND p.kind = ?",
        (profile, hermes_session_id, FINANCE_PROJECT_KIND),
    )
