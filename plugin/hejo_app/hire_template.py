"""고용 템플릿 설정과 복제 원본 결정, 미지정 내부 역할의 전용 프로필 확보."""

from __future__ import annotations

from collections.abc import Collection

from . import errors
from .constants import HIRE_PROFILE, HIRE_TEMPLATE_META_KEY, MEMORY_PROFILE
from .runner import HermesAdmin, HermesError, HermesUnavailable
from .store import Store

_UNAVAILABLE = "internal_profile_unavailable"
_SOUL = "맡은 일을 정확하고 간결하게 처리합니다. 모르는 것은 모른다고 말합니다.\n"  # 기본 직원의 성격 대신 두는 글


def get(store: Store) -> str:
    """저장된 고용 템플릿 프로필 이름. 없거나 빈 값이면 ""."""
    value = store.scalar("SELECT value FROM meta WHERE key = ?", (HIRE_TEMPLATE_META_KEY,), default="")
    return str(value or "")


def source(store: Store) -> str:
    """확인에 보일 복제 원본. 전용 프로필 준비는 고용할 때만 한다."""
    return get(store) or HIRE_PROFILE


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
    """다른 역할과 겹치지 않는 전용 이름만 쓴다. 없으면 기본 직원을 복제하고(플러그인으로 연결한 모델까지 따라온다) 기억과 담당 전용 도구를 비운다.

    고용 원본은 부를 때마다, 정리 담당은 이 서버에서 아직 비우지 못했을 때만 비운다."""
    if name not in (HIRE_PROFILE, MEMORY_PROFILE) or name in conflicts:
        return False, _UNAVAILABLE
    try:
        if name not in known:
            admin.blanked.discard(name)  # 새로 복제한 것에는 기본 직원의 기억이 들어 있다
            admin.create_profile(name, description=None, clone_from="default", soul=_SOUL)
        if name == HIRE_PROFILE or name not in admin.blanked:
            admin.blank_profile(name)
    except (HermesError, HermesUnavailable):
        return False, _UNAVAILABLE
    return True, None


def resolve_source(
    store: Store, admin: HermesAdmin, known: Collection[str], conflicts: Collection[str], *, expected_source: str | None = None,
) -> str:
    """명시한 원본이 사라졌으면 409, 전용 원본을 준비하지 못하면 502다. 기본 직원을 대신 복제하지 않는다."""
    profile = get(store)
    # 직원 목록을 기다리는 동안 바뀐 원본은 준비하거나 복제하지 않는다.
    if expected_source is not None and expected_source != (profile or HIRE_PROFILE):
        raise errors.setting_conflict("복제할 프로필이 바뀌었습니다. 고용을 다시 요청해 주세요.")
    if profile:
        if profile not in known:
            raise errors.hire_template_missing(profile)
        return profile
    available, _ = ensure_internal(admin, HIRE_PROFILE, known, conflicts)
    if not available:
        raise errors.hermes_error("새 직원의 원본을 준비하지 못해 고용하지 않았어요. 잠시 뒤 다시 하거나 설정에서 고용 템플릿을 고르세요.")
    return HIRE_PROFILE
