"""직원 도구의 프로필 대조와 통로(AC-25, 계약 1.9.1절의 신원 규칙): 공유 게이트웨이(프로세스 홈 = 루트)에서 요청 범위 홈으로 대조한다.

플러그인 루트의 실제 `register(ctx)`가 등록한 처리기를 부른다. 본체 쪽은 실제 통로에 받은 값을 적는 대역 함수를 올린 것이라,
어느 홈의 본체에 묻는지와 본체에 무엇이 전달되는지를 그대로 볼 수 있다. 넘겨받은 프로필로 허락을 정하는 본체의 판정은
`test_tools_two_process.py`가 본다.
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
from hejo_app import finance_tool
from hejo_app.errors import RelayError
from hejo_app.head import tool as head_tool
from hejo_app.runtime import RELAYED_TOOLS
from hejo_app.tool_relay import Listener
from test_tools_two_process import CALLS

PLUGIN_ROOT = Path(__file__).resolve().parents[1]
ROOT_NAME = "hejo_plugin_root_for_devroom"
LEAD = "lead"
SESSION = "sess-1"
DEVROOM = "hejo_devroom"
ARGS = {"op": "read", "limit": 3}

WRONG_PROFILE = {"ok": False, "error": "이 직원은 이 도구를 쓸 수 없습니다."}
NO_SESSION = {"ok": False, "error": "이 대화에서는 이 도구를 쓸 수 없습니다."}
UNAVAILABLE = {"ok": False, "error": "개발실 연결을 확인하세요."}
NOT_SENT = {"ok": False, "error": RelayError(False, "").message}
# 다른 직원의 요청에 도구마다 돌려주는 거절
REFUSED = {
    "hejo_studio": {"status": 403},
    DEVROOM: WRONG_PROFILE,
    "hejo_finance": {"ok": False, "error": finance_tool.NOT_ALLOWED},
    "hejo_head": {"ok": False, "error": head_tool.NOT_ALLOWED},
    "hejo_device": {"ok": False, "error": "denied"},
    "hejo_choice": {"error": "denied"},
}


@pytest.fixture
def gateway(hermes_home, monkeypatch):
    """공유 게이트웨이 상태에서 시작한다: 프로세스 홈 = 루트, 요청 범위 홈 = 팀장 프로필, 본체 = 루트 홈."""
    root = hermes_home.resolve()
    homes = {name: root / "profiles" / name for name in (LEAD, "other")}
    for home in homes.values():
        home.mkdir(parents=True)
    state = SimpleNamespace(process=root, scoped=homes[LEAD], root=root, lead=homes[LEAD], other=homes["other"], calls=[])
    monkeypatch.setitem(sys.modules, "hermes_constants", SimpleNamespace(
        get_hermes_home=lambda: state.scoped, get_process_hermes_home=lambda: state.process,
        get_default_hermes_root=lambda: root, PROFILE_ID_RE=re.compile("[a-z]+$")))

    def record(tool):
        return lambda profile, session, args: state.calls.append((tool, profile, session, args)) or '{"ok":true}'

    bodies = []

    def listen(home):
        """그 홈의 본체를 켠다."""
        bodies.append(Listener(home, {tool: record(tool) for tool in RELAYED_TOOLS}).start())
        return bodies[-1]

    spec = importlib.util.spec_from_file_location(ROOT_NAME, PLUGIN_ROOT / "__init__.py",
                                                  submodule_search_locations=[str(PLUGIN_ROOT)])
    module = importlib.util.module_from_spec(spec)
    sys.modules[ROOT_NAME] = module

    def register():
        ctx = ToolCtx(LEAD)
        module.register(ctx)
        return ctx.tools

    state.listen, state.register = listen, register
    try:
        state.body = listen(root)
        spec.loader.exec_module(module)
        yield state
    finally:
        for body in bodies:
            body.close()
        for name in [n for n in sys.modules if n == ROOT_NAME or n.startswith(ROOT_NAME + ".")]:
            del sys.modules[name]


def call(tools, name=DEVROOM, args=ARGS, **kwargs):
    return json.loads(tools[name]["handler"](args, **(kwargs or {"session_id": SESSION})))


def test_shared_gateway_lead_call_reaches_the_body(gateway):
    assert call(gateway.register()) == {"ok": True}
    assert gateway.calls == [(DEVROOM, LEAD, SESSION, ARGS)]


def test_single_profile_process_still_passes(gateway):
    gateway.process = gateway.lead
    gateway.listen(gateway.lead)
    assert call(gateway.register()) == {"ok": True}
    assert gateway.calls == [(DEVROOM, LEAD, SESSION, ARGS)]


def test_other_profile_process_is_refused(gateway):
    tools = gateway.register()
    gateway.process = gateway.other
    gateway.listen(gateway.other)  # 물을 본체가 있어도 묻기 전에 거절한다
    # 요청 범위 홈은 팀장이어도 홈을 확인하지 못한 것으로 닫는다.
    assert call(tools) == UNAVAILABLE
    # 요청 범위까지 그 프로필이면 다른 직원의 호출이다.
    gateway.scoped = gateway.other
    assert call(tools) == WRONG_PROFILE
    assert gateway.calls == []


def test_other_profile_process_does_not_register_the_tool(gateway):
    gateway.process = gateway.other
    assert DEVROOM not in gateway.register()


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


def test_only_the_body_of_the_process_home_is_asked(gateway):
    """묻는 곳은 이 프로세스 홈의 본체 하나다. 다른 프로필 홈에 떠 있는 본체는 대신 답하지 않는다."""
    tools = gateway.register()
    gateway.body.close()
    gateway.listen(gateway.lead)
    gateway.listen(gateway.other)
    assert call(tools) == NOT_SENT
    assert gateway.calls == []
    gateway.body.start()
    assert call(tools) == {"ok": True}
    assert gateway.calls == [(DEVROOM, LEAD, SESSION, ARGS)]


def test_missing_body_is_told_as_not_run(gateway):
    tools = gateway.register()
    gateway.body.close()
    assert call(tools) == NOT_SENT


@pytest.mark.parametrize("name", sorted(CALLS))
def test_every_relayed_tool_follows_the_request_scope(gateway, name):
    """개발팀장 도구만의 규칙이 아니다. 본체에 묻는 도구는 모두 요청 범위 홈의 직원으로 묻고, 다른 직원의 요청은 묻지 않는다."""
    args = CALLS[name]
    tools = gateway.register()
    assert call(tools, name, args) == {"ok": True}
    gateway.process = gateway.lead  # 직원 하나만 쓰는 게이트웨이
    gateway.listen(gateway.lead)
    assert call(tools, name, args) == {"ok": True}
    assert gateway.calls == [(name, LEAD, SESSION, args)] * 2
    gateway.process = gateway.root
    for scoped in (gateway.other, gateway.root):
        gateway.scoped = scoped
        assert call(tools, name, args) == REFUSED[name]
    assert len(gateway.calls) == 2


def test_invalid_choice_input_never_leaves_the_tool(gateway):
    tools = gateway.register()
    for invalid in ({"action": "current", "ref": "숨길 값"},
                    {"action": "offer_mail", "subject": "원문", "topic_id": "임의 대화"}):
        assert call(tools, "hejo_choice", invalid) == {"error": "denied"}
    assert not gateway.calls
