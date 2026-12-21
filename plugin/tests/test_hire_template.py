"""고용 템플릿(REQ-HEAD-15): `meta` 값의 읽기·쓰기와 고용 때 쓸 복제 원본 결정."""

from __future__ import annotations

import pytest

from fake_hermes import FakeHermes
from harness import TestClock
from hejo_app import hire_template
from hejo_app.errors import ApiError
from hejo_app.hermes_admin import HermesAdminAdapter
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


def test_unset_creates_reuses_and_recreates_without_clone_source(store, fake_gateway, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    known = fake_gateway.profiles
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    assert fake_gateway.calls_of("profiles.create") == [{"name": "hejo-hire"}]
    del known["hejo-hire"]
    assert hire_template.resolve_source(store, admin, known, set()) == ("hejo-hire", None)
    assert fake_gateway.calls_of("profiles.create") == [{"name": "hejo-hire"}] * 2
    assert hire_template.get(store) == ""
    assert fake_gateway.violations == []


@pytest.mark.parametrize("name", ["hejo-hire", "hejo-memory"])
@pytest.mark.parametrize("exists", [True, False])
def test_internal_conflict_never_claims_or_creates(name, exists):
    admin = FakeHermes()
    known = {name} if exists else set()
    assert hire_template.ensure_internal(admin, name, known, {name}) == (False, "internal_profile_unavailable")
    assert not admin.calls_of("create_profile")


def test_only_dedicated_names_can_be_created():
    admin = FakeHermes()
    assert hire_template.ensure_internal(admin, "employee", set(), set()) == (False, "internal_profile_unavailable")
    assert not admin.calls_of("create_profile")


def test_auto_failure_uses_default_without_persisting_fallback(store):
    admin = FakeHermes()
    admin.unavailable = True
    assert hire_template.resolve_source(store, admin, {"default"}, set()) == ("default", "internal_profile_unavailable")
    assert hire_template.get(store) == ""
    admin.unavailable = False
    assert hire_template.resolve_source(store, admin, {"default"}, set()) == ("hejo-hire", None)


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
