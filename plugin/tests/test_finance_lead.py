"""금융 총괄 지정과 내장 금융 공간(수락 시험 T1).

보호하는 계약: 6절 **내장 금융 공간**(처음 쓸 때 하나만, 목록에서 제외, 일반 프로젝트 경로로 변경 불가, 구성원은 지정을 따라감),
17절 **금융 총괄 대화**(chat_state·chat_assign의 모양, 이름 규칙, 툴셋 hejo_finance 켜기·끄기, tool ready·unsupported,
사라진 프로필은 빈 값, 오래된 revision·없는 프로필·모르는 필드 400), 10절(`projects.kind`, meta `finance_project_id`).
"""

from __future__ import annotations

import os

import pytest

from fake_hermes import FakeHermes
from finance_agent_util import assign, chat_state, finance, finance_session, rejected
from harness import async_test, make_env, messages, new_topic
from hejo_app.finance_store import state_for
from hejo_app.runner import HermesError

TOOLSET = "hejo_finance"


def tool_fake() -> FakeHermes:
    fake = FakeHermes.with_team()
    fake.toolset_configured[TOOLSET] = True  # 이 Hermes가 플러그인 툴셋을 보여 준다(도구 등록됨)
    return fake


def toolset_calls(fake: FakeHermes) -> list[tuple[str, bool]]:
    return [(c["profile"], c["enabled"]) for c in fake.calls_of("set_toolset") if c["name"] == TOOLSET]


async def project(env, project_id):
    return await env.ok(await env.get(f"/projects/{project_id}"))


# -- 내장 금융 공간 -----------------------------------------------------------------------------------------------
@async_test
async def test_finance_space_is_created_once_before_any_lead_and_hidden_from_the_project_list(hermes_home):
    async with make_env(hermes_home, fake=tool_fake()) as env:
        general, _ = await new_topic(env, ("mira",))
        head, agents = await chat_state(env)
        again, _ = await chat_state(env)
        assert head == again == {"type": "chat_state", "profile": "", "revision": "0", "project_id": head["project_id"], "tool": "ready"}
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM projects WHERE kind = 'finance'") == 1
        assert store.scalar("SELECT value FROM meta WHERE key = 'finance_project_id'") == head["project_id"]
        assert store.schema_version == 4

        space = await project(env, head["project_id"])
        assert (space["kind"], space["name"], space["members"], space["lead_profile"]) == ("finance", "금융", [], None)
        home = os.path.realpath(os.path.expanduser("~"))
        assert space["workspace_path"] == os.path.join(home, "HEJO", "금융") and os.path.isdir(space["workspace_path"])

        listed = (await env.ok(await env.get("/projects")))["items"]
        assert [p["id"] for p in listed] == [general] and listed[0]["kind"] == "general"
        assert {a["profile"] for a in agents} == set(env.fake.profiles)


@async_test
async def test_chat_assign_before_chat_state_also_creates_the_single_space(hermes_home):
    async with make_env(hermes_home, fake=tool_fake()) as env:
        assert await finance(env, "chat_assign", revision="0", profile="nova") == []
        head, _ = await chat_state(env)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM projects WHERE kind = 'finance'") == 1
        assert (head["profile"], head["revision"]) == ("nova", "1")
        assert [m["profile"] for m in (await project(env, head["project_id"]))["members"]] == ["nova"]


# -- 이름 규칙 ---------------------------------------------------------------------------------------------------
@async_test
async def test_agent_names_follow_hired_name_then_hermes_name_then_profile_id(hermes_home):
    fake = tool_fake()
    fake.add_profile("zed", "")  # Hermes 표시 이름이 없는 직원
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.post("/hire", {"template": "analyst", "name": "sky", "display_name": "하늘"}), 201)
        _, agents = await chat_state(env)
        names = {a["profile"]: a["name"] for a in agents}
        assert names["sky"] == "하늘"      # 고용 때 정한 이름
        assert names["nova"] == "Nova"     # Hermes 표시 이름
        assert names["zed"] == "zed"       # 프로필 id
        listed = {a["profile"]: a["display_name"] for a in (await env.ok(await env.get("/agents")))["items"]}
        assert names == listed  # 일반 채팅(AgentSummary.display_name)과 같은 값

        project_id = await assign(env, "sky")
        (member,) = (await project(env, project_id))["members"]
        assert (member["profile"], member["display_name"]) == ("sky", "하늘")


# -- 지정·교체·해제 ----------------------------------------------------------------------------------------------
@async_test
async def test_assign_replace_and_release_move_the_only_member_and_the_toolset(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        project_id = await assign(env, "nova")
        space = await project(env, project_id)
        assert [m["profile"] for m in space["members"]] == ["nova"] and space["lead_profile"] == "nova"
        assert toolset_calls(fake) == [("nova", True)]
        topic_id, _ = await finance_session(env, "nova", "이번 달 지출 어때?")

        await assign(env, "mira")  # 교체: 새 총괄에 켜고 이전 총괄에서 끈다
        space = await project(env, project_id)
        assert [m["profile"] for m in space["members"]] == ["mira"] and space["lead_profile"] == "mira"
        assert toolset_calls(fake) == [("nova", True), ("mira", True), ("nova", False)]
        head, _ = await chat_state(env)
        assert (head["profile"], head["revision"]) == ("mira", "2")
        # 지난 주제와 글은 남고, 다음 글은 새 총괄이 담당으로 받는다(이전 총괄은 구성원이 아니다)
        assert [m["text"] for m in await messages(env, topic_id) if m["author_kind"] == "user"] == ["이번 달 지출 어때?"]
        sent = await env.ok(await env.post(f"/topics/{topic_id}/messages", {"text": "이어서"}), 201)
        assert sent["recipient_rule"] == "lead" and sent["message"]["recipients"] == ["mira"]
        await env.idle()

        await assign(env, "")  # 해제
        space = await project(env, project_id)
        assert space["members"] == [] and space["lead_profile"] is None
        assert toolset_calls(fake)[3:] == [("mira", False)]
        head, _ = await chat_state(env)
        assert (head["profile"], head["revision"], head["project_id"]) == ("", "3", project_id)
        blocked = await env.post(f"/topics/{topic_id}/messages", {"text": "누구 있나요"})
        assert blocked.status_code == 422 and blocked.json()["error"]["code"] == "no_recipient"
        assert len(await messages(env, topic_id)) == 4  # 지난 글은 그대로


@async_test
async def test_assigning_the_same_lead_again_changes_nothing(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        await assign(env, "nova")
        assert await finance(env, "chat_assign", revision="1", profile="nova") == []
        assert (await chat_state(env))[0]["revision"] == "1" and toolset_calls(fake) == [("nova", True)]


@async_test
async def test_stale_revision_unknown_profile_and_unknown_fields_are_rejected_without_changes(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        project_id = await assign(env, "nova")
        await rejected(env, "chat_assign", revision="0", profile="mira")          # 오래된 revision
        await rejected(env, "chat_assign", revision="1", profile="ghost")         # Hermes에 없는 프로필
        await rejected(env, "chat_assign", revision="1", profile="mira", topic_id="x")
        await rejected(env, "chat_assign", revision="one", profile="mira")
        await rejected(env, "chat_assign", revision="1")
        await rejected(env, "chat_state", revision="1")
        assert (await chat_state(env))[0]["profile"] == "nova" and toolset_calls(fake) == [("nova", True)]
        assert [m["profile"] for m in (await project(env, project_id))["members"]] == ["nova"]


@pytest.mark.parametrize("mode", ["not_listed", "no_toolset_surface"])
@async_test
async def test_tool_is_unsupported_when_hermes_does_not_offer_the_toolset_but_assignment_still_works(hermes_home, mode):
    fake = FakeHermes.with_team()  # 툴셋 목록에 hejo_finance가 없다(도구 등록 미지원)
    fake.toolsets_unsupported = mode == "no_toolset_surface"
    async with make_env(hermes_home, fake=fake) as env:
        assert (await chat_state(env))[0]["tool"] == "unsupported"
        project_id = await assign(env, "nova")
        head, _ = await chat_state(env)
        assert (head["profile"], head["tool"]) == ("nova", "unsupported")
        assert [m["profile"] for m in (await project(env, project_id))["members"]] == ["nova"]
        assert fake.calls_of("set_toolset") == []
        await finance_session(env, "nova")  # 도구가 없어도 대화는 된다
        assert [c["profile"] for c in fake.calls_of("run_turn")] == ["nova"]


@async_test
async def test_lead_that_disappeared_from_hermes_shows_as_empty_and_can_be_replaced(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        await assign(env, "nova")
        del fake.profiles["nova"]
        head, agents = await chat_state(env)
        assert head["profile"] == "" and head["revision"] == "1" and "nova" not in {a["profile"] for a in agents}
        assert await finance(env, "chat_assign", revision="1", profile="mira") == []
        assert (await chat_state(env))[0]["profile"] == "mira"
        assert toolset_calls(fake) == [("nova", True), ("mira", True)]  # 사라진 프로필에는 끌 대상이 없다


@async_test
async def test_failed_toolset_switch_keeps_the_previous_lead_and_turns_the_new_toolset_back_off(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        project_id = await assign(env, "nova")
        original = fake.set_toolset

        def failing(profile, name, enabled):
            if (profile, enabled) == ("nova", False):
                raise HermesError("툴셋을 끄지 못했습니다.")
            return original(profile, name, enabled)

        fake.set_toolset = failing
        response = await env.post("/finance", {"action": "chat_assign", "revision": "1", "profile": "mira"})
        assert response.status_code == 502 and response.json()["error"]["code"] == "hermes_error"
        head, _ = await chat_state(env)
        assert (head["profile"], head["revision"]) == ("nova", "1")
        assert [m["profile"] for m in (await project(env, project_id))["members"]] == ["nova"]
        assert toolset_calls(fake) == [("nova", True), ("mira", True), ("mira", False)]


@async_test
async def test_unreadable_toolsets_of_the_previous_lead_fail_before_anything_is_turned_on(hermes_home):
    fake = tool_fake()
    async with make_env(hermes_home, fake=fake) as env:
        project_id = await assign(env, "nova")
        original = fake.list_toolsets

        def failing(profile):
            if profile == "nova":
                raise HermesError("도구 목록을 읽지 못했습니다.")
            return original(profile)

        fake.list_toolsets = failing
        response = await env.post("/finance", {"action": "chat_assign", "revision": "1", "profile": "mira"})
        assert response.status_code == 502 and response.json()["error"]["code"] == "hermes_error"
        head, _ = await chat_state(env)
        assert (head["profile"], head["revision"]) == ("nova", "1")
        assert [m["profile"] for m in (await project(env, project_id))["members"]] == ["nova"]
        assert toolset_calls(fake) == [("nova", True)]  # 처음 지정 때 켠 것뿐이다


@async_test
async def test_designation_stored_by_the_previous_version_is_kept_and_members_follow_it(hermes_home):
    old = {"profile": "nova", "revision": 17, "pairs": [{"id": "q1", "month": "2026-01", "user": "예산?", "assistant": "답"}],
           "requests": {"q1": "f" * 64}}
    async with make_env(hermes_home, fake=tool_fake()) as env:
        with state_for(env.runtime.store) as state:
            state["finance_chat"] = dict(old)
        head, _ = await chat_state(env)
        assert (head["profile"], head["revision"]) == ("nova", "17")
        space = await project(env, head["project_id"])
        assert [m["profile"] for m in space["members"]] == ["nova"] and space["lead_profile"] == "nova"
        await assign(env, "mira")
        with state_for(env.runtime.store, read_only=True) as state:
            assert state["finance_chat"] == {**old, "profile": "mira", "revision": 18}  # 옛 기록은 그대로


# -- 일반 프로젝트 경로로는 바꿀 수 없다 ---------------------------------------------------------------------------
@async_test
async def test_general_project_routes_cannot_change_the_finance_space(hermes_home):
    async with make_env(hermes_home, fake=tool_fake()) as env:
        project_id = await assign(env, "nova")
        before = await project(env, project_id)
        base = f"/projects/{project_id}"
        attempts = [
            ("PATCH", base, {"name": "다른 이름"}),
            ("DELETE", base, None),
            ("POST", f"{base}/members", {"profiles": ["mira"]}),
            ("DELETE", f"{base}/members/nova", None),
            ("PUT", f"{base}/lead", {"profile": "nova"}),
            ("DELETE", f"{base}/lead", None),
            ("PUT", f"{base}/customer-channel", {"profile": "nova", "sources": ["instagram"]}),
            ("DELETE", f"{base}/customer-channel", None),
            ("POST", "/hire", {"template": "analyst", "name": "sky", "project_id": project_id}),
        ]
        for method, path, body in attempts:
            response = await env.request(method, path, body=body)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", (method, path)
        assert await project(env, project_id) == before
        assert "sky" not in env.fake.profiles
        created = await env.post("/projects", {"name": "금융 2", "kind": "finance"})  # kind는 요청 필드가 아니다
        assert created.status_code == 400
        # 그 밖의 경로는 일반 프로젝트와 같다
        topic = await env.ok(await env.post(f"{base}/topics", {"title": "연말 정산"}), 201)
        assert (await env.ok(await env.get(f"{base}/topics")))["items"][0]["id"] == topic["id"]
        renamed = await env.ok(await env.request("PATCH", f"/topics/{topic['id']}", body={"title": "연말 정산 준비"}))
        assert renamed["title"] == "연말 정산 준비"
        assert (await env.ok(await env.post(f"/topics/{topic['id']}/archive")))["archived"] is True
        assert (await env.ok(await env.get("/summary")))  # 요약·대기 목록은 금융 공간이 있어도 그대로 답한다
        assert (await env.ok(await env.get("/pending")))["items"] == []
