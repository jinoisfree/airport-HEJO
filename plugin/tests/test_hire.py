"""고용 템플릿 dev_lead(개발팀장)와 플러그인 툴셋 처리, 고용 뒤 훅(계약 6절 '고용', U11·U12).

보호하는 것: 템플릿 여섯 개와 dev_lead의 모양(예시 hire-templates-ok.json과 같음), 플러그인이 등록하는 툴셋 hejo_devroom은
Hermes 목록에 있으면 연결된 것으로 켜고 없으면 unavailable, dev_lead 고용 뒤에만 훅을 부르고 훅 실패는 고용을 되돌리지 않음.
"""

from __future__ import annotations

import json
import sys

from harness import REPO_ROOT, async_test, make_env
from hejo_app.hermes_admin import HermesAdminAdapter
from hejo_app.hire import (
    LEAD_TEMPLATE, TEMPLATE_IDS, ToolsetPlan, load_templates, notify_hired, plan_toolsets, plugin_toolsets,
    toolset_configured,
)
from hejo_app.runner import Skill, Toolset
from test_hermes_admin import PublicModules


@async_test
async def test_profile_name_must_match_in_full_before_creating_any_profile(hermes_home):
    async with make_env(hermes_home) as env:
        name = "a" * 64
        for invalid in ("atlas2\n", name + "\n", name + "a"):
            response = await env.post("/hire", {"template": "developer", "name": invalid})
            assert response.status_code == 400
            assert response.json()["error"]["details"] == {"field": "name"}
        assert env.fake.calls_of("create_profile") == []
        hired = await env.ok(await env.post("/hire", {"template": "developer", "name": name}), 201)
        assert hired["profile"]["name"] == name


def test_public_skill_fields_only(tmp_path, monkeypatch, gateway_pool, caplog):
    public = PublicModules(tmp_path)
    public.install(monkeypatch)
    public.configs[str(tmp_path / "profiles" / "atlas" / "config.yaml")] = {"skills": {"disabled": ["PLAN"]}}

    def skills(*, skip_disabled):
        assert skip_disabled
        return [
            {"name": "plan", "description": "계획 정리", "path": "PRIVATE_PATH", "body": "PRIVATE_BODY"},
            {"name": "archive"},
            {"name": "review", "description": {"path": "PRIVATE_PATH"}},
            {"name": ["PRIVATE_BODY"]},
            {"name": "archive"},
        ]

    monkeypatch.setattr(sys.modules["tools.skills_tool"], "find_all_skills", skills)
    listed = HermesAdminAdapter(gateway_pool).list_skills("atlas")
    assert listed == [Skill("archive"), Skill("plan", False, "계획 정리"), Skill("review")]
    assert "PRIVATE_" not in repr(listed) + caplog.text


def test_six_templates_and_dev_lead_matches_contract_example():
    templates = load_templates()
    assert len(templates) == 6 and tuple(templates) == TEMPLATE_IDS
    lead = templates["dev_lead"]
    assert (lead.label, lead.description, lead.toolsets, lead.skills) == (
        "개발팀장", "개발 요청을 정리해 Paseo에 맡기고 진행을 챙깁니다.", ("hejo_devroom",), ())
    example = json.loads((REPO_ROOT / "docs" / "api-examples" / "plugin" / "hire-templates-ok.json").read_text(encoding="utf-8"))
    shown = {t["id"]: t for t in example["response"]["templates"]}
    assert list(shown) == list(TEMPLATE_IDS)
    ex = shown["dev_lead"]
    assert (ex["label"], ex["description"], [t["name"] for t in ex["toolsets"]], ex["skills"]) == (
        lead.label, lead.description, list(lead.toolsets), list(lead.skills))


def test_plugin_toolsets_come_from_plugin_manifest(tmp_path):
    assert {"hejo_studio", "hejo_devroom", "hejo_finance"} <= plugin_toolsets()
    manifest = tmp_path / "plugin.yaml"
    manifest.write_text('name: x\nprovides_tools:\n  - "alpha"\n  - beta\n# 주석\nother:\n  - gamma\n', encoding="utf-8")
    assert plugin_toolsets(manifest) == {"alpha", "beta"}
    assert plugin_toolsets(tmp_path / "missing.yaml") == {"hejo_studio", "hejo_devroom", "hejo_finance"}


def test_plugin_toolset_is_configured_when_hermes_lists_it():
    listed = Toolset("hejo_devroom", configured=False, enabled=False)
    assert toolset_configured("hejo_devroom", listed) is True
    assert toolset_configured("hejo_devroom", None) is False  # 플러그인이 올라오지 않았다
    assert toolset_configured("browser", Toolset("browser", False, False)) is False
    assert toolset_configured("web", Toolset("web", True, False)) is True


def test_dev_lead_hire_plan_enables_hejo_devroom():
    lead = load_templates()["dev_lead"]
    # Hermes 레지스트리가 플러그인 툴셋의 available을 모르더라도 켠다
    plan = plan_toolsets(lead, {"hejo_devroom": Toolset("hejo_devroom", configured=False, enabled=False)})
    assert plan == ToolsetPlan(to_enable=("hejo_devroom",), enabled=("hejo_devroom",), unavailable=(), needs_connection=())
    already = plan_toolsets(lead, {"hejo_devroom": Toolset("hejo_devroom", configured=True, enabled=True)})
    assert already.to_enable == () and already.enabled == ("hejo_devroom",)
    missing = plan_toolsets(lead, {"web": Toolset("web", True, False)})
    assert missing.unavailable == ("hejo_devroom",) and missing.enabled == ()


def test_plan_keeps_existing_rules_for_hermes_toolsets():
    developer = load_templates()["developer"]
    available = {
        "terminal": Toolset("terminal", True, False), "file": Toolset("file", True, True),
        "code_execution": Toolset("code_execution", False, False),
    }
    plan = plan_toolsets(developer, available)
    assert plan.to_enable == ("terminal",) and plan.enabled == ("terminal", "file")
    assert plan.needs_connection == ("code_execution",) and plan.unavailable == ()
    del available["file"]
    assert plan_toolsets(developer, available).unavailable == ("file",)


def test_hook_fires_only_for_dev_lead_and_failures_do_not_raise():
    calls = []
    hook = lambda template, profile: calls.append((template, profile))  # noqa: E731
    assert notify_hired(hook, LEAD_TEMPLATE, "lead1") is True
    assert notify_hired(hook, "developer", "atlas2") is False
    assert notify_hired(None, LEAD_TEMPLATE, "lead2") is False
    assert calls == [("dev_lead", "lead1")]

    def broken(template, profile):
        raise RuntimeError("/private/example")

    assert notify_hired(broken, LEAD_TEMPLATE, "lead3") is False
