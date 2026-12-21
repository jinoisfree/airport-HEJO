"""AC7: 역할 템플릿(리서처·작가·개발자·비서·분석가)으로 Hermes 프로필을 만들어 기본 도구·스킬을 지급하고 지정 프로젝트에 배치한다.
연결이 필요한 도구는 목록으로만 표시한다.

보호하는 계약: 6절 고용, 1.4절 이름의 출처(Hermes), 12절 `profile_exists`·`template_not_found`·`hermes_unavailable`."""

from __future__ import annotations

import json

from fake_hermes import FakeHermes
from harness import REPO_ROOT, async_test, make_env
from hejo_app.hire import TEMPLATE_IDS, load_templates

# Hermes v0.21.5 소스(toolsets.py, skills/)에서 확인한 이름. 템플릿은 이 밖의 이름을 만들어 쓰지 않는다.
KNOWN_TOOLSETS = {"web", "file", "browser", "terminal", "code_execution", "memory", "todo", "clarify"}
KNOWN_SKILLS = {"arxiv"}


PLUGIN_TOOLSETS = {"hejo_devroom"}  # 이 플러그인이 등록하는 툴셋(plugin.yaml provides_tools)


def test_five_templates_use_only_names_confirmed_in_hermes_source():
    templates = load_templates()
    assert tuple(templates) == TEMPLATE_IDS == ("researcher", "writer", "developer", "assistant", "analyst", "dev_lead")
    assert [t.label for t in templates.values()] == ["리서처", "작가", "개발자", "비서", "분석가", "개발팀장"]
    for t in templates.values():
        known = KNOWN_TOOLSETS | (PLUGIN_TOOLSETS if t.id == "dev_lead" else set())
        assert t.toolsets and set(t.toolsets) <= known and len(set(t.toolsets)) == len(t.toolsets)
        assert set(t.skills) <= KNOWN_SKILLS
    raw = json.loads((REPO_ROOT / "plugin" / "hejo_app" / "templates.json").read_text(encoding="utf-8"))
    assert [t["id"] for t in raw["templates"]] == list(TEMPLATE_IDS)  # 파일이 원본이다


@async_test
async def test_templates_endpoint_lists_five_roles_with_host_configured_flags(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        body = await env.ok(await env.get("/hire/templates"))
        assert [t["id"] for t in body["templates"]] == list(TEMPLATE_IDS)
        by_id = {t["id"]: t for t in body["templates"]}
        assert {ts["name"]: ts["configured"] for ts in by_id["developer"]["toolsets"]} == {"terminal": True, "file": True, "code_execution": False}
        assert by_id["researcher"]["skills"] == ["arxiv"] and by_id["writer"]["skills"] == []
        fake.toolset_configured["browser"] = True  # configured는 그 호스트의 실제 값을 따른다
        again = await env.ok(await env.get("/hire/templates"))
        assert {ts["name"]: ts["configured"] for ts in again["templates"][0]["toolsets"]}["browser"] is True


@async_test
async def test_hire_creates_profile_enables_configured_tools_lists_unconfigured_and_places_in_project(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project = await env.ok(await env.post("/projects", {"name": "배치"}), 201)
        body = await env.ok(await env.post("/hire", {"template": "developer", "name": "atlas2", "display_name": "Atlas2", "project_id": project["id"]}), 201)
        assert body == {
            "profile": {"name": "atlas2", "display_name": "Atlas2", "role": "developer"}, "project_id": project["id"],
            "toolsets_enabled": ["terminal", "file"], "toolsets_unavailable": [], "needs_connection": [{"toolset": "code_execution"}],
            "skills_enabled": [], "skills_unavailable": [],
        }
        assert fake.calls_of("create_profile")[-1] == {"name": "atlas2", "description": "코드를 읽고 고칩니다.", "clone_from": "hejo-hire"}
        enabled = {c["name"] for c in fake.calls_of("set_toolset") if c["enabled"] and c["profile"] == "atlas2"}
        assert enabled == {"terminal", "file"}  # 연결이 필요한 도구는 켜지 않고 목록으로만 알린다
        member = (await env.ok(await env.get(f"/projects/{project['id']}")))["members"][0]
        assert (member["profile"], member["display_name"], member["role"]) == ("atlas2", "Atlas2", "developer")
        # 고용한 직원은 이제 멤버 배치에도 쓸 수 있다(Hermes 목록에 생겼다)
        other = await env.ok(await env.post("/projects", {"name": "둘째", "members": ["atlas2"]}), 201)
        assert other["members"][0]["display_name"] == "Atlas2" and other["members"][0]["role"] == "developer"


@async_test
async def test_hire_without_project_and_skill_handling(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        body = await env.ok(await env.post("/hire", {"template": "researcher", "name": "nova2"}), 201)
        assert body["project_id"] is None and body["profile"]["display_name"] == "nova2"
        assert body["toolsets_enabled"] == ["web", "file"] and body["needs_connection"] == [{"toolset": "browser"}]
        assert body["skills_enabled"] == ["arxiv"]
        assert {c["name"] for c in fake.calls_of("set_skill")} == {"arxiv"}
        # Hermes에 없는 스킬·툴셋 이름은 만들어 내지 않고 unavailable로 드러낸다
        fake.skill_names = []
        del fake.toolset_configured["file"]
        body = await env.ok(await env.post("/hire", {"template": "researcher", "name": "nova3"}), 201)
        assert body["skills_unavailable"] == ["arxiv"] and body["toolsets_unavailable"] == ["file"]
        assert body["toolsets_enabled"] == ["web"]


@async_test
async def test_hire_errors_leave_no_side_effects(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        cases = [
            ({"template": "developer", "name": "atlas"}, 409, "profile_exists"),
            ({"template": "developer", "name": "default"}, 409, "profile_exists"),
            ({"template": "developer", "name": "Atlas Two"}, 400, "invalid_request"),
            ({"template": "developer", "name": ""}, 400, "invalid_request"),
            ({"template": "developer", "name": "x" * 65}, 400, "invalid_request"),
            ({"template": "developer"}, 400, "invalid_request"),
            ({"name": "newbie"}, 400, "invalid_request"),
            ({"template": "pilot", "name": "pilot1"}, 404, "template_not_found"),
            ({"template": "developer", "name": "dev1", "project_id": "proj_missing"}, 404, "project_not_found"),
            ({"template": "developer", "name": "dev1", "extra": 1}, 400, "invalid_request"),
        ]
        for body, status, code in cases:
            resp = await env.post("/hire", body)
            assert (resp.status_code, resp.json()["error"]["code"]) == (status, code), body
        assert fake.calls_of("create_profile") == []  # 어느 오류도 프로필을 만들지 않았다
        fake.unavailable = True
        for resp in (await env.get("/hire/templates"), await env.post("/hire", {"template": "developer", "name": "dev9"})):
            assert (resp.status_code, resp.json()["error"]["code"]) == (503, "hermes_unavailable")
