"""설정 줄: 프로젝트·주제. 줄로 바꾼 값이 화면의 HTTP 경로에 그대로 보이고, 되돌리면 이전 값이 보인다."""

from __future__ import annotations

from dataclasses import replace

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import async_test, new_topic, send, settle
from hejo_app.errors import ApiError
from hejo_app.head.types import Refused
from hejo_app.head_settings.row import At
from hejo_app.head_settings.rows_projects import ROWS

from .conftest import HEAD, settings_env, write_then_read

BY_KEY = {row.key: row for row in ROWS}
CARDS = {"project.delete", "topic.delete"}


async def change_and_undo(ctx, key, at, value, shown, *, expect=None):
    """바꾸고 화면(`shown`)과 견준 뒤 이전 값으로 되돌린다."""
    row = BY_KEY[key]
    expect = value if expect is None else expect
    before = await row.read(ctx, at)
    assert before != expect and not row.card(before, expect) and row.undo(before, expect)
    assert row.show(before) != row.show(expect)
    assert await write_then_read(ctx, row, at, value) == expect == await row.parse(ctx, at, value)
    assert await shown() == expect
    await row.write(ctx, at, before, False)
    assert await row.read(ctx, at) == before == await shown()


async def refused(ctx, key, at, *values):
    for value in values:
        with pytest.raises((Refused, ApiError)):
            await BY_KEY[key].parse(ctx, at, value)


def test_only_deletes_need_a_card_and_cannot_be_undone():
    assert {row.key for row in ROWS if row.card(False, True)} == CARDS
    assert {row.key for row in ROWS if not row.undo(False, True)} == CARDS | {"project.create"}
    assert {row.key for row in ROWS if row.last} == CARDS
    assert all("되돌릴 수 없" in BY_KEY[key].note(False, True) for key in CARDS)
    assert all(row.area == row.key.split(".")[0] and isinstance(row.show(None), str) for row in ROWS)


@async_test
async def test_project_fields(hermes_home, tmp_path):
    async with settings_env(hermes_home) as (env, ctx):
        pid, _ = await new_topic(env, members=("mira", "atlas"), lead="mira", name="새집")
        at = At(project_id=pid)
        folder = tmp_path / "home" / "다른 폴더"
        folder.mkdir()

        def shown(field):
            async def get():
                return (await env.ok(await env.get(f"/projects/{pid}")))[field]
            return get

        await change_and_undo(ctx, "project.name", at, "  이사  ", shown("name"), expect="이사")
        await change_and_undo(ctx, "project.description", at, "이사 준비", shown("description"))
        await change_and_undo(ctx, "project.workspace_path", at, "~/다른 폴더", shown("workspace_path"), expect=str(folder.resolve()))
        await change_and_undo(ctx, "project.lead", at, "atlas", shown("lead_profile"))
        assert await write_then_read(ctx, BY_KEY["project.lead"], at, None) is None
        assert await shown("lead_profile")() is None
        assert await BY_KEY["project.lead"].choices(ctx, at) == [None, "mira", "atlas"]

        await refused(ctx, "project.name", at, "", "  ", 3, None)
        await refused(ctx, "project.description", at, None, 3)
        await refused(ctx, "project.workspace_path", at, "/", "~/없는 폴더", None)
        await refused(ctx, "project.lead", at, HEAD, "nobody", True, ["mira"])
        with pytest.raises(ApiError):
            await BY_KEY["project.name"].write(ctx, at, "가" * 61, False)


@async_test
async def test_project_member(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        pid, _ = await new_topic(env, members=("mira",), name="새집")
        row = BY_KEY["project.member"]
        staff = {a["profile"]: a["display_name"] for a in (await env.ok(await env.get("/agents")))["items"]}
        items = await row.items(ctx, At(project_id=pid))
        assert items == {profile: (name, profile == "mira") for profile, name in staff.items()} and "atlas" in items

        def shown(profile):
            async def get():
                return profile in [m["profile"] for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"]]
            return get

        await change_and_undo(ctx, row.key, At(project_id=pid, item="atlas"), True, shown("atlas"))
        await change_and_undo(ctx, row.key, At(project_id=pid, item="mira"), False, shown("mira"))
        assert row.note(True, False) and row.note(False, True) is None
        await refused(ctx, row.key, At(project_id=pid, item="mira"), 1, None, "true")
        with pytest.raises(ApiError) as caught:
            await row.write(ctx, At(project_id=pid, item="nobody"), True, False)
        assert caught.value.code == "profile_not_found"


@async_test
async def test_app_wide_settings(hermes_home, tmp_path):
    async with settings_env(hermes_home) as (env, ctx):
        def shown(field):
            async def get():
                return (await env.ok(await env.get("/settings")))[field]
            return get

        folder = str((tmp_path / "home").resolve() / "새 자리")
        await change_and_undo(ctx, "project.default_folder", At(), "~/새 자리", shown("workspace_root"), expect=folder)
        await change_and_undo(ctx, "project.format_guide", At(), False, shown("format_guide"))
        await refused(ctx, "project.default_folder", At(), "새 자리", "", None)
        await refused(ctx, "project.format_guide", At(), 0, None)
        with pytest.raises(ApiError):  # 홈 밖은 서비스가 거절한다
            await BY_KEY["project.default_folder"].write(ctx, At(), str(tmp_path.resolve()), False)


@async_test
async def test_create_project(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        row = BY_KEY["project.create"]

        async def projects():
            return {p["name"]: p for p in (await env.ok(await env.get("/projects")))["items"]}

        for name, value in (("새집", True), ("이사", {"members": ["mira", "atlas"], "lead": "mira", "description": "준비"})):
            at = At(item=name)
            before, after = await row.read(ctx, at), await row.parse(ctx, at, value)
            assert before is None and after == ({} if value is True else value) and not row.same(before, after)
            assert (row.show(before), row.show(after)) == ("없음", "만듦")
            now = await write_then_read(ctx, row, at, value)
            assert now == {} and row.same(now, after)
            await refused(ctx, row.key, at, True)  # 같은 이름
        assert await row.items(ctx, At()) == {}
        made = await projects()
        assert made["새집"]["members"] == [] and made["새집"]["workspace_path"].endswith("/새집")
        assert [m["profile"] for m in made["이사"]["members"]] == ["mira", "atlas"]
        assert (made["이사"]["lead_profile"], made["이사"]["description"]) == ("mira", "준비")

        await refused(ctx, row.key, At(item="셋"), False, None, 1, "셋", {"name": "넷"}, {"kind": "head"})
        await refused(ctx, row.key, At(item=" "), True)
        with pytest.raises(ApiError):  # 구성원이 아닌 담당은 서비스가 거절하고 아무것도 만들지 않는다
            await write_then_read(ctx, row, At(item="셋"), {"lead": "mira"})
        assert await projects() == made


@async_test
async def test_delete_project(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        pid, _ = await new_topic(env, name="새집")
        row, at = BY_KEY["project.delete"], At(project_id=pid)
        await refused(ctx, row.key, at, False, None, 1, "true")
        await refused(ctx, row.key, At(project_id="없는것"), True)
        control_room = (await env.ok(await env.get("/head")))["project_id"]
        await refused(ctx, row.key, At(project_id=control_room), True)  # 내장 공간은 카드부터 만들지 않는다
        assert await row.read(ctx, at) is False
        assert await write_then_read(ctx, row, at, True) is True
        assert (await env.get(f"/projects/{pid}")).status_code == 404


@async_test
async def test_topic_fields(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        pid, tid = await new_topic(env, members=("mira",), name="새집")
        at = At(topic_id=tid, profile="mira")

        def shown(field):
            async def get():
                return (await env.ok(await env.get(f"/topics/{tid}")))[field]
            return get

        def setting(field):
            async def get():
                return (await env.ok(await env.get(f"/topics/{tid}/agents/mira/settings")))[field]["value"]
            return get

        await change_and_undo(ctx, "topic.title", at, " 가구 ", shown("title"), expect="가구")
        await change_and_undo(ctx, "topic.archived", at, True, shown("archived"))
        await change_and_undo(ctx, "topic.reasoning", at, "High", setting("reasoning"))
        default, *models = await BY_KEY["topic.model"].choices(ctx, at)
        assert default is None and models
        await change_and_undo(ctx, "topic.model", at, models[-1], setting("model"))
        assert await BY_KEY["topic.reasoning"].choices(ctx, at) == [None, "Low", "Medium", "High", "Max"]

        await refused(ctx, "topic.title", at, "", 1, None)
        await refused(ctx, "topic.archived", at, 1, None)
        await refused(ctx, "topic.reasoning", at, "xhigh", True, ["High"])
        await refused(ctx, "topic.model", at, "gpt", {"id": "x"}, {"provider": "", "id": "x"})
        with pytest.raises(ApiError):  # 목록에 없는 모델
            await BY_KEY["topic.model"].write(ctx, at, {"provider": "example", "id": "없는 모델"}, False)
        with pytest.raises(ApiError):  # 구성원이 아닌 직원
            await BY_KEY["topic.reasoning"].read(ctx, replace(at, profile="atlas"))


@async_test
async def test_delete_topic(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        _, tid = await new_topic(env, name="새집")
        row, at = BY_KEY["topic.delete"], At(topic_id=tid)
        await refused(ctx, row.key, at, False, None, 1)
        await refused(ctx, row.key, At(topic_id="없는것"), True)
        assert await row.read(ctx, at) is False
        assert await write_then_read(ctx, row, at, True) is True
        assert (await env.get(f"/topics/{tid}")).status_code == 404
        # 헤드가 답하는 주제를 지우는 카드는 답이 끝난 뒤 눌린다
        assert await write_then_read(ctx, row, At(topic_id=ctx.head_topic_id), True) is True


@async_test
async def test_answering_topic_is_not_archived_and_busy_ones_follow_the_service(hermes_home):
    async with settings_env(hermes_home) as (env, ctx):
        archived, own = BY_KEY["topic.archived"], At(topic_id=ctx.head_topic_id)
        with pytest.raises(Refused, match="답하는 중인 대화는 보관할 수 없습니다"):
            await archived.parse(ctx, own, True)
        assert await archived.parse(ctx, own, False) is False
        assert await archived.parse(replace(ctx, head_topic_id="다른 주제"), own, True) is True

        pid, tid = await new_topic(env, members=("mira",), name="새집")
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("끝"))
        await send(env, tid, "부탁해", ["mira"])
        await settle(env)
        for key, at, value, code in (
            ("topic.archived", At(topic_id=tid), True, "topic_busy"),
            ("topic.delete", At(topic_id=tid), True, "topic_busy"),
            ("project.member", At(project_id=pid, item="mira"), False, "member_busy"),
            ("project.delete", At(project_id=pid), True, "project_busy"),
        ):
            before = await BY_KEY[key].read(ctx, at)
            with pytest.raises(ApiError) as caught:
                await write_then_read(ctx, BY_KEY[key], at, value)
            assert caught.value.code == code and await BY_KEY[key].read(ctx, at) == before
        gate.open()
        await env.idle()
        assert await write_then_read(ctx, archived, At(topic_id=tid), True) is True


@async_test
async def test_control_room_project_is_not_changed(hermes_home):
    """헤드 대화의 기본 대상인 관제실은 서비스가 거절한다."""
    async with settings_env(hermes_home) as (env, ctx):
        at = At(project_id=(await env.ok(await env.get("/head")))["project_id"], item="mira")
        before = await env.ok(await env.get(f"/projects/{at.project_id}"))
        for key, value in (("project.name", "딴 이름"), ("project.description", "글"), ("project.lead", None), ("project.member", True)):
            with pytest.raises(ApiError):
                await write_then_read(ctx, BY_KEY[key], at, value)
        assert await env.ok(await env.get(f"/projects/{at.project_id}")) == before
