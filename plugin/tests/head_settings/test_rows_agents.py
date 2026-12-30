"""헤드가 바꾸는 설정 가운데 개발실·직원·고용 줄(계약 6절 **헤드가 바꾸는 설정**).

줄을 desk 없이 직접 부르고, 바뀌었는지는 설정 화면이 쓰는 HTTP 경로로 확인한다.
"""

from __future__ import annotations

import pytest

from harness import async_test
from hejo_app import agent_grants, runtime
from hejo_app.approval_text import McpRequest
from hejo_app.errors import ApiError
from hejo_app.head.types import Refused
from hejo_app.head_settings.row import At
from hejo_app.head_settings.rows_agents import ROWS

from .conftest import HEAD, settings_env, write_then_read

ROW = {row.key: row for row in ROWS}
WHO = "atlas"
PROVIDER = "example-provider"
PREMIUM = {"provider": PROVIDER, "id": "model-example-premium"}
WARNING = "이 모델은 비용이 높습니다. 그래도 사용할까요?"
ITEM_ROWS = {"agent.toolset": "web", "agent.skill": "arxiv", "agent.grant": "agr_none"}


def model(name):
    return {"provider": PROVIDER, "id": name}


async def config(env, who=WHO):
    return await env.ok(await env.get(f"/agents/{who}/config"))


async def switch(env, kind, name, who=WHO):
    return next(t["enabled"] for t in (await config(env, who))[kind] if t["name"] == name)


async def screen_lead(env):
    return (await env.ok(await env.post("/studio/jobs", {"command": "lead"})))["lead"]


async def refused(ctx, key, at, value):
    with pytest.raises((Refused, ApiError)) as caught:
        await ROW[key].parse(ctx, at, value)
    assert str(caught.value)


# -- 직원 기본 설정 ----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("key,given,saved,screen", [
    ("agent.model", model("model-example-2"), model("model-example-2"), lambda c: c["model"]),
    ("agent.model", f"{PROVIDER}/model-example-2", model("model-example-2"), lambda c: c["model"]),
    ("agent.reasoning", "high", "high", lambda c: c["reasoning"]),
    ("agent.approval_mode", "manual", "manual", lambda c: c["approvals"]["mode"]),
    ("agent.approval_timeout", 120, 120, lambda c: c["approvals"]["timeout"]),
    ("agent.question_timeout", 45, 45, lambda c: c["approvals"]["question_timeout"]),
], ids=["model", "model-text", "reasoning", "approval_mode", "approval_timeout", "question_timeout"])
@async_test
async def test_config_row_changes_what_the_screen_shows_and_goes_back(hermes_home, key, given, saved, screen):
    async with settings_env(hermes_home) as (env, ctx):
        row, at = ROW[key], At(profile=WHO)
        original = await config(env)
        others = await config(env, "mira")
        before = await row.read(ctx, at)
        assert before == screen(original) != saved

        assert await write_then_read(ctx, row, at, given) == saved
        changed = await config(env)
        assert screen(changed) == saved
        assert row.undo(before, saved) is True
        assert await write_then_read(ctx, row, at, before) == before
        assert await config(env) == original                    # 다른 항목은 건드리지 않는다
        assert await config(env, "mira") == others


@async_test
async def test_format_guide_follows_the_app_setting_when_null(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        row, at = ROW["agent.format_guide"], At(profile=WHO)
        assert await row.read(ctx, at) is None
        for value, screen in ((False, (False, True)), (True, (True, True)), (None, (True, False))):
            assert await write_then_read(ctx, row, at, value) is value
            shown = await config(env)
            assert (shown["format_guide"], shown["format_guide_set"]) == screen


@async_test
async def test_model_that_needs_confirmation_changes_only_when_confirmed(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.extra_models.append((PREMIUM["provider"], PREMIUM["id"]))
        env.fake.expensive_models[(PREMIUM["provider"], PREMIUM["id"])] = WARNING
        row, at = ROW["agent.model"], At(profile=WHO)
        before = (await config(env))["model"]
        with pytest.raises(ApiError) as caught:
            await write_then_read(ctx, row, at, PREMIUM, confirmed=False)
        assert (caught.value.status, caught.value.code, caught.value.message) == (409, "confirmation_required", WARNING)
        assert (await config(env))["model"] == before != PREMIUM

        assert await write_then_read(ctx, row, at, PREMIUM, confirmed=True) == PREMIUM
        assert (await config(env))["model"] == PREMIUM


@async_test
async def test_model_choices_are_the_models_of_the_screen(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        listed = (await env.ok(await env.get("/models", agent=WHO)))["models"]
        assert await ROW["agent.model"].choices(ctx, At(profile=WHO)) == [{"provider": m["provider"], "id": m["id"]} for m in listed]


# -- 카드와 되돌리기 판정 ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("key,before,after,card", [
    ("studio.lead", "mira", "atlas", False),
    ("studio.lead", "mira", None, False),
    ("agent.model", model("a"), model("b"), False),
    ("agent.model", model("a"), None, True),                   # 카드를 받을 수 있는 줄
    ("agent.reasoning", None, "high", False),
    ("agent.approval_mode", "off", "manual", True),
    ("agent.approval_mode", "smart", "off", True),
    ("agent.approval_mode", "smart", None, True),
    ("agent.approval_timeout", 300, 60, False),
    ("agent.question_timeout", 300, 60, False),
    ("agent.format_guide", None, False, False),
    ("agent.toolset", False, True, True),
    ("agent.toolset", True, False, False),
    ("agent.toolset", True, None, True),
    ("agent.skill", False, True, False),
    ("agent.grant", True, False, False),
    ("agent.managed", False, True, False),
    ("agent.hire", None, {"template": "writer", "display_name": "새별"}, True),
    ("agent.hire", None, None, True),
])
def test_card_table(key, before, after, card):
    assert ROW[key].card(before, after) is card


@pytest.mark.parametrize("key,before,after,undo", [
    ("studio.lead", None, "atlas", False),                      # 서비스에 지정 해제가 없다
    ("studio.lead", "mira", "atlas", True),
    ("agent.model", None, model("b"), False),
    ("agent.model", model("a"), model("b"), True),
    ("agent.reasoning", None, "high", True),
    ("agent.approval_mode", "manual", "off", True),
    ("agent.question_timeout", 0, 60, False),                   # 제한 없음은 서비스가 쓰기로 받지 않는다
    ("agent.question_timeout", 300, 60, True),
    ("agent.toolset", False, True, True),
    ("agent.grant", True, False, False),
    ("agent.hire", None, {"template": "writer", "display_name": "새별"}, False),
])
def test_undo_table(key, before, after, undo):
    assert ROW[key].undo(before, after) is undo


def test_every_row_has_its_target_and_area():
    assert {key: (row.area, row.needs) for key, row in ROW.items()} == {
        "studio.lead": ("studio", ()), "agent.hire": ("agent", ()),
        **{f"agent.{name}": ("agent", ("agent",)) for name in (
            "model", "reasoning", "approval_mode", "approval_timeout", "question_timeout", "format_guide", "toolset", "skill",
            "grant", "managed")},
    }
    assert {key for key, row in ROW.items() if row.items is not None} == {"agent.toolset", "agent.skill", "agent.grant", "agent.hire"}


def test_labels_are_readable():
    shown = {(key, str(value)): ROW[key].show(value) for key, value in (
        ("studio.lead", None), ("agent.model", None), ("agent.model", model("model-example-2")), ("agent.reasoning", None),
        ("agent.approval_mode", "off"), ("agent.question_timeout", 0), ("agent.approval_timeout", 60),
        ("agent.format_guide", None), ("agent.hire", None), ("agent.hire", {"template": "writer", "display_name": "새별"}))}
    assert list(shown.values()) == ["없음", "지정 없음", "model-example-2 (example-provider)", "기본값", "묻지 않기(off)", "제한 없음", "60초",
                                    "앱 설정 따름", "없음", "새별 (작가)"]
    assert "묻지 않고" in ROW["agent.approval_mode"].note("smart", "off") and ROW["agent.approval_mode"].note("off", "smart") is None
    assert "되돌릴 수 없" in ROW["agent.hire"].note(None, {})


# -- 틀린 값과 없는 직원 ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("key,value", [
    ("agent.model", model("model-missing")), ("agent.model", None), ("agent.model", "model-example-2"), ("agent.model", 3),
    ("agent.reasoning", "very-high"), ("agent.reasoning", 1),
    ("agent.approval_mode", "never"), ("agent.approval_mode", None),
    ("agent.approval_timeout", 0), ("agent.approval_timeout", 3601), ("agent.approval_timeout", "60"), ("agent.approval_timeout", True),
    ("agent.question_timeout", 0), ("agent.question_timeout", None),
    ("agent.format_guide", "no"), ("agent.format_guide", 0),
    ("agent.toolset", "on"), ("agent.toolset", None), ("agent.skill", 1), ("agent.managed", None),
    ("agent.grant", True), ("agent.grant", 0), ("agent.grant", None),
])
@async_test
async def test_wrong_value_is_refused_before_anything_is_written(hermes_home, key, value):
    async with settings_env(hermes_home) as (_env, ctx):
        await refused(ctx, key, At(profile=WHO, item=ITEM_ROWS.get(key, "")), value)


@pytest.mark.parametrize("key", [row.key for row in ROWS if row.needs == ("agent",)])
@async_test
async def test_unknown_agent_is_refused(hermes_home, key):
    async with settings_env(hermes_home) as (_env, ctx):
        with pytest.raises(ApiError) as caught:
            await ROW[key].read(ctx, At(profile="nobody", item=ITEM_ROWS.get(key, "")))
        assert caught.value.code == "profile_not_found"


@async_test
async def test_unknown_toolset_and_skill_are_refused(hermes_home):
    async with settings_env(hermes_home) as (_env, ctx):
        for key in ("agent.toolset", "agent.skill"):
            with pytest.raises(Refused):
                await ROW[key].read(ctx, At(profile=WHO, item="missing"))
            with pytest.raises(ApiError):
                await ROW[key].write(ctx, At(profile=WHO, item="missing"), True, True)


# -- 도구·스킬 ---------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("name", ["web", "browser", "hejo_devroom", "hejo_finance"])
@async_test
async def test_toolset_turns_on_and_off_like_the_screen(hermes_home, name):
    """연결이 필요한 도구(browser)와 역할용 도구도 화면은 그대로 켠다."""
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.toolset_configured.update({"hejo_devroom": True, "hejo_finance": True})
        row, at = ROW["agent.toolset"], At(profile=WHO, item=name)
        assert (await row.items(ctx, at))[name] == (name, False) and await row.read(ctx, at) is False
        assert await write_then_read(ctx, row, at, True) is True
        await env.ok(await env.put(f"/agents/mira/toolsets/{name}", {"enabled": True}))
        assert (await config(env))["toolsets"] == (await config(env, "mira"))["toolsets"]
        assert await write_then_read(ctx, row, at, False, confirmed=False) is False
        assert await switch(env, "toolsets", name) is False
        assert "browser" in await row.choices(ctx, At(profile=WHO))


@async_test
async def test_head_cannot_turn_off_its_own_head_tool(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.toolset_configured["hejo_head"] = True
        row = ROW["agent.toolset"]
        for who in (HEAD, WHO):
            await env.ok(await env.put(f"/agents/{who}/toolsets/hejo_head", {"enabled": True}))
        for confirmed in (False, True):
            with pytest.raises(ApiError) as caught:
                await write_then_read(ctx, row, At(profile=HEAD, item="hejo_head"), False, confirmed=confirmed)
            assert (caught.value.status, caught.value.code) == (409, "head_tool_required")
        assert await switch(env, "toolsets", "hejo_head", HEAD) is True
        assert await write_then_read(ctx, row, At(profile=WHO, item="hejo_head"), False) is False      # 헤드가 아니면 끌 수 있다


@async_test
async def test_skill_turns_on_and_off(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        row, at = ROW["agent.skill"], At(profile=WHO, item="arxiv")
        assert await row.items(ctx, at) == {s["name"]: (s["name"], s["enabled"]) for s in (await config(env))["skills"]}
        for value in (True, False):
            assert await write_then_read(ctx, row, at, value, confirmed=False) is value
            assert await switch(env, "skills", "arxiv") is value


# -- 기억해 둔 허락, 관제탑 관리 ------------------------------------------------------------------------------------------
@async_test
async def test_grant_is_taken_back_and_named_by_server_and_tool(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        for tool in ("delete_page", "update_page"):
            agent_grants.add(env.runtime.store, WHO, McpRequest("notes", tool))
        listed = (await env.ok(await env.get(f"/agents/{WHO}/grants")))["items"]
        row = ROW["agent.grant"]
        assert await row.items(ctx, At(profile=WHO)) == {g["id"]: (f"notes의 {g['tool']}", True) for g in listed}

        at = At(profile=WHO, item=listed[0]["id"])
        assert await row.read(ctx, at) is True
        assert await row.read(ctx, At(profile="mira", item=at.item)) is False          # 다른 직원의 허락은 보이지 않는다
        assert await write_then_read(ctx, row, at, False, confirmed=False) is False
        assert (await env.ok(await env.get(f"/agents/{WHO}/grants")))["items"] == listed[1:]


@async_test
async def test_managed_switch_and_the_head_itself(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        async def screen():
            return {a["profile"]: a["managed"] for a in (await env.ok(await env.get("/head/scope")))["agents"]}

        row, at = ROW["agent.managed"], At(profile=WHO)
        original = await screen()
        assert await row.read(ctx, at) is original[WHO] is True
        assert await write_then_read(ctx, row, at, False, confirmed=False) is False
        assert await screen() == {**original, WHO: False}
        assert await write_then_read(ctx, row, at, True, confirmed=False) is True
        with pytest.raises(ApiError) as caught:
            await write_then_read(ctx, row, At(profile=HEAD), False)
        assert caught.value.code == "head_scope_conflict"
        assert await screen() == original


# -- 고용 --------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("value,shown", [
    ({"template": "researcher", "display_name": " 새별 "}, "새별"), ({"template": "researcher"}, "newbie"),
])
@async_test
async def test_hire_reads_nothing_before_and_the_new_agent_after(hermes_home, value, shown):
    async with settings_env(hermes_home) as (env, ctx):
        row, at = ROW["agent.hire"], At(item="newbie")
        parsed = await row.parse(ctx, at, value)
        assert await row.read(ctx, at) is None                    # 값을 검사해도 만들지 않는다
        assert await write_then_read(ctx, row, at, value) == parsed == {"template": "researcher", "display_name": shown}
        hired = next(a for a in (await env.ok(await env.get("/agents")))["items"] if a["profile"] == "newbie")
        assert (hired["display_name"], hired["role"]) == (shown, "researcher")
        assert await switch(env, "toolsets", "web", "newbie") is True
        await refused(ctx, "agent.hire", at, value)               # 이제 있는 이름이다


@pytest.mark.parametrize("name,value", [
    ("mira", {"template": "writer"}), ("", {"template": "writer"}), ("Bad Name", {"template": "writer"}),
    ("newbie", {}), ("newbie", {"template": "chef"}), ("newbie", {"template": ["writer"]}), ("newbie", True),
    ("newbie", {"template": "writer", "display_name": " "}), ("newbie", {"template": "writer", "project_id": "prj_1"}),
])
@async_test
async def test_hire_refuses_taken_names_and_wrong_values(hermes_home, name, value):
    async with settings_env(hermes_home) as (env, ctx):
        before = await env.ok(await env.get("/agents"))
        await refused(ctx, "agent.hire", At(item=name), value)
        assert await env.ok(await env.get("/agents")) == before


@async_test
async def test_hire_choices_name_every_template(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        text = await ROW["agent.hire"].choices(ctx, At())
        templates = (await env.ok(await env.get("/hire/templates")))["templates"]
        assert all(f"{t['id']}({t['label']})" in text for t in templates)


# -- 개발팀장 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_lead_changes_and_goes_back(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        env.fake.toolset_configured["hejo_devroom"] = True
        runtime._attach_local_studio(env.runtime)
        row, at = ROW["studio.lead"], At()
        assert await row.read(ctx, at) is None and await screen_lead(env) is None
        assert {"mira", "atlas"} <= set(await row.choices(ctx, at))
        for who, other in (("mira", "atlas"), ("atlas", "mira"), ("mira", "atlas")):      # 마지막은 되돌리기
            assert await write_then_read(ctx, row, at, who, confirmed=False) == who
            assert (await screen_lead(env))["profile"] == who
            assert await switch(env, "toolsets", "hejo_devroom", who) is True
            assert await switch(env, "toolsets", "hejo_devroom", other) is False
        for value in (None, "nobody", 1, ["mira"]):
            await refused(ctx, "studio.lead", at, value)
        assert (await screen_lead(env))["profile"] == "mira"


@async_test
async def test_lead_without_a_dev_studio_is_refused_in_plain_words(hermes_home):
    async with settings_env(hermes_home) as (_env, ctx):
        assert ctx.service.studio_jobs is None
        for call in (ROW["studio.lead"].read(ctx, At()), ROW["studio.lead"].write(ctx, At(), "mira", False)):
            with pytest.raises(Refused, match="아직 개발팀장을 지정할 준비가 되지 않았어요"):
                await call
