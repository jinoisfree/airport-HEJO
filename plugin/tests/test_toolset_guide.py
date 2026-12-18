"""툴셋 한국어 설명 표(계약 1.4절 **툴셋**, 6절 **직원 정보**).

보호하는 계약: `GET /agents/{profile}`·`GET /agents/{profile}/config`의 `toolsets` 원소와 `PUT /agents/{profile}/toolsets/{name}`
응답의 `description`은 늘 있는 문자열이고 `toolset_guide.describe` 하나에서 온다(모르는 이름은 `""`). 고용 템플릿은 그대로다.
시험은 임시 HOME·HERMES_HOME에서만 돈다(conftest)."""

from __future__ import annotations

from fake_hermes import FakeHermes
from harness import async_test, make_env
from hejo_app.toolset_guide import TOOLSET_GUIDE, describe

UNKNOWN = "unknown-xyz"


def test_every_description_is_short_plain_korean_text():
    assert TOOLSET_GUIDE
    for name, text in TOOLSET_GUIDE.items():
        assert isinstance(name, str) and name and name == name.strip()
        assert isinstance(text, str) and 1 <= len(text) <= 120, name
        assert "/" not in text and "@" not in text, name
        assert text == text.strip(), name
    assert len(set(TOOLSET_GUIDE)) == len(TOOLSET_GUIDE)


def test_describe_returns_table_value_or_empty():
    for name, text in TOOLSET_GUIDE.items():
        assert describe(name) == text
    assert describe(UNKNOWN) == ""
    assert describe("") == ""


def test_team_delegation_says_personal_tools_are_restricted():
    assert "개인 업무 담당 직원만 쓸 수 있습니다" in TOOLSET_GUIDE["team-delegation"]


@async_test
async def test_three_responses_share_the_same_description(hermes_home):
    fake = FakeHermes.with_team()
    fake.toolset_configured[UNKNOWN] = True  # Hermes에는 있지만 표에는 없는 툴셋
    async with make_env(hermes_home, fake=fake) as env:
        info = await env.ok(await env.get("/agents/mira"))
        config = await env.ok(await env.get("/agents/mira/config"))
        info_rows = {t["name"]: t for t in info["toolsets"]}
        config_rows = {t["name"]: t for t in config["toolsets"]}
        assert set(info_rows) == set(config_rows) == set(fake.toolset_configured)
        for name in ("web", "code_execution", UNKNOWN):
            put = await env.ok(await env.put(f"/agents/mira/toolsets/{name}", {"enabled": True}))
            assert set(put) == {"name", "enabled", "configured", "description"}
            assert put["description"] == info_rows[name]["description"] == config_rows[name]["description"] == describe(name)
            assert put["configured"] == info_rows[name]["configured"] == config_rows[name]["configured"] == fake.toolset_configured[name]
        assert info_rows["web"]["description"] == TOOLSET_GUIDE["web"]
        assert info_rows[UNKNOWN]["description"] == ""
        for row in [*info_rows.values(), *config_rows.values()]:
            assert isinstance(row["description"], str) and row["description"] == describe(row["name"])


@async_test
async def test_config_put_response_carries_descriptions(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await env.put("/agents/mira/config", {"approvals": {"mode": "off"}}))
        assert data["toolsets"]
        assert all(t["description"] == describe(t["name"]) for t in data["toolsets"])


@async_test
async def test_hire_templates_keep_name_and_configured_only(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await env.get("/hire/templates"))
        rows = [ts for t in data["templates"] for ts in t["toolsets"]]
        assert rows and all(set(ts) == {"name", "configured"} for ts in rows)
