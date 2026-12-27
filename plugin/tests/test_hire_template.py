"""고용 템플릿(REQ-HEAD-15): `meta` 값의 읽기·쓰기와 고용 때 쓸 복제 원본 결정."""

from __future__ import annotations

import pytest

from fake_hermes import FakeHermes
from harness import TestClock
from hejo_app import hermes_admin, hire_template
from hejo_app.errors import ApiError
from hejo_app.hermes_admin import HermesAdminAdapter
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.store import Store


@pytest.fixture
def store(tmp_path):
    db = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    yield db
    db.close()


def test_get_defaults_to_empty(store):
    assert hire_template.get(store) == ""


def test_put_get_round_trip_and_clear(store):
    hire_template.put(store, "hire-base")
    assert hire_template.get(store) == "hire-base"
    hire_template.put(store, "other-base")
    assert hire_template.get(store) == "other-base"
    hire_template.put(store, "")
    assert hire_template.get(store) == ""


def test_unset_clones_default_with_own_soul_and_blanks_before_every_hire(store, fake_gateway, gateway_pool, monkeypatch):
    commands = []
    monkeypatch.setattr(hermes_admin, "_memory_command", lambda *args: commands.append(args))
    admin = HermesAdminAdapter(gateway_pool)
    known = fake_gateway.profiles
    fake_gateway.toolsets["default"]["hejo_head"] = True
    blanked = [("hejo-hire", "reset", "--yes"), ("hejo-hire", "off")]
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    created, = fake_gateway.calls_of("profiles.create")
    assert created.pop("soul").strip()  # 주지 않으면 기본 직원의 성격이 그대로 복제된다
    assert created == {"name": "hejo-hire", "clone_from": "default"}
    assert commands == blanked
    assert fake_gateway.toolsets["hejo-hire"] == {"terminal": True, "web": False, "hejo_head": False}
    assert fake_gateway.toolsets["default"]["hejo_head"] is True
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    assert len(fake_gateway.calls_of("profiles.create")) == 1 and commands == blanked * 2
    del known["hejo-hire"]
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    assert len(fake_gateway.calls_of("profiles.create")) == 2 and commands == blanked * 3
    assert hire_template.get(store) == ""
    assert fake_gateway.violations == []


def test_memory_profile_is_blanked_until_it_succeeds_once():
    admin = FakeHermes()
    ready, failed = (True, None), (False, "internal_profile_unavailable")
    admin.blank_error = HermesError("비우지 못함")
    for _ in range(2):  # 만든 뒤 비우지 못한 것이 다음에 '이미 있는 이름'으로 통과하지 않는다
        assert hire_template.ensure_internal(admin, "hejo-memory", admin.profiles, set()) == failed
    admin.blank_error = None
    for _ in range(2):
        assert hire_template.ensure_internal(admin, "hejo-memory", admin.profiles, set()) == ready
    assert len(admin.calls_of("create_profile")) == len(admin.calls_of("blank_profile")) == 1


def test_recreated_memory_profile_is_blanked_again():
    """다시 만든 것은 기본 직원을 새로 복제한 것이다. 앞에서 비운 기록으로 통과하면 기본 직원의 기억을 가진 채 쓰인다."""
    admin = FakeHermes()
    assert hire_template.ensure_internal(admin, "hejo-memory", admin.profiles, set()) == (True, None)
    del admin.profiles["hejo-memory"]
    admin.blank_error = HermesError("비우지 못함")
    for _ in range(2):
        assert hire_template.ensure_internal(admin, "hejo-memory", admin.profiles, set()) == (False, "internal_profile_unavailable")
    admin.blank_error = None
    assert hire_template.ensure_internal(admin, "hejo-memory", admin.profiles, set()) == (True, None)
    assert len(admin.calls_of("blank_profile")) == 2


@pytest.mark.parametrize("name", ["hejo-hire", "hejo-memory"])
@pytest.mark.parametrize("exists", [True, False])
def test_internal_conflict_never_claims_creates_or_blanks(name, exists):
    admin = FakeHermes()
    if exists:
        admin.add_profile(name, name)
    assert hire_template.ensure_internal(admin, name, admin.profiles, {name}) == (False, "internal_profile_unavailable")
    assert not admin.calls_of("create_profile") and not admin.calls_of("blank_profile")


def test_only_dedicated_names_can_be_created():
    admin = FakeHermes()
    assert hire_template.ensure_internal(admin, "employee", set(), set()) == (False, "internal_profile_unavailable")
    assert not admin.calls_of("create_profile") and not admin.calls_of("blank_profile")


@pytest.mark.parametrize("broken", ["create", "blank", "conflict"])
def test_unprepared_source_stops_the_hire_instead_of_cloning_default(store, broken):
    admin = FakeHermes()
    admin.unavailable = broken == "create"
    admin.blank_error = HermesUnavailable("비공개 오류") if broken == "blank" else None
    conflicts = {"hejo-hire"} if broken == "conflict" else set()
    with pytest.raises(ApiError) as caught:
        hire_template.resolve_source(store, admin, admin.profiles, conflicts)
    assert (caught.value.status, caught.value.code, caught.value.message) == (
        502, "hermes_error", "새 직원의 원본을 준비하지 못해 고용하지 않았어요. 잠시 뒤 다시 하거나 설정에서 고용 템플릿을 고르세요.")
    assert hire_template.get(store) == ""
    admin.unavailable, admin.blank_error = False, None
    assert hire_template.resolve_source(store, admin, admin.profiles, set()) == ("hejo-hire", None)


def test_clone_source_set_and_known(store):
    admin = FakeHermes()
    hire_template.put(store, "hire-base")
    assert hire_template.resolve_source(store, admin, ["default", "hire-base"], set()) == ("hire-base", None)
    assert not admin.calls_of("create_profile")


def test_clone_source_set_but_missing_refuses_without_fallback(store):
    admin = FakeHermes()
    hire_template.put(store, "hire-base")
    with pytest.raises(ApiError) as caught:
        hire_template.resolve_source(store, admin, {"default", "atlas"}, set())
    assert (caught.value.status, caught.value.code) == (409, "hire_template_missing")
    assert hire_template.get(store) == "hire-base"  # 저장 값은 그대로
    assert not admin.calls_of("create_profile")
