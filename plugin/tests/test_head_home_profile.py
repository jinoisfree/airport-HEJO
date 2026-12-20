"""헤드 도구의 프로필 대조: 공유 게이트웨이(프로세스 홈 = 루트)에서 요청 범위 홈으로 대조한다."""

import sys
from types import SimpleNamespace

import pytest

from hejo_app import adapter
from hejo_app.runner import HermesUnavailable


@pytest.fixture
def homes(hermes_home, monkeypatch):
    root = hermes_home.resolve()
    head = root / "profiles" / "chief"
    other = root / "profiles" / "other"
    head.mkdir(parents=True)
    other.mkdir(parents=True)
    state = SimpleNamespace(scoped=head, process=root)
    import re
    constants = SimpleNamespace(get_hermes_home=lambda: state.scoped, get_process_hermes_home=lambda: state.process,
                                get_default_hermes_root=lambda: root, PROFILE_ID_RE=re.compile("[a-z]+$"))
    monkeypatch.setitem(sys.modules, "hermes_constants", constants)
    return state, root, head, other


def test_shared_gateway_uses_request_scope(homes):
    state, root, head, other = homes
    assert adapter.head_home_profile() == "chief"
    # 이전 판정은 공유 게이트웨이에서 항상 루트를 보아 헤드 프로필과 맞지 않았다.
    assert adapter.studio_home_profile() == "default"
    state.process = head
    assert adapter.head_home_profile() == "chief"


def test_other_profile_process_is_refused(homes):
    state, root, head, other = homes
    state.process = other
    with pytest.raises(HermesUnavailable):
        adapter.head_home_profile()
    state.scoped = root / "elsewhere"
    state.scoped.mkdir()
    state.process = root
    with pytest.raises(HermesUnavailable):
        adapter.head_home_profile()
