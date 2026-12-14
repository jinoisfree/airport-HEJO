"""관리 요청의 중복·불완전 응답·저장 실패를 가짜 공개 표면으로 검사한다."""

import sys
from unittest.mock import Mock

import pytest

from hejo_app.hermes_admin import HermesAdminAdapter
from hejo_app.runner import HermesError
from test_hermes_admin import PublicModules


@pytest.fixture
def modules(hermes_home, monkeypatch):
    public = PublicModules(hermes_home)
    public.install(monkeypatch)
    return public


@pytest.mark.parametrize("responses", [
    [{"ok": False, "name": "sample"}],
    [{"ok": True, "name": "other"}],
    [{"ok": True, "name": "sample"}, {"profiles": []}],
])
def test_unconfirmed_creation_is_not_retried(responses):
    pool = Mock()
    pool.call.side_effect = responses
    with pytest.raises(HermesError):
        HermesAdminAdapter(pool).create_profile("sample", description=None)
    assert [call.args[1] for call in pool.call.call_args_list].count("profiles.create") == 1


@pytest.mark.parametrize("rows", [
    [{"name": "web", "enabled": False}, {"name": "terminal", "enabled": "false"}],
    [{"name": "web", "enabled": False}, {"name": "web", "enabled": True}],
    [{"name": "terminal", "enabled": True}],
])
def test_incomplete_toolsets_do_not_replace_the_list(rows):
    pool = Mock()
    pool.call.return_value = {"name": "sample", "toolsets": rows}
    with pytest.raises(HermesError):
        HermesAdminAdapter(pool).set_toolset("sample", "web", True)
    pool.call.assert_called_once_with("default", "profiles.describe", {"name": "sample"})


def test_toolset_success_requires_readback():
    pool = Mock()
    before = {"name": "sample", "toolsets": [{"name": "web", "enabled": False}]}
    pool.call.side_effect = [before, {"ok": True, "applied": {"toolsets": True}}, before]
    with pytest.raises(HermesError):
        HermesAdminAdapter(pool).set_toolset("sample", "web", True)


def test_toolset_availability_uses_target_home(modules, monkeypatch, gateway_pool):
    home = modules.root / "profiles" / "mira"
    modules.configs[str(home / "config.yaml")] = {"connected": True}
    registry = sys.modules["tools.registry"].registry
    config = sys.modules["hermes_cli.config"]
    monkeypatch.setattr(registry, "get_available_toolsets", lambda: {
        "terminal": {"available": config.load_config().get("connected")},
        "web": {"available": "false"},
    })
    admin = HermesAdminAdapter(gateway_pool)
    assert {t.name: t.configured for t in admin.list_toolsets("mira")} == {"terminal": True, "web": False}


def test_repeated_edits_do_not_repeat_writes(modules, gateway_pool, fake_gateway):
    admin = HermesAdminAdapter(gateway_pool)
    home = modules.root / "profiles" / "mira"
    modules.skills[str(home)] = ["plan"]
    modules.configs[str(home / "config.yaml")] = {"model": {"provider": "example-provider", "default": "model-example-1"}}
    for _ in range(2):
        admin.set_toolset("mira", "web", True)
        admin.set_skill("mira", "plan", False)
        admin.update_config("mira", {"approvals": {"timeout": 90}})
        admin.set_model("mira", "example-provider", "model-example-1")
    assert fake_gateway.calls_of("profiles.configure") == [{"name": "mira", "enabled_toolsets": ["terminal", "web"]}]
    assert len(modules.writes) == 2
    assert modules.configs[str(home / "config.yaml")]["skills"]["disabled"] == ["plan"]


def test_silent_write_failure_is_detected(modules, monkeypatch):
    modules.skills[str(modules.root)] = ["plan"]
    monkeypatch.setattr(sys.modules["hermes_cli.config"], "atomic_config_write", lambda path, data: None)
    admin = HermesAdminAdapter(Mock())
    with pytest.raises(HermesError):
        admin.update_config("default", {"agent": {"reasoning_effort": "low"}})
    with pytest.raises(HermesError):
        admin.set_skill("default", "plan", False)


@pytest.mark.parametrize("response", [None, {"ok": False, "applied": {"model": True}},
                                      {"ok": True, "applied": {"model": "false"}}])
def test_model_requires_explicit_success(modules, response):
    pool = Mock()
    pool.call.return_value = response
    with pytest.raises(HermesError):
        HermesAdminAdapter(pool).set_model("default", "example-provider", "model-example-2")
    assert pool.call.call_count == 1
