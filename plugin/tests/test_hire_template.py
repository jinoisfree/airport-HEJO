"""고용 템플릿(REQ-HEAD-15): `meta` 값의 읽기·쓰기와 고용 때 쓸 복제 원본 결정."""

from __future__ import annotations

import pytest

from harness import TestClock
from hejo_app import hire_template
from hejo_app.errors import ApiError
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


def test_clone_source_unset_uses_default(store):
    assert hire_template.clone_source(store, {"default", "atlas"}) == "default"


def test_clone_source_set_and_known(store):
    hire_template.put(store, "hire-base")
    assert hire_template.clone_source(store, ["default", "hire-base"]) == "hire-base"


def test_clone_source_set_but_missing_refuses_without_fallback(store):
    hire_template.put(store, "hire-base")
    with pytest.raises(ApiError) as caught:
        hire_template.clone_source(store, {"default", "atlas"})
    assert (caught.value.status, caught.value.code) == (409, "hire_template_missing")
    assert hire_template.get(store) == "hire-base"  # 저장 값은 그대로
