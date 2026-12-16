"""내장 공간(계약 6절 **내장 금융 공간**·**관제실**): 서버가 만들고 구성원이 지정 역할을 따라가는 프로젝트 행.

- 종류(`projects.kind`)마다 하나뿐이다. `ensure`가 없으면 만들고(여러 번 불러도 하나) id를 `meta`에 적는다.
- 구성원과 담당은 지정 역할(금융 총괄·헤드)을 따라 `follow`가 맞춘다. 일반 프로젝트 경로로는 바꾸지 못한다(`reject_change`).
- 목록 제외(`GET /projects`)는 `KINDS`로 한다.
"""

from __future__ import annotations

from . import errors, routing, workspace as workspace_mod
from .constants import FINANCE_PROJECT_KIND, HEAD_PROJECT_KIND
from .ids import new_id
from .store import Store

KINDS = (FINANCE_PROJECT_KIND, HEAD_PROJECT_KIND)  # 내장 공간의 종류(일반 목록에 나오지 않는다)

_CHANGE_REJECTED = {
    FINANCE_PROJECT_KIND: "내장 금융 공간은 일반 프로젝트 경로로 바꾸거나 지울 수 없습니다.",
    HEAD_PROJECT_KIND: "관제실은 일반 프로젝트 경로로 바꾸거나 지울 수 없습니다.",
}


def project_id(store: Store, kind: str) -> str | None:
    return store.scalar("SELECT id FROM projects WHERE kind = ? ORDER BY seq LIMIT 1", (kind,))


def kind_of(store: Store, project: str) -> str | None:
    return store.scalar("SELECT kind FROM projects WHERE id = ?", (project,))


def reject_change(row) -> None:
    """일반 프로젝트 경로의 수정·삭제·구성원·담당·고객 채널 변경은 내장 공간에 쓸 수 없다(400, 아무것도 바꾸지 않는다)."""
    message = _CHANGE_REJECTED.get(row["kind"])
    if message is not None:
        raise errors.invalid_request(message)


def ensure(store: Store, kind: str, name: str, meta_key: str, *, workspace: bool = True) -> str:
    """그 종류의 내장 공간 프로젝트 id. 없으면 만든다(여러 번 불러도 하나). `workspace`가 거짓이면 작업 폴더 없이(`""`) 만든다
    (관제실, 계약 6절 **관제실**)."""
    with store.txn():
        found = project_id(store, kind)
        if found is None:
            found = new_id("project")
            now = store.now_ts()
            store.run(
                "INSERT INTO projects(id, name, description, lead_profile, next_flight_no, workspace_path, kind, created_at, updated_at) "
                "VALUES (?, ?, '', NULL, 1, ?, ?, ?, ?)",
                (found, name, workspace_mod.create_default(store, name) if workspace else "", kind, now, now),
            )
        if store.scalar("SELECT value FROM meta WHERE key = ?", (meta_key,)) != found:
            store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                      (meta_key, found))
    return found


def follow(store: Store, project: str, profile: str, identity: dict | None) -> bool:
    """구성원·담당을 지정 역할에 맞춘다: 지정이면 그 직원 한 명이 유일한 구성원이자 담당, 해제(빈 값)면 둘 다 비운다.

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
