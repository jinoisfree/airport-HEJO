"""AI 브라우저 도구 구간(설계 5.5 **AI 조작 구간**, HOOK 갈래): (프로필, 세션)별 빈 잠금 파일로 구간을 열고 닫으며,
다른 프로세스에서 시작 시각을 읽는다. 훅 등록은 실제 플러그인 루트의 `_register_tool_guard`로 확인한다."""

from __future__ import annotations

import os
import select
import subprocess
import sys
import time
from importlib import import_module
from pathlib import Path

import pytest

from hejo_app import runtime
from hejo_app.head import browser_activity as activity
from test_tool_guard_hook import ROOT_NAME, HookCtx, body, plugin_root  # noqa: F401

PLUGIN_DIR = Path(__file__).resolve().parents[1]


@pytest.fixture(autouse=True)
def close_everything():
    yield
    for profile in ("head", "staff", "mira"):
        activity.leave_all(profile)


def lock_dir(home: Path) -> Path:
    return home / "hejo_app" / "browser-locks"


def test_enter_records_start_and_leave_closes(hermes_home):
    before = time.time()
    activity.enter("head", "sess_1")
    after = time.time()
    start = activity.started("head", "sess_1")
    assert start is not None and before - 1 <= start <= after + 1
    files = list(lock_dir(hermes_home).iterdir())
    assert len(files) == 1 and files[0].name.endswith(".tool") and files[0].stat().st_size == 0
    assert files[0].read_bytes() == b""
    activity.leave("head", "sess_1")
    assert activity.started("head", "sess_1") is None
    activity.leave("head", "sess_1")  # 없는 키는 무해하다
    activity.leave("head", "never")


def test_sessions_and_profiles_are_separate(hermes_home):
    activity.enter("head", "sess_1")
    assert activity.started("head", "sess_1") is not None
    assert activity.started("head", "sess_2") is None  # 같은 프로필의 다른 작업
    assert activity.started("staff", "sess_1") is None  # 다른 프로필의 같은 세션 이름
    activity.enter("staff", "sess_1")
    activity.leave("head", "sess_1")
    assert activity.started("head", "sess_1") is None
    assert activity.started("staff", "sess_1") is not None


def test_nested_enter_keeps_start_and_needs_matching_leaves(hermes_home):
    activity.enter("head", "sess_1")
    first = activity.started("head", "sess_1")
    time.sleep(0.05)
    activity.enter("head", "sess_1")
    assert activity.started("head", "sess_1") == first  # 중첩 진입은 시작 시각을 바꾸지 않는다
    activity.leave("head", "sess_1")
    assert activity.started("head", "sess_1") == first
    activity.leave("head", "sess_1")
    assert activity.started("head", "sess_1") is None


def test_new_interval_gets_a_new_start(hermes_home):
    activity.enter("head", "sess_1")
    first = activity.started("head", "sess_1")
    activity.leave("head", "sess_1")
    time.sleep(0.05)
    activity.enter("head", "sess_1")
    assert activity.started("head", "sess_1") > first


def test_leave_session_ignores_nesting_and_leave_all_is_per_profile(hermes_home):
    activity.enter("head", "sess_1")
    activity.enter("head", "sess_1")
    activity.enter("head", "sess_2")
    activity.leave_session("head", "sess_1")
    assert activity.started("head", "sess_1") is None
    assert activity.started("head", "sess_2") is not None
    activity.leave("head", "sess_1")  # 이미 닫힌 뒤의 늦은 종료도 무해하다
    activity.enter("head", "sess_1")
    activity.enter("staff", "sess_3")
    activity.leave_all("head")
    assert activity.started("head", "sess_1") is None
    assert activity.started("head", "sess_2") is None
    assert activity.started("staff", "sess_3") is not None


def test_invalid_names_open_nothing(hermes_home):
    for profile, session in (("", "s"), ("head", ""), ("head", None), (None, "s"), ("head", 3)):
        activity.enter(profile, session)
        assert activity.started(profile, session) is None
    assert not (hermes_home / "hejo_app").exists()


def test_started_never_creates_files(hermes_home):
    assert activity.started("head", "sess_1") is None
    assert not (hermes_home / "hejo_app").exists()
    activity.enter("head", "other")
    activity.leave("head", "other")
    before = sorted(p.name for p in lock_dir(hermes_home).iterdir())
    assert activity.started("head", "sess_1") is None
    assert sorted(p.name for p in lock_dir(hermes_home).iterdir()) == before


@pytest.mark.parametrize("mode", [0o750, 0o705])
def test_loose_directory_permissions_block_both_sides(hermes_home, mode):
    activity.enter("head", "sess_1")
    activity.leave("head", "sess_1")
    lock_dir(hermes_home).chmod(mode)
    try:
        activity.enter("head", "sess_1")
        assert activity.started("head", "sess_1") is None
        lock_dir(hermes_home).chmod(0o700)
        # 느슨한 폴더에서는 아무것도 열지 않았으므로 권한을 되돌려도 닫힌 상태다
        assert activity.started("head", "sess_1") is None
    finally:
        lock_dir(hermes_home).chmod(0o700)


def test_symlinked_or_non_empty_file_is_refused(hermes_home, tmp_path):
    private = hermes_home / "hejo_app"
    private.mkdir(mode=0o700)
    (private / "browser-locks").symlink_to(tmp_path)
    activity.enter("head", "sess_1")
    assert activity.started("head", "sess_1") is None
    (private / "browser-locks").unlink()
    activity.enter("head", "sess_2")
    activity.leave("head", "sess_2")
    target = next(lock_dir(hermes_home).iterdir())
    target.write_bytes(b"x")
    activity.enter("head", "sess_2")
    assert activity.started("head", "sess_2") is None


def test_another_process_holds_the_interval_until_it_dies(hermes_home):
    code = (
        "import sys, time\n"
        "from hejo_app.head import browser_activity\n"
        "browser_activity.enter('head', 'sess_1')\n"
        "print('ready', flush=True)\n"
        "time.sleep(60)\n"
    )
    before = time.time()
    with subprocess.Popen([sys.executable, "-B", "-c", code], cwd=PLUGIN_DIR,
                          stdout=subprocess.PIPE, text=True) as child:
        try:
            assert select.select([child.stdout], [], [], 10)[0]
            assert child.stdout.readline().strip() == "ready"
            start = activity.started("head", "sess_1")
            assert start is not None and before - 1 <= start <= time.time() + 1
            assert activity.started("head", "sess_2") is None
        finally:
            child.kill()
            child.wait(timeout=10)
    assert activity.started("head", "sess_1") is None  # 강제 종료로 fd가 닫히면 구간도 닫힌다


def test_forked_child_does_not_keep_the_interval(hermes_home):
    activity.enter("head", "sess_1")
    pid = os.fork()
    if pid == 0:  # 자식: 부모가 연 구간을 물려받지 않는다
        os._exit(0 if not activity._held else 1)
    _, status = os.waitpid(pid, 0)
    assert os.waitstatus_to_exitcode(status) == 0
    assert activity.started("head", "sess_1") is not None
    activity.leave("head", "sess_1")
    assert activity.started("head", "sess_1") is None


# ---- 훅 등록(실제 플러그인 루트) ----


class FailingCtx(HookCtx):
    def __init__(self, profile, failing):
        super().__init__(profile)
        self.failing = failing

    def register_hook(self, hook_name, callback, **kwargs):
        if hook_name in self.failing:
            raise RuntimeError("지원하지 않음")
        super().register_hook(hook_name, callback, **kwargs)


@pytest.fixture
def hooks(plugin_root):  # noqa: F811
    loaded = []

    def load(ctx=None):
        ctx = ctx or HookCtx("head")
        assert plugin_root._register_tool_guard(ctx) is True
        loaded.append(ctx.profile_name)
        return dict(ctx.hooks)

    yield load
    plugin_activity = import_module(ROOT_NAME + ".hejo_app.head.browser_activity")
    for profile in loaded:
        plugin_activity.leave_all(profile)


# Hermes 훅 인자(tools/context.py `hook_kwargs`). task_id는 pre_tool_call의 위치 인자로 따로 넘긴다.
IDS = {"session_id": "sess_1", "tool_call_id": "call_1", "turn_id": "turn_1"}


def test_registers_closing_hooks_beside_the_guard(hooks):
    registered = hooks()
    assert set(registered) == {"pre_tool_call", "transform_tool_result", "post_tool_call", "pre_api_request", "pre_llm_call", "on_session_end", "agent_loop_stopped"}


def test_browser_tool_opens_until_post_tool_call(hooks):
    h = hooks()
    assert h["pre_tool_call"]("browser_exec", {"code": "x"}, "task", **IDS) is None
    assert activity.started("head", "sess_1") is not None
    assert activity.started("head", "sess_2") is None
    assert h["post_tool_call"](tool_name="browser_exec", args={}, result="{}", **IDS, status="ok") is None
    assert activity.started("head", "sess_1") is None


def test_missing_post_is_closed_by_next_pre_api_request(hooks):
    h = hooks()
    h["pre_tool_call"]("browser_exec", {}, "t", **IDS)
    assert activity.started("head", IDS["session_id"]) is not None
    assert h["pre_api_request"](session_id="other_session") is None
    assert activity.started("head", IDS["session_id"]) is not None
    assert h["pre_api_request"](session_id=IDS["session_id"]) is None
    assert activity.started("head", IDS["session_id"]) is None


def test_missing_post_is_closed_by_next_pre_llm_call(hooks):
    h = hooks()
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    h["pre_tool_call"]("browser_type", {}, "task", **dict(IDS, tool_call_id="call_2"))
    assert activity.started("head", "sess_1") is not None
    assert h["pre_llm_call"](session_id="sess_2", task_id="t", turn_id="t2", user_message="x") is None
    assert activity.started("head", "sess_1") is not None  # 다른 세션의 모델 호출은 닫지 않는다
    assert h["pre_llm_call"](session_id="sess_1", task_id="t", turn_id="t2", user_message="x") is None
    assert activity.started("head", "sess_1") is None
    h["post_tool_call"](tool_name="browser_click", **IDS)  # 늦게 온 종료도 무해하다
    assert activity.started("head", "sess_1") is None


def test_session_end_closes(hooks):
    h = hooks()
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    assert h["on_session_end"](session_id="sess_1", completed=False, interrupted=True) is None
    assert activity.started("head", "sess_1") is None


def test_agent_loop_stopped_closes_every_session_of_the_profile(hooks):
    h = hooks()
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    h["pre_tool_call"]("browser_click", {}, "task", **dict(IDS, session_id="sess_2"))
    assert h["agent_loop_stopped"](session_key="k", platform="tui", reason="stop", invalidation_reason="") is None
    assert activity.started("head", "sess_1") is None
    assert activity.started("head", "sess_2") is None


@pytest.mark.parametrize("session", [None, "", 7])
def test_pre_without_session_opens_nothing(hooks, hermes_home, session):
    h = hooks()
    h["pre_tool_call"]("browser_click", {}, "task", **dict(IDS, session_id=session))
    assert not lock_dir(hermes_home).exists() or not any(
        p.name.endswith(".tool") for p in lock_dir(hermes_home).iterdir())


@pytest.mark.parametrize("tool", ["hejo_secure_input", "hejo_browser", "tool_call", "terminal", "read_file"])
def test_non_target_tools_open_nothing(hooks, tool):
    h = hooks()
    h["pre_tool_call"](tool, {}, "task", **IDS)
    assert activity.started("head", "sess_1") is None


def test_tool_search_bridge_is_closed_by_the_bridge_post(hooks):
    """Hermes는 `tool_call`을 풀어 실제 이름으로 `pre_tool_call`을 다시 부르고, 종료는 다리 이름으로 한 번 보낸다."""
    h = hooks()
    h["pre_tool_call"]("tool_call", {"name": "browser_click"}, "task", **IDS)
    assert activity.started("head", "sess_1") is None
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    assert activity.started("head", "sess_1") is not None
    h["post_tool_call"](tool_name="tool_call", **IDS)
    assert activity.started("head", "sess_1") is None


def test_post_of_another_call_does_not_close(hooks):
    h = hooks()
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    h["post_tool_call"](tool_name="read_file", **dict(IDS, tool_call_id="call_9"))
    assert activity.started("head", "sess_1") is not None
    h["post_tool_call"](tool_name="browser_click", **IDS)
    assert activity.started("head", "sess_1") is None


@pytest.mark.parametrize("failing", [("pre_api_request",), ("post_tool_call",), ("post_tool_call", "pre_api_request")])
def test_missing_closing_hook_disables_intervals(hooks, failing):
    h = hooks(FailingCtx("head", failing))
    assert "pre_tool_call" in h and not set(failing) & set(h)
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    assert activity.started("head", "sess_1") is None


def test_optional_closing_hooks_may_fail(hooks):
    h = hooks(FailingCtx("head", ("on_session_end", "agent_loop_stopped")))
    h["pre_tool_call"]("browser_click", {}, "task", **IDS)
    assert activity.started("head", "sess_1") is not None
    h["post_tool_call"](tool_name="browser_click", **IDS)
    assert activity.started("head", "sess_1") is None


def test_blocked_calls_open_nothing(hooks, body, monkeypatch):  # noqa: F811
    h = hooks()
    answer = {"action": "block", "message": "거부"}
    monkeypatch.setattr(runtime, "tool_guard", lambda profile, session, tool: answer)
    assert h["pre_tool_call"]("browser_click", {}, "task", **IDS) == answer
    assert activity.started("head", "sess_1") is None
    monkeypatch.undo()
    controls = import_module(ROOT_NAME + ".hejo_app.head.browser_control")
    monkeypatch.setattr(controls, "wait_for_browser", lambda profile: False)
    assert h["pre_tool_call"]("browser_click", {}, "task", **IDS)["action"] == "block"
    assert activity.started("head", "sess_1") is None


def test_callbacks_never_raise(hooks, monkeypatch):
    h = hooks()
    plugin_activity = import_module(ROOT_NAME + ".hejo_app.head.browser_activity")

    def boom(*_args):
        raise RuntimeError("실패")

    for name in ("enter", "leave", "leave_session", "leave_all"):
        monkeypatch.setattr(plugin_activity, name, boom)
    assert h["pre_tool_call"]("browser_click", {}, "task", **IDS) is None
    assert h["post_tool_call"](**IDS) is None
    assert h["pre_llm_call"](**IDS) is None
    assert h["on_session_end"]() is None
    assert h["agent_loop_stopped"]() is None
    monkeypatch.undo()  # 정리(fixture의 leave_all)가 원래 함수를 쓰게 한다
