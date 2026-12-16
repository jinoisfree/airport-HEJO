"""관제실(계약 6절 **관제실**, V7.6): 헤드와 대화하는 프로젝트 행 하나(`projects.kind = 'head'`).

- 헤드를 처음 지정할 때(`PUT /head`) 하나만 만든다. 헤드가 지정돼 있는데 없으면(V7.5 DB) `GET /head`가 만든다.
- 구성원과 담당은 헤드 지정(`meta` 키 `head`가 원본, `head.scope`)을 따라 맞춘다. 헤드를 해제해도 관제실과 지난 주제는 남는다.
- 작업 폴더가 없다(`workspace_path` `""`, 폴더·Hermes 프로젝트 등록 없음, 세션은 cwd 없이 연다). 시작 때 폴더 채우기에서도 빠진다.
- 만들기·따라가기·수정 거절의 규칙은 내장 공간 공통(`builtin_space`)이다.
"""

from __future__ import annotations

from . import builtin_space
from .constants import HEAD_PROJECT_KIND, HEAD_PROJECT_META_KEY, HEAD_PROJECT_NAME
from .store import Store


def project_id(store: Store) -> str | None:
    return builtin_space.project_id(store, HEAD_PROJECT_KIND)


def ensure(store: Store) -> str:
    """관제실의 프로젝트 id. 없으면 만든다(여러 번 불러도 하나). 관제실은 작업 폴더가 없다(`workspace_path` `""`)."""
    return builtin_space.ensure(store, HEAD_PROJECT_KIND, HEAD_PROJECT_NAME, HEAD_PROJECT_META_KEY, workspace=False)


def sync(store: Store, profile: str, identity: dict | None) -> str | None:
    """관제실을 헤드 지정에 맞춘다. 지정(빈 값 아님)이면 없을 때 만들고, 해제면 있는 관제실의 구성원만 비운다.
    관제실 id(해제 상태에서 한 번도 만든 적이 없으면 `None`)."""
    found = ensure(store) if profile else project_id(store)
    if found is not None:
        builtin_space.follow(store, found, profile, identity)
    return found
