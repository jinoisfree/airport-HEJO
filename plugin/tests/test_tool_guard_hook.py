"""먼저 말 걸기의 도구 관문 등록(계약 1.9.1절 **도구 관문**, spec REQ-B6DB-05 AC-07, T-B6DB-13).

플러그인 루트(`plugin/__init__.py`)를 실제 설치와 같은 모양(대시보드 런타임 `hejo_app.runtime`과 **다른 모듈 인스턴스**)으로 불러와,
등록된 실제 `pre_tool_call` 콜백이 그 프로필·세션·도구 이름으로 통로를 거쳐 대시보드 런타임의 판정 함수를 부르는지 본다.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

from hejo_app import runtime
from hejo_app.constants import HEAD_GUARD_STATE_MODULE, HEAD_TOOLSET
from hejo_app.tool_relay import Listener

PLUGIN_ROOT = Path(__file__).resolve().parents[1]
ROOT_NAME = "hejo_plugin_root_under_test"


@pytest.fixture
def plugin_root():
    spec = importlib.util.spec_from_file_location(ROOT_NAME, PLUGIN_ROOT / "__init__.py",
                                                  submodule_search_locations=[str(PLUGIN_ROOT)])
    module = importlib.util.module_from_spec(spec)
    sys.modules[ROOT_NAME] = module
    try:
        spec.loader.exec_module(module)
        yield module
    finally:
        for name in [n for n in sys.modules if n == ROOT_NAME or n.startswith(ROOT_NAME + ".")]:
            del sys.modules[name]


@pytest.fixture
def body(hermes_home):
    """HEJO 본체 쪽 통로. 등록된 훅은 이 통로로만 판정 함수에 닿는다."""
    listener = Listener(hermes_home, runtime.RELAYED_TOOLS).start()
    yield listener
    listener.close()


class HookCtx:
    """`register_hook`을 지원하는 문맥 대역. 등록된 콜백을 그대로 모은다."""

    def __init__(self, profile: str = "default"):
        self.profile_name = profile
        self.hooks: list[tuple[str, object]] = []

    def register_hook(self, hook_name, callback, **kwargs):
        self.hooks.append((hook_name, callback))


class OldCtx:
    """훅을 지원하지 않는 옛 문맥."""

    profile_name = "default"


def test_registered_callback_calls_the_guard_with_profile_session_and_tool(plugin_root, body, monkeypatch):
    seen: list[tuple] = []
    answer = {"action": "block", "message": "거부"}
    monkeypatch.setattr(runtime, "tool_guard", lambda profile, session, tool: seen.append((profile, session, tool)) or answer)
    ctx = HookCtx("mira")

    assert plugin_root._register_tool_guard(ctx) is True

    # 판정 훅은 하나이고 나머지는 AI 도구 구간을 닫는 훅이다
    assert sorted(name for name, _cb in ctx.hooks) == [
        "agent_loop_stopped", "on_session_end", "post_tool_call", "pre_api_request", "pre_llm_call", "pre_tool_call", "transform_tool_result"]
    callback = dict(ctx.hooks)["pre_tool_call"]
    # Hermes가 넘기는 모양: 위치 인자 셋과 그 밖의 키워드 인자(문서 `pre_tool_call`)
    result = callback("terminal", {"command": "ls"}, "task_1", session_id="sess_9", tool_call_id="call_1", turn_id="turn_1")
    assert result == answer  # 판정 결과를 그대로 돌려준다
    assert seen == [("mira", "sess_9", "terminal")]
    # 키워드로만 불려도 같다
    assert callback(tool_name="write_file", args={}, task_id="", session_id="sess_9") == answer
    assert seen[-1] == ("mira", "sess_9", "write_file")


@pytest.mark.parametrize("tool", ["browser_click", "hejo_browser", "hejo_secure_input", "tool_call"])
def test_manual_browser_wait_discards_stale_action(plugin_root, monkeypatch, tool):
    from importlib import import_module

    ctx = HookCtx("mira")
    assert plugin_root._register_tool_guard(ctx)
    controls = import_module(ROOT_NAME + ".hejo_app.head.browser_control")
    capture = import_module(ROOT_NAME + ".hejo_app.head.mac_capture")
    monkeypatch.setattr(capture, "installed", lambda: True)
    seen = []
    monkeypatch.setattr(controls, "wait_for_browser", lambda profile: seen.append(profile) or False)
    callback = ctx.hooks[0][1]
    assert callback(tool, {}, "task", session_id="s")["action"] == "block"
    assert callback("read_file", {}, "task", session_id="s") is None
    assert seen == ["mira"]


@pytest.mark.parametrize("error", [TimeoutError(), ConnectionRefusedError()])
def test_unconfirmed_session_does_not_inherit_desktop_protection(plugin_root, monkeypatch, error):
    from importlib import import_module

    def unavailable(*args, **kwargs):
        raise error

    monkeypatch.setattr(plugin_root, "_ask_body", unavailable)
    monkeypatch.setattr(import_module(ROOT_NAME + ".hejo_app.head.mac_capture"), "installed", lambda: True)
    monkeypatch.setattr(import_module(ROOT_NAME + ".hejo_app.head.browser_control"), "wait_for_browser", lambda _: True)
    for profile in ("mira", "nova"):
        ctx = HookCtx(profile)
        assert plugin_root._register_tool_guard(ctx)
        hooks = dict(ctx.hooks)
        for name in ("computer_use", "browser_exec", "terminal", "read_file", "vision_analyze", "execute_code",
                     "mcp_lookup", "delegate_task", "process_manage"):
            ids = dict(session_id="outside", tool_call_id="id")
            assert hooks["pre_tool_call"](name, {}, **ids) is None
            assert hooks["transform_tool_result"](tool_name=name, result="public", **ids) is None


def test_registration_marks_the_profile_ready_for_the_dashboard_runtime(plugin_root):
    assert runtime.guard_ready("mira") is False
    assert plugin_root._register_tool_guard(HookCtx("mira")) is True
    # 플러그인 루트는 다른 모듈 인스턴스지만 대시보드 런타임이 같은 준비 상태를 본다
    assert sys.modules[ROOT_NAME + ".hejo_app.constants"] is not sys.modules["hejo_app.constants"]
    assert runtime.guard_ready("mira") is True
    assert runtime.guard_ready("nova") is False


def test_ready_state_survives_when_registration_runs_before_the_runtime_looks(plugin_root):
    sys.modules.pop(HEAD_GUARD_STATE_MODULE, None)  # 런타임이 아직 그 자리를 만들지 않은 상태
    assert plugin_root._register_tool_guard(HookCtx("default")) is True
    assert runtime.guard_ready("default") is True


def test_context_without_hooks_is_skipped_and_not_ready(plugin_root):
    assert plugin_root._register_tool_guard(OldCtx()) is False
    assert runtime.guard_ready("default") is False


def test_failed_registration_is_not_ready(plugin_root):
    class Failing(HookCtx):
        def register_hook(self, hook_name, callback, **kwargs):
            raise RuntimeError("지원하지 않음")

    assert plugin_root._register_tool_guard(Failing("default")) is False
    assert runtime.guard_ready("default") is False


def test_empty_profile_is_not_registered(plugin_root):
    ctx = HookCtx("")
    assert plugin_root._register_tool_guard(ctx) is False
    assert ctx.hooks == []


def test_callback_never_raises(plugin_root, body, monkeypatch):
    ctx = HookCtx("default")
    plugin_root._register_tool_guard(ctx)
    callback = ctx.hooks[0][1]

    def boom(*_args):
        raise RuntimeError("판정 실패")

    monkeypatch.setattr(runtime, "tool_guard", boom)
    assert callback("terminal", {}, "", session_id="sess_1") is None
    assert callback() is None  # 인자가 없어도 예외를 내지 않는다


def test_real_guard_blocks_only_the_wake_session(plugin_root, body):
    """판정 함수를 바꾸지 않은 실제 경로: 깨우기 세션 표시가 있는 (프로필, 세션)에서만, 헤드 도구가 아닌 도구를 거부한다."""
    ctx = HookCtx("default")
    plugin_root._register_tool_guard(ctx)
    callback = ctx.hooks[0][1]

    assert callback("terminal", {}, "", session_id="sess_wake") is None  # 보통 턴은 막지 않는다
    runtime.wake_enter("default", "sess_wake")
    try:
        blocked = callback("terminal", {}, "", session_id="sess_wake")
        assert blocked == {"action": "block", "message": runtime.WAKE_TOOL_BLOCKED}
        assert callback("mcp__files__write", {}, "", session_id="sess_wake")["action"] == "block"
        assert callback(HEAD_TOOLSET, {}, "", session_id="sess_wake") is None  # 헤드 도구는 action별 거절에 맡긴다
        assert callback("terminal", {}, "", session_id="sess_other") is None  # 같은 프로필의 다른 세션
    finally:
        runtime.wake_exit("default", "sess_wake")
    assert callback("terminal", {}, "", session_id="sess_wake") is None


def test_register_adds_the_guard_alongside_the_tools(plugin_root, monkeypatch):
    """`register(ctx)` 전체를 돌려도 필수 훅과 선택 훅이 등록되고 도구 등록은 그대로다."""
    from unittest.mock import Mock

    adapter = sys.modules.get(ROOT_NAME + ".hejo_app.adapter") or importlib.import_module(ROOT_NAME + ".hejo_app.adapter")
    # 도구는 등록할 때 프로필 홈을 읽는다(시험에서는 Hermes를 불러오지 않게 대신 준다).
    monkeypatch.setattr(adapter, "tool_home_profile", lambda: "default")
    ctx = Mock(profile_name="default")
    plugin_root.register(ctx)
    assert sorted(call.args[0] for call in ctx.register_hook.call_args_list) == [
        "agent_loop_stopped", "on_session_end", "on_skill_lifecycle", "post_compaction", "post_tool_call", "pre_api_request",
        "pre_llm_call", "pre_tool_call", "transform_tool_result"]
    assert HEAD_TOOLSET in [call.kwargs["name"] for call in ctx.register_tool.call_args_list]
    assert runtime.guard_ready("default") is True
