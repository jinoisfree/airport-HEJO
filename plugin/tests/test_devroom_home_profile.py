"""개발팀장 도구의 프로필 대조와 중계(AC-25): 공유 게이트웨이(프로세스 홈 = 루트)에서 요청 범위 홈으로 대조한다.

플러그인 루트의 실제 `register(ctx)`가 등록한 처리기를 부른다. 중계 대상 런타임(`hejo_app.runtime`)은
파일 위치만 바꾼 대역이라, 어느 설치본의 런타임을 받는지와 중계에 무엇이 전달되는지를 그대로 볼 수 있다.
"""

from __future__ import annotations

import importlib.util
import json
import re
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

from finance_agent_util import ToolCtx

PLUGIN_ROOT = Path(__file__).resolve().parents[1]
ROOT_NAME = "hejo_plugin_root_for_devroom"
LEAD = "lead"
SESSION = "sess-1"
ARGS = {"op": "read", "limit": 3}

WRONG_PROFILE = {"ok": False, "error": "이 직원은 이 도구를 쓸 수 없습니다."}
NO_SESSION = {"ok": False, "error": "이 대화에서는 이 도구를 쓸 수 없습니다."}
UNAVAILABLE = {"ok": False, "error": "개발실 연결을 확인하세요."}


@pytest.fixture
def gateway(hermes_home, monkeypatch):
    """공유 게이트웨이 상태에서 시작한다: 프로세스 홈 = 루트, 요청 범위 홈 = 팀장 프로필, 런타임 = 루트 설치본."""
    root = hermes_home.resolve()
    homes = {name: root / "profiles" / name for name in (LEAD, "other")}
    for home in homes.values():
        home.mkdir(parents=True)
    state = SimpleNamespace(process=root, scoped=homes[LEAD], root=root, lead=homes[LEAD], other=homes["other"], calls=[])
    monkeypatch.setitem(sys.modules, "hermes_constants", SimpleNamespace(
        get_hermes_home=lambda: state.scoped, get_process_hermes_home=lambda: state.process,
        get_default_hermes_root=lambda: root, PROFILE_ID_RE=re.compile("[a-z]+$")))

    def relay(tool):
        return lambda profile, session, args: state.calls.append((tool, profile, session, args)) or '{"ok":true}'

    state.root_runtime = root / "plugins" / "hejo_app" / "hejo_app" / "runtime.py"
    state.own_runtime = PLUGIN_ROOT / "hejo_app" / "runtime.py"
    state.runtime = SimpleNamespace(
        __file__=str(state.root_runtime), dispatch_devroom=relay("devroom"), dispatch_studio=relay("studio"),
        dispatch_finance=relay("finance"), dispatch_head=relay("head"))
    monkeypatch.setitem(sys.modules, "hejo_app.runtime", state.runtime)

    spec = importlib.util.spec_from_file_location(ROOT_NAME, PLUGIN_ROOT / "__init__.py",
                                                  submodule_search_locations=[str(PLUGIN_ROOT)])
    module = importlib.util.module_from_spec(spec)
    sys.modules[ROOT_NAME] = module

    def register():
        ctx = ToolCtx(LEAD)
        module.register(ctx)
        return ctx.tools

    state.register = register
    try:
        spec.loader.exec_module(module)
        yield state
    finally:
        for name in [n for n in sys.modules if n == ROOT_NAME or n.startswith(ROOT_NAME + ".")]:
            del sys.modules[name]


def call(tools, name="hejo_devroom", args=ARGS, **kwargs):
    return json.loads(tools[name]["handler"](args, **(kwargs or {"session_id": SESSION})))


def test_shared_gateway_lead_call_reaches_the_relay(gateway):
    assert call(gateway.register()) == {"ok": True}
    assert gateway.calls == [("devroom", LEAD, SESSION, ARGS)]


def test_single_profile_process_still_passes(gateway):
    gateway.process = gateway.lead
    assert call(gateway.register()) == {"ok": True}
    assert gateway.calls == [("devroom", LEAD, SESSION, ARGS)]


def test_other_profile_process_is_refused(gateway):
    tools = gateway.register()
    gateway.process = gateway.other
    # 요청 범위 홈은 팀장이어도 홈을 확인하지 못한 것으로 닫는다.
    assert call(tools) == UNAVAILABLE
    # 요청 범위까지 그 프로필이면 다른 직원의 호출이다.
    gateway.scoped = gateway.other
    assert call(tools) == WRONG_PROFILE
    assert gateway.calls == []


def test_other_profile_process_does_not_register_the_tool(gateway):
    gateway.process = gateway.other
    assert "hejo_devroom" not in gateway.register()


def test_request_scope_changed_after_registration_is_refused(gateway):
    tools = gateway.register()
    for scoped in (gateway.other, gateway.root):
        gateway.scoped = scoped
        assert call(tools) == WRONG_PROFILE
    assert gateway.calls == []


def test_registration_outside_the_profile_scope_never_passes(gateway):
    """등록할 때 요청 범위가 팀장 프로필이 아니었으면, 나중 호출의 범위가 맞아도 거절한다."""
    gateway.scoped = gateway.root
    tools = gateway.register()
    gateway.scoped = gateway.lead
    assert call(tools) == WRONG_PROFILE
    assert gateway.calls == []


@pytest.mark.parametrize("session", [{"session_id": None}, {"session_id": "  "}, {"task_id": "t"}])
def test_missing_session_is_refused(gateway, session):
    assert call(gateway.register(), **session) == NO_SESSION
    assert gateway.calls == []


def test_relay_accepts_only_own_copy_or_root_install(gateway):
    tools = gateway.register()
    for path in (gateway.root_runtime, gateway.own_runtime):
        gateway.calls.clear()
        gateway.runtime.__file__ = str(path)
        assert call(tools) == {"ok": True}
        assert gateway.calls == [("devroom", LEAD, SESSION, ARGS)]
    gateway.calls.clear()
    # 다른 프로필의 사본과 루트 안의 다른 플러그인은 이 사본도 루트 설치본도 아니다.
    for path in (gateway.other / "plugins" / "hejo_app" / "hejo_app" / "runtime.py",
                 gateway.root / "plugins" / "elsewhere" / "hejo_app" / "runtime.py"):
        gateway.runtime.__file__ = str(path)
        assert call(tools) == UNAVAILABLE
    assert gateway.calls == []


def test_missing_runtime_is_unavailable(gateway, monkeypatch):
    tools = gateway.register()
    monkeypatch.delitem(sys.modules, "hejo_app.runtime")
    assert call(tools) == UNAVAILABLE


def test_studio_and_finance_keep_process_home_and_own_copy(gateway):
    """hejo_studio·hejo_finance는 이번 범위 밖이다: 프로세스 홈으로 대조하고 자기 사본의 런타임만 받는다."""
    from hejo_app.finance_tool import NOT_ALLOWED, UNAVAILABLE as FINANCE_UNAVAILABLE

    def both(tools):
        return call(tools, "hejo_studio", {"action": "list"}), call(tools, "hejo_finance", {"command": {}})

    # 공유 게이트웨이: 자기 사본의 런타임이어도 프로필 대조에서 거절된다.
    gateway.runtime.__file__ = str(gateway.own_runtime)
    assert both(gateway.register()) == ({"status": 403}, {"ok": False, "error": NOT_ALLOWED})
    # 단독 프로세스: 대조는 통과하지만 루트 설치본의 런타임은 받지 않는다.
    gateway.process = gateway.lead
    tools = gateway.register()
    gateway.runtime.__file__ = str(gateway.root_runtime)
    assert both(tools) == ({"status": 503}, {"ok": False, "error": FINANCE_UNAVAILABLE})
    assert gateway.calls == []
    gateway.runtime.__file__ = str(gateway.own_runtime)
    both(tools)
    assert [entry[:3] for entry in gateway.calls] == [("studio", LEAD, SESSION), ("finance", LEAD, SESSION)]


def test_head_tool_relay_is_unchanged(gateway):
    """hejo_head는 중계 대상 확인을 개발팀장 도구와 함께 쓴다. 받는 런타임은 전과 같다."""
    tools = gateway.register()
    command = {"command": {"action": "search", "query": "x"}}
    for path in (gateway.root_runtime, gateway.own_runtime):
        gateway.runtime.__file__ = str(path)
        assert call(tools, "hejo_head", command) == {"ok": True}
    gateway.runtime.__file__ = str(gateway.other / "plugins" / "hejo_app" / "hejo_app" / "runtime.py")
    assert call(tools, "hejo_head", command)["ok"] is False
    assert gateway.calls == [("head", LEAD, SESSION, command)] * 2
