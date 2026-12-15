"""고용 템플릿(REQ-HEAD-15): 새 직원을 만들 때 복제할 원본 프로필 이름을 `meta`에 두고, 고용 때 쓸 복제 원본을 정한다.

이 모듈은 자기 값의 읽기·쓰기와 복제 원본 결정만 한다. Hermes를 부르지 않고, 다른 역할과의 겹침 판정은 `service`가 한다.
"""

from __future__ import annotations

from collections.abc import Collection

from . import errors
from .constants import HIRE_TEMPLATE_META_KEY
from .store import Store

DEFAULT_SOURCE = "default"


def get(store: Store) -> str:
    """저장된 고용 템플릿 프로필 이름. 없거나 빈 값이면 ""."""
    value = store.scalar("SELECT value FROM meta WHERE key = ?", (HIRE_TEMPLATE_META_KEY,), default="")
    return str(value or "")


def put(store: Store, profile: str) -> None:
    """고용 템플릿을 저장한다. ""이면 키를 지워 미지정으로 돌린다."""
    with store.txn():
        if profile:
            store.run(
                "INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (HIRE_TEMPLATE_META_KEY, profile),
            )
        else:
            store.run("DELETE FROM meta WHERE key = ?", (HIRE_TEMPLATE_META_KEY,))


def clone_source(store: Store, known: Collection[str]) -> str:
    """고용 때 쓸 복제 원본. 미지정이면 기본 프로필, 지정됐는데 Hermes에 없으면 409(기본 프로필로 대신 복제하지 않는다)."""
    profile = get(store)
    if not profile:
        return DEFAULT_SOURCE
    if profile not in known:
        raise errors.hire_template_missing(profile)
    return profile
