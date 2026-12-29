"""관리 어댑터(HV15-04.T1·T2): 공개 모듈(`hermes_constants`·`hermes_cli.config`·`tools.skills_tool`·`tools.registry`·`agent.secret_scope`)과 공유 게이트웨이
RPC(`profiles.create`·`profiles.describe`·`profiles.configure`·`projects.*`)로 `HermesAdmin`을 구현한다.

공개 모듈은 시험용 대역 모듈(`sys.modules`)로 끼운다. 대역은 공개 이름과 시그니처만 흉내 내고, 홈 범위는 `set_hermes_home_override`가
문맥 변수에 두는 것처럼 스레드별로 둔다(어댑터가 별도 스레드에서 범위를 지정하는지 본다).
"""

from __future__ import annotations

import contextvars
import copy
import json
import re
import signal
import subprocess
import sys
import threading
import types
from pathlib import Path

import pytest

from harness import async_test, make_env
from fake_hermes import FakeHermes
from hejo_app import hermes_admin, secret
from hejo_app.hermes_admin import HermesAdminAdapter, _in_profile_home
from hejo_app.runner import (
    HermesConfirmationRequired,
    HermesError,
    HermesProfileExists,
    HermesUnavailable,
    HermesUnsupported,
    ModelRef,
)

_HOME: contextvars.ContextVar[str | None] = contextvars.ContextVar("fake_hermes_home", default=None)
_SECRETS: contextvars.ContextVar[tuple | None] = contextvars.ContextVar("fake_secret_scope", default=None)  # (비밀값, 홈)


class PublicModules:
    """공개 모듈 대역. `configs`는 경로 → 저장된 설정(있는 그대로), `skills`는 홈 → 스킬 이름 목록."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.configs: dict[str, dict] = {}
        self.skills: dict[str, list[str]] = {}
        self.available = {"terminal": True, "web": False}
        self.override_threads: list[str] = []
        self.scope_log: list[str] = []
        self.writes: list[tuple[str, dict]] = []

    def install(self, monkeypatch: pytest.MonkeyPatch) -> None:
        state = self
        constants = types.ModuleType("hermes_constants")
        constants.PROFILE_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
        constants.get_default_hermes_root = lambda: state.root

        def set_override(path):
            state.override_threads.append(threading.current_thread().name)
            state.scope_log.append("home")
            return _HOME.set(str(path))

        def reset_override(token):
            _HOME.reset(token)
            state.scope_log.append("reset home")

        constants.set_hermes_home_override = set_override
        constants.reset_hermes_home_override = reset_override
        secret_scope = types.ModuleType("agent.secret_scope")

        def set_secret_scope(secrets, *, profile_home=None):
            state.scope_log.append("secrets")
            return _SECRETS.set((secrets, profile_home))

        def reset_secret_scope(token):
            _SECRETS.reset(token)
            state.scope_log.append("reset secrets")

        def refresh_installed_secret_scope(home):
            mapping, stamp = _SECRETS.get()
            assert stamp == str(home)
            mapping["EXAMPLE_API_KEY"] = f"fake:{home}"
            return True

        secret_scope.refresh_installed_secret_scope = refresh_installed_secret_scope
        secret_scope.set_secret_scope = set_secret_scope
        secret_scope.reset_secret_scope = reset_secret_scope
        config = types.ModuleType("hermes_cli.config")

        def current() -> str:
            home = _HOME.get()
            assert home is not None, "프로필 범위 밖에서 설정을 읽었다"
            return str(Path(home) / "config.yaml")

        def load_config():
            base = {"approvals": {"mode": "smart", "timeout": 300}, "model": {"provider": "", "default": ""}, "agent": {}}
            raw = copy.deepcopy(state.configs.get(current(), {}))
            for key, value in raw.items():
                base[key] = {**base[key], **value} if isinstance(value, dict) and isinstance(base.get(key), dict) else value
            return base

        config.load_config = load_config
        config.read_user_config_raw = lambda path=None: copy.deepcopy(state.configs.get(str(path or current()), {}))

        def atomic_config_write(path, data):
            state.writes.append((str(path), copy.deepcopy(data)))
            state.configs[str(path)] = copy.deepcopy(data)

        config.atomic_config_write = atomic_config_write
        cli = types.ModuleType("hermes_cli")
        cli.config = config
        skills_tool = types.ModuleType("tools.skills_tool")
        skills_tool.find_all_skills = lambda *, skip_disabled=False: [{"name": n, "description": "", "category": ""} for n in state.skills.get(_HOME.get() or "", [])]
        registry_mod = types.ModuleType("tools.registry")

        def get_available_toolsets():
            # 프로필이 여럿인 서버처럼 그 홈의 비밀 범위가 없으면 연결 검사가 모두 실패한다.
            scoped = (_SECRETS.get() or (None, None))[1] == _HOME.get()
            return {k: {"available": v and scoped} for k, v in state.available.items()}

        registry_mod.registry = types.SimpleNamespace(get_available_toolsets=get_available_toolsets)
        tools = types.ModuleType("tools")
        for name, module in {"hermes_constants": constants, "hermes_cli": cli, "hermes_cli.config": config, "tools": tools,
                             "tools.skills_tool": skills_tool, "tools.registry": registry_mod,
                             "agent": types.ModuleType("agent"), "agent.secret_scope": secret_scope}.items():
            monkeypatch.setitem(sys.modules, name, module)


@pytest.fixture
def public(tmp_path, monkeypatch):
    modules = PublicModules(tmp_path / "hroot")
    modules.install(monkeypatch)
    return modules


def _cfg_path(public: PublicModules, profile: str) -> str:
    home = public.root if profile == "default" else public.root / "profiles" / profile
    return str(home / "config.yaml")


# -- 공개 모듈 ----------------------------------------------------------------------------------------------------
def test_agent_config_defaults_and_normalization_in_the_profile_home(public, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    cfg = admin.get_agent_config("atlas")
    assert (cfg.model, cfg.reasoning, cfg.approvals_mode, cfg.approvals_timeout) == (None, None, "smart", 300)
    public.configs[_cfg_path(public, "atlas")] = {"model": {"provider": "anthropic", "default": "claude-x"}, "agent": {"reasoning_effort": False},
                                                  "approvals": {"mode": "WEIRD", "timeout": 120}}
    cfg = admin.get_agent_config("atlas")
    assert cfg == type(cfg)(model=ModelRef("anthropic", "claude-x"), reasoning="none", approvals_mode="manual", approvals_timeout=120,
                            question_timeout=90, question_timeout_key=("agent", "clarify_timeout"))
    public.configs[_cfg_path(public, "atlas")]["approvals"] = {"mode": False}
    assert admin.get_agent_config("atlas").approvals_mode == "off"
    assert all(name == "hejo-profile-scope" for name in public.override_threads)  # 요청 스레드가 아니라 별도 스레드에서 범위를 바꾼다


SCOPED = ["home", "secrets", "work", "reset secrets", "reset home"]


@pytest.mark.parametrize("profile", ["default", "atlas"])
def test_work_runs_in_that_profiles_home_and_secret_scope(public, profile):
    outer = _SECRETS.set(({"EXAMPLE_API_KEY": "request"}, "request-home"))  # 요청 스레드에 이미 있는 범위
    try:
        def work(home):
            public.scope_log.append("work")
            return home, _HOME.get(), _SECRETS.get()

        home = public.root if profile == "default" else public.root / "profiles" / profile
        assert _in_profile_home(profile, work) == (home, str(home), ({"EXAMPLE_API_KEY": f"fake:{home}"}, str(home)))
        assert public.scope_log == SCOPED
        assert _HOME.get() is None and _SECRETS.get() == ({"EXAMPLE_API_KEY": "request"}, "request-home")
    finally:
        _SECRETS.reset(outer)


def test_failed_work_still_restores_both_scopes(public):
    boom = RuntimeError("work boom")

    def work(_home):
        public.scope_log.append("work")
        raise boom

    with pytest.raises(RuntimeError) as caught:
        _in_profile_home("atlas", work)
    assert caught.value is boom
    assert public.scope_log == SCOPED


@pytest.mark.parametrize("step", ["set_secret_scope", "refresh_installed_secret_scope"])
def test_secret_scope_failure_restores_the_home_and_names_only_the_error_type(public, monkeypatch, step):
    def fail(*_args, **_kwargs):
        raise PermissionError("fake-secret-value")

    monkeypatch.setattr(sys.modules["agent.secret_scope"], step, fail)
    with pytest.raises(HermesError) as caught:
        _in_profile_home("atlas", lambda _home: public.scope_log.append("work"))
    assert str(caught.value) == "프로필 범위를 지정하지 못했습니다: PermissionError"
    assert caught.value.__cause__ is None and caught.value.__context__ is None  # 원래 오류(값·경로)가 딸려 가지 않는다
    assert public.scope_log == (["home", "reset home"] if step == "set_secret_scope" else ["home", "secrets", "reset secrets", "reset home"])


def test_work_does_not_run_when_hermes_fills_no_secret_scope(public, monkeypatch):
    monkeypatch.setattr(sys.modules["agent.secret_scope"], "refresh_installed_secret_scope", lambda _home: False)
    with pytest.raises(HermesError):
        _in_profile_home("atlas", lambda _home: public.scope_log.append("work"))
    assert public.scope_log == ["home", "secrets", "reset secrets", "reset home"]


def test_the_error_of_failed_work_carries_no_secret(public):
    def work(_home):
        raise RuntimeError("work boom")

    with pytest.raises(RuntimeError) as caught:
        _in_profile_home("atlas", work)
    tb, seen = caught.value.__traceback__, []
    while tb:
        if tb.tb_frame.f_code.co_name in {"run", "work"}:
            seen.append(tb.tb_frame.f_code.co_name)
            assert "EXAMPLE_API_KEY" not in repr(tb.tb_frame.f_locals) and "secret_token" not in tb.tb_frame.f_locals
        tb = tb.tb_next
    assert seen == ["run", "work"]


def test_failed_secret_reset_still_restores_the_home(public, monkeypatch):
    def fail(_token):
        raise RuntimeError("reset boom")

    monkeypatch.setattr(sys.modules["agent.secret_scope"], "reset_secret_scope", fail)
    monkeypatch.setattr(threading, "excepthook", lambda _args: None)
    _in_profile_home("atlas", lambda _home: None)
    assert public.scope_log == ["home", "secrets", "reset home"]


def test_missing_secret_scope_module_is_unavailable_before_any_scope(public, monkeypatch):
    monkeypatch.setitem(sys.modules, "agent.secret_scope", None)
    with pytest.raises(HermesUnavailable) as caught:
        _in_profile_home("atlas", lambda _home: public.scope_log.append("work"))
    assert caught.value.reason == "hermes_import_failed"
    assert public.scope_log == []


AGENT_KEY, LEGACY_KEY = ("agent", "clarify_timeout"), ("clarify", "timeout")


@pytest.mark.parametrize("config, expected, key", [
    ({}, 90, AGENT_KEY),
    ({"agent": {"clarify_timeout": 600}}, 600, AGENT_KEY),
    ({"agent": {"clarify_timeout": 600}, "clarify": {"timeout": 45}}, 45, LEGACY_KEY),
    ({"agent": {"clarify_timeout": 600}, "clarify": {"timeout": None}}, 600, AGENT_KEY),
    ({"agent": {"clarify_timeout": 600}, "clarify": None}, 600, AGENT_KEY),
    ({"clarify": {"timeout": 0}}, 0, LEGACY_KEY),
    ({"agent": {"clarify_timeout": -5}}, 0, AGENT_KEY),  # 0 이하는 모두 제한 없음
    ({"agent": {"clarify_timeout": "120"}}, 120, AGENT_KEY),
    ({"agent": {"clarify_timeout": 12.9}}, 12, AGENT_KEY),
    ({"agent": {"clarify_timeout": "곧"}}, 90, AGENT_KEY),
    ({"agent": {"clarify_timeout": None}}, 90, AGENT_KEY),
    ({"agent": {"clarify_timeout": float("inf")}}, 90, AGENT_KEY),
    ({"agent": {"clarify_timeout": 600}, "clarify": {"timeout": "곧"}}, 90, LEGACY_KEY),
])
def test_question_timeout_follows_the_hermes_rule(public, gateway_pool, config, expected, key):
    """기대값은 Hermes `approval/clarify_gateway.py`의 `resolve_clarify_timeout`(실패하면 90)이다."""
    public.configs[_cfg_path(public, "atlas")] = config
    cfg = HermesAdminAdapter(gateway_pool).get_agent_config("atlas")
    assert (cfg.question_timeout, cfg.question_timeout_key) == (expected, key)
    assert public.writes == []  # 읽기는 아무것도 바꾸지 않는다


def test_update_config_merges_blanks_cleared_keys_and_refuses_model(public, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    path = _cfg_path(public, "atlas")
    public.configs[path] = {"model": {"provider": "p", "default": "m", "base_url": "http://127.0.0.1:1"}, "agent": {"max_turns": 9}}
    admin.update_config("atlas", {"agent": {"reasoning_effort": None}, "approvals": {"mode": "off", "timeout": 60}})
    assert public.configs[path] == {"model": {"provider": "p", "default": "m", "base_url": "http://127.0.0.1:1"},
                                    "agent": {"max_turns": 9, "reasoning_effort": ""}, "approvals": {"mode": "off", "timeout": 60}}
    writes = len(public.writes)
    with pytest.raises(ValueError):
        admin.update_config("atlas", {"model": "x"})
    assert len(public.writes) == writes  # 아무것도 쓰지 않았다


def test_read_voice_config_keeps_absent_and_blank_apart(public, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    assert admin.read_voice_config("atlas") == {}
    public.configs[_cfg_path(public, "atlas")] = {
        "voice": {"gpt_live": {"auth": "api_key", "voice": "", "greeting": True}, "stop_phrases": ["stop"]},
        "auxiliary": {"voice_chat": {"model": "m", "reasoning_effort": "low"}, "vision": {"model": "v"}}}
    writes = len(public.writes)
    assert admin.read_voice_config("atlas") == {"voice.gpt_live.auth": "api_key", "voice.gpt_live.voice": "",
                                                "auxiliary.voice_chat.model": "m"}
    public.configs[_cfg_path(public, "atlas")] = {"voice": None, "auxiliary": {"voice_chat": "x"}}
    assert admin.read_voice_config("atlas") == {}
    assert len(public.writes) == writes  # 읽기만 한다


def test_skills_list_and_toggle_through_skills_disabled(public, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    home = str(public.root / "profiles" / "atlas")
    public.skills[home] = ["plan", "arxiv"]
    assert [(s.name, s.enabled) for s in admin.list_skills("atlas")] == [("arxiv", True), ("plan", True)]
    admin.set_skill("atlas", "plan", False)
    assert public.configs[_cfg_path(public, "atlas")]["skills"] == {"disabled": ["plan"]}
    assert [(s.name, s.enabled) for s in admin.list_skills("atlas")] == [("arxiv", True), ("plan", False)]
    admin.set_skill("atlas", "plan", True)
    assert public.configs[_cfg_path(public, "atlas")]["skills"] == {"disabled": []}


def test_bad_profile_name_is_a_hermes_error(public, gateway_pool):
    with pytest.raises(HermesError):
        HermesAdminAdapter(gateway_pool).get_agent_config("Bad Name")


# -- 게이트웨이 RPC -----------------------------------------------------------------------------------------------
def test_create_profile_clones_default_and_maps_exists(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    admin.create_profile("kai", description="프론트엔드")
    assert fake_gateway.calls_of("profiles.create")[0] == {"name": "kai", "clone_from": "default", "description": "프론트엔드"}
    with pytest.raises(HermesProfileExists):
        admin.create_profile("kai", description=None)
    assert fake_gateway.violations == []


def test_create_profile_sends_given_clone_source_and_soul(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    admin.create_profile("kai", description=None, clone_from="hire-base")
    admin.create_profile("lee", description=None, soul="차분한 직원입니다.")
    assert fake_gateway.calls_of("profiles.create") == [
        {"name": "kai", "clone_from": "hire-base"}, {"name": "lee", "clone_from": "default", "soul": "차분한 직원입니다."}]
    assert fake_gateway.violations == []


# -- 전용 프로필 비우기(공식 명령 + 툴셋) ------------------------------------------------------------------------------
# 받은 인자·홈·입력을 적고, Hermes처럼 `reset`은 `HERMES_HOME`의 기억 파일을 지운다. `--yes`가 없으면 묻다가 지우지 않고 0으로 끝난다.
FAKE_MEMORY_CLI = """
import json, os, sys
from pathlib import Path

here, home, argv = Path(__file__).parent, Path(os.environ["HERMES_HOME"]), sys.argv[1:]
with (here / "calls.jsonl").open("a", encoding="utf-8") as log:
    log.write(json.dumps({"argv": argv, "home": str(home), "stdin": sys.stdin.read()}) + "\\n")
if (here / ("fail-" + argv[3])).exists():
    sys.exit(1)
if argv[3:] == ["reset", "--yes"]:
    for name in ("MEMORY.md", "USER.md"):
        (home / "memories" / name).unlink(missing_ok=True)
"""
PRIVATE_FILES = ("memories/MEMORY.md", "memories/USER.md", "SOUL.md")


class MemoryCli:
    """`hermes … memory …`의 대역과, 기억·성격 파일이 든 프로필 홈들."""

    def __init__(self, folder: Path, root: Path) -> None:
        self.folder = folder
        self.homes = {"default": root, **{name: root / "profiles" / name for name in ("mira", "hejo-hire", "hejo-memory")}}
        for profile, home in self.homes.items():
            (home / "memories").mkdir(parents=True)
            for name in PRIVATE_FILES:
                (home / name).write_text(f"{profile} {name}\n", encoding="utf-8")

    @property
    def calls(self) -> list[dict]:
        path = self.folder / "calls.jsonl"
        return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []

    def files(self) -> dict[tuple[str, str], str]:
        return {(profile, name): (home / name).read_text(encoding="utf-8")
                for profile, home in self.homes.items() for name in PRIVATE_FILES if (home / name).exists()}


@pytest.fixture
def memory_cli(tmp_path, monkeypatch, public):
    folder = tmp_path / "cli"
    folder.mkdir()
    script = folder / "hermes.py"
    script.write_text(FAKE_MEMORY_CLI, encoding="utf-8")
    launch = types.ModuleType("hermes_cli.chat_launch")
    launch.hermes_command = lambda args=(): [sys.executable, str(script), *args]
    monkeypatch.setitem(sys.modules, "hermes_cli.chat_launch", launch)
    monkeypatch.setenv("HERMES_HOME", str(public.root))  # 운영 서버처럼 이 프로세스의 홈은 기본 직원의 것이다
    return MemoryCli(folder, public.root)


@pytest.mark.parametrize("name, tools, after, writes", [
    ("hejo-hire", {"hejo_head": True, "hejo_finance": True, "hejo_devroom": True, "hejo_secure_input": True, "hejo_studio": True, "web": False},
     {"hejo_head": False, "hejo_finance": False, "hejo_devroom": False, "hejo_secure_input": False, "hejo_studio": True, "web": False}, 4),
    ("hejo-memory", {"hejo_head": True, "hejo_devroom": False, "web": True},  # 목록에 있고 켜진 것만 끈다
     {"hejo_head": False, "hejo_devroom": False, "web": True}, 1),
])
def test_blank_profile_clears_only_that_profile(memory_cli, fake_gateway, gateway_pool, name, tools, after, writes):
    admin = HermesAdminAdapter(gateway_pool)
    fake_gateway.toolsets[name] = dict(tools)
    fake_gateway.toolsets["default"]["hejo_head"] = True
    before = memory_cli.files()
    assert admin.blanked == set()
    for _ in range(2):  # 여러 번 불러도 결과가 같다
        admin.blank_profile(name)
        assert memory_cli.files() == {key: text for key, text in before.items()
                                      if key not in {(name, "memories/MEMORY.md"), (name, "memories/USER.md")}}
        assert fake_gateway.toolsets[name] == after
        assert [call["name"] for call in fake_gateway.calls_of("profiles.configure")] == [name] * writes
        assert admin.blanked == {name}
    home = str(memory_cli.homes[name])
    assert memory_cli.calls == [{"argv": ["-p", name, "memory", "reset", "--yes"], "home": home, "stdin": ""},
                                {"argv": ["-p", name, "memory", "off"], "home": home, "stdin": ""}] * 2
    assert fake_gateway.toolsets["default"]["hejo_head"] is True
    assert fake_gateway.violations == []


@pytest.mark.parametrize("name", ["default", "mira", "hejo-hire2", "Hejo-Hire", "../hejo-hire", ""])
def test_blank_profile_refuses_every_other_name_before_any_command(memory_cli, fake_gateway, gateway_pool, name):
    admin = HermesAdminAdapter(gateway_pool)
    before = memory_cli.files()
    with pytest.raises(HermesError):
        admin.blank_profile(name)
    assert memory_cli.calls == [] and memory_cli.files() == before
    assert not fake_gateway.calls_of("profiles.describe") and not fake_gateway.calls_of("profiles.configure")
    assert admin.blanked == set()


@pytest.mark.parametrize("command, ran", [("reset", ["reset"]), ("off", ["reset", "off"])])
def test_blank_profile_fails_when_a_command_exits_nonzero(memory_cli, fake_gateway, gateway_pool, command, ran):
    admin = HermesAdminAdapter(gateway_pool)
    fake_gateway.toolsets["hejo-hire"] = {"hejo_head": True}
    (memory_cli.folder / f"fail-{command}").touch()
    with pytest.raises(HermesError):
        admin.blank_profile("hejo-hire")
    assert [call["argv"][3] for call in memory_cli.calls] == ran
    assert not fake_gateway.calls_of("profiles.configure") and admin.blanked == set()


def test_blank_profile_fails_when_toolsets_cannot_be_checked(memory_cli, fake_gateway, gateway_pool):
    admin = HermesAdminAdapter(gateway_pool)
    fake_gateway.unknown.add("profiles.describe")
    with pytest.raises(HermesUnsupported):
        admin.blank_profile("hejo-hire")
    assert admin.blanked == set()


def test_hung_memory_command_is_killed_and_counts_as_failure(memory_cli, gateway_pool, monkeypatch):
    admin = HermesAdminAdapter(gateway_pool)
    started, real = [], subprocess.Popen

    def popen(*args, **kwargs):
        started.append(real(*args, **kwargs))
        return started[-1]

    monkeypatch.setattr(subprocess, "Popen", popen)
    monkeypatch.setattr(sys.modules["hermes_cli.chat_launch"], "hermes_command", lambda _args: ["/bin/sleep", "60"])
    monkeypatch.setattr(hermes_admin, "MEMORY_COMMAND_SECONDS", 0.2)
    with pytest.raises(HermesUnavailable) as caught:
        admin.blank_profile("hejo-hire")
    process, = started  # 다음 명령으로 넘어가지 않는다
    assert (caught.value.reason, process.returncode) == ("command_timeout", -signal.SIGKILL)
    assert admin.blanked == set()


def test_memory_command_that_cannot_start_is_unavailable(memory_cli, gateway_pool, monkeypatch):
    admin = HermesAdminAdapter(gateway_pool)
    missing = str(memory_cli.folder / "missing")
    monkeypatch.setattr(sys.modules["hermes_cli.chat_launch"], "hermes_command", lambda args: [missing, *args])
    with pytest.raises(HermesUnavailable) as caught:
        admin.blank_profile("hejo-hire")
    assert missing not in str(caught.value) and admin.blanked == set()


def test_toolsets_read_describe_and_write_configure(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    assert [(t.name, t.enabled, t.configured) for t in admin.list_toolsets("mira")] == [("terminal", True, True), ("web", False, False)]
    admin.set_toolset("mira", "web", True)
    assert fake_gateway.calls_of("profiles.configure")[-1] == {"name": "mira", "enabled_toolsets": ["terminal", "web"]}
    assert [t.enabled for t in admin.list_toolsets("mira")] == [True, True]
    assert fake_gateway.violations == []


def test_toolset_configured_present_true_present_false_and_absent(fake_gateway, gateway_pool, public):
    # 레지스트리 표에는 이 프로세스에서 import한 툴셋만 있다: 표에 없는 file·memory는 모름 → 연결된 것으로 본다.
    fake_gateway.toolsets["mira"] = {"terminal": True, "web": False, "file": True, "memory": False}
    public.available = {"terminal": True, "web": False}
    admin = HermesAdminAdapter(gateway_pool)
    assert {t.name: t.configured for t in admin.list_toolsets("mira")} == {"file": True, "memory": True, "terminal": True, "web": False}
    public.available = {"terminal": True, "web": False, "file": False}  # 표에 있고 available이 True가 아니면 연결 필요
    assert {t.name: t.configured for t in admin.list_toolsets("mira")} == {"file": False, "memory": True, "terminal": True, "web": False}
    assert fake_gateway.violations == []


@pytest.mark.parametrize("broken", ["raises", "not_a_dict", "missing_module"])
def test_toolset_configured_is_true_when_registry_is_unreadable(fake_gateway, gateway_pool, public, monkeypatch, broken):
    if broken == "missing_module":
        monkeypatch.setitem(sys.modules, "tools.registry", None)  # import 실패
    else:
        def table():
            if broken == "raises":
                raise RuntimeError("registry boom")
            return ["terminal", "web"]

        monkeypatch.setattr(sys.modules["tools.registry"].registry, "get_available_toolsets", table)
    admin = HermesAdminAdapter(gateway_pool)
    assert [(t.name, t.enabled, t.configured) for t in admin.list_toolsets("mira")] == [("terminal", True, True), ("web", False, True)]
    assert fake_gateway.violations == []


# -- 시크릿 대화의 도구와 거절(계약 6절 **시크릿 대화**) --------------------------------------------------------------
def test_secret_toolsets_follow_that_agents_own_switches(fake_gateway, gateway_pool, public):
    fake_gateway.toolsets["mira"] = {"web": True, "clarify": True, "terminal": True, "memory": True, "x_search": False}
    fake_gateway.toolsets["default"] = {"web": False, "terminal": True}
    admin = HermesAdminAdapter(gateway_pool)
    assert sorted(admin.secret_toolsets("mira")) == sorted(secret.toolsets(admin.list_toolsets("mira")))
    assert {"search", "clarify"} <= set(admin.secret_toolsets("mira")) and "search" not in admin.secret_toolsets("default")
    assert not {"web", "terminal", "memory", "x_search"} & set(admin.secret_toolsets("mira"))
    assert ("mira", "model.options", {}) in fake_gateway.calls  # 그 직원의 모델 목록이다
    assert fake_gateway.violations == [] and public.writes == []


def test_secret_refusal_reads_the_config_of_that_agents_home_every_time(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    public.configs[_cfg_path(public, "default")] = {"memory": {"provider": "mem-example"}}
    admin.secret_toolsets("mira")  # 다른 직원의 설정은 상관없다
    with pytest.raises(HermesError, match="외부 기억"):
        admin.secret_toolsets("default")
    public.configs[_cfg_path(public, "mira")] = {"compression": {"in_place": False}}  # 대화 중에 설정이 바뀌었다
    with pytest.raises(HermesError, match="압축"):
        admin.secret_toolsets("mira")


@pytest.mark.parametrize("name", ["agent-cli", "agent-alias"])
@pytest.mark.parametrize("config", [lambda name: {"model": {"provider": name}}, lambda name: {"fallback_providers": [{"provider": name}]}])
def test_secret_refusal_knows_external_process_providers_from_the_model_list(fake_gateway, gateway_pool, public, config, name):
    public.configs[_cfg_path(public, "mira")] = config(name)
    admin = HermesAdminAdapter(gateway_pool)
    fake_gateway.providers = [{"slug": "agent-cli", "aliases": ["agent-alias"], "auth_type": "api_key", "models": []}]
    admin.secret_toolsets("mira")
    fake_gateway.providers[0]["auth_type"] = "external_process"
    with pytest.raises(HermesError, match="외부 실행기"):
        admin.secret_toolsets("mira")


def test_secret_refusal_sees_the_hidden_providers_and_the_tools_that_are_really_given(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    path = _cfg_path(public, "mira")
    fake_gateway.providers = [{"slug": "mine", "aliases": ["custom:mine"], "auth_type": "api_key", "models": []}]
    hidden = {"model_catalog": {"excluded_providers": ["agent-cli"]}}
    public.configs[path] = {"model": {"provider": "custom:mine"}, **hidden}
    admin.secret_toolsets("mira")  # 별명으로 적었어도 목록에 보이는 제공자다
    public.configs[path] = {"model": {"provider": "agent-alias"}, **hidden}
    with pytest.raises(HermesError, match="숨긴 제공자"):
        admin.secret_toolsets("mira")

    public.configs[path] = {"mcp_servers": {"search": {"url": "https://example.com"}}}
    fake_gateway.toolsets["mira"] = {"web": False}
    assert "search" not in admin.secret_toolsets("mira")  # 넘기지 않는 이름이면 섞이지 않는다
    fake_gateway.toolsets["mira"] = {"web": True}
    with pytest.raises(HermesError, match="MCP 서버 이름"):
        admin.secret_toolsets("mira")


@pytest.mark.parametrize("broken", ["read_user_config_raw", "load_config"])
def test_secret_is_refused_when_the_config_cannot_be_read(fake_gateway, gateway_pool, public, monkeypatch, broken):
    def fail(*_args):
        raise OSError("/private/example/config.yaml")

    monkeypatch.setattr(sys.modules["hermes_cli.config"], broken, fail)  # 깨진 파일이면 Hermes의 `load_config`는 기본값을 준다
    with pytest.raises(HermesError, match="설정을 읽지 못해") as caught:
        HermesAdminAdapter(gateway_pool).secret_toolsets("mira")
    assert "config.yaml" not in str(caught.value)


@pytest.mark.parametrize("providers", [None, "x"])
def test_secret_is_refused_when_the_model_list_has_no_providers(fake_gateway, gateway_pool, public, providers):
    fake_gateway.providers = providers
    with pytest.raises(HermesError, match="모델 목록을 읽지 못해"):
        HermesAdminAdapter(gateway_pool).secret_toolsets("mira")


@pytest.mark.parametrize("method", ["model.options", "profiles.describe"])
def test_secret_is_refused_when_hermes_does_not_answer(fake_gateway, gateway_pool, public, method):
    fake_gateway.trouble(method, "storage_unavailable")
    with pytest.raises(HermesError):
        HermesAdminAdapter(gateway_pool).secret_toolsets("mira")


def test_set_model_confirmation_and_failure(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    fake_gateway.expensive.add("model-example-2")
    with pytest.raises(HermesConfirmationRequired) as caught:
        admin.set_model("mira", "example-provider", "model-example-2")
    assert str(caught.value) == "비싼 모델입니다."
    assert fake_gateway.models["mira"] == ("example-provider", "model-example-1")  # 아무것도 바뀌지 않았다
    admin.set_model("mira", "example-provider", "model-example-2", confirm=True)
    assert fake_gateway.models["mira"] == ("example-provider", "model-example-2")
    assert fake_gateway.calls_of("profiles.configure")[-1]["confirm_expensive_model"] is True
    assert fake_gateway.violations == []


def test_register_project_creates_once_per_folder(fake_gateway, gateway_pool, public):
    admin = HermesAdminAdapter(gateway_pool)
    for _ in range(2):
        admin.register_project("mira", "웹", "/work/a")
    assert len(fake_gateway.calls_of("projects.create")) == 1
    assert fake_gateway.violations == []


def test_optional_surfaces_unknown_are_unsupported_only_for_that_feature(fake_gateway, gateway_pool, public):
    fake_gateway.unknown |= {"profiles.describe", "profiles.configure", "projects.for_cwd"}
    admin = HermesAdminAdapter(gateway_pool)
    with pytest.raises(HermesUnsupported):
        admin.list_toolsets("mira")
    with pytest.raises(HermesUnsupported):
        admin.set_model("mira", "example-provider", "model-example-2")
    with pytest.raises(HermesUnsupported):
        admin.register_project("mira", "웹", "/work/a")
    admin.create_profile("kai", description=None)  # 다른 기능은 그대로
    assert gateway_pool.compat.report()["status"] == "ok"  # 선택 표면은 호환 실패가 아니다


@async_test
async def test_service_views_show_empty_toolsets_and_toolset_put_is_hermes_error_when_unsupported(hermes_home):
    fake = FakeHermes.with_team()
    fake.toolsets_unsupported = True
    async with make_env(hermes_home, fake=fake) as env:
        info = await env.ok(await env.get("/agents/mira"))
        assert info["toolsets"] == [] and info["skills"]  # 스킬은 그대로 보인다
        config = await env.ok(await env.get("/agents/mira/config"))
        assert config["toolsets"] == [] and config["approvals"]["mode"]
        resp = await env.put("/agents/mira/toolsets/web", {"enabled": True})
        assert resp.status_code == 502 and resp.json()["error"]["code"] == "hermes_error"
