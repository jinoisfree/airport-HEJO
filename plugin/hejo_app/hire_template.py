"""고용 템플릿 설정과 복제 원본 결정, 미지정 내부 역할의 전용 프로필 확보."""

from __future__ import annotations

from collections.abc import Collection

from . import errors
from .constants import HIRE_PROFILE, HIRE_TEMPLATE_META_KEY, MEMORY_PROFILE
from .runner import HermesAdmin, HermesError, HermesUnavailable
from .store import Store

DEFAULT_SOURCE = "default"
_UNAVAILABLE = "internal_profile_unavailable"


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


def ensure_internal(
    admin: HermesAdmin, name: str, known: Collection[str], conflicts: Collection[str],
) -> tuple[bool, str | None]:
    """다른 역할과 겹치지 않는 전용 이름만 재사용하거나 원본 없이 만든다."""
    if name not in (HIRE_PROFILE, MEMORY_PROFILE) or name in conflicts:
        return False, _UNAVAILABLE
    if name not in known:
        try:
            admin.create_profile(name, description=None, clone_from=None)
        except (HermesError, HermesUnavailable):
            return False, _UNAVAILABLE
    return True, None


def resolve_source(
    store: Store, admin: HermesAdmin, known: Collection[str], conflicts: Collection[str],
) -> tuple[str, str | None]:
    """명시한 원본 소실은 409다. 자동 확보에 실패한 경우에만 기본 프로필을 쓴다."""
    profile = get(store)
    if profile:
        if profile not in known:
            raise errors.hire_template_missing(profile)
        return profile, None
    available, reason = ensure_internal(admin, HIRE_PROFILE, known, conflicts)
    return (HIRE_PROFILE if available else DEFAULT_SOURCE), reason
