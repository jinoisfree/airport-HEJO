"""관제실(작업 head-control-room, 계약 V7.6 6절 **관제실**).

보호하는 계약: 헤드를 처음 지정할 때 관제실 하나만 생긴다(여러 번·다른 헤드로 바꿔도 하나), 구성원·담당은 헤드 지정을 따른다,
해제해도 관제실과 주제는 남고 구성원만 빈다, `GET /projects` 목록에 없다, 일반 프로젝트 경로로 바꾸거나 지울 수 없다(400),
V7.5 DB(헤드는 지정됐는데 관제실이 없음)는 `GET /head`가 만든다, 관제실의 글은 언제나 헤드가 받고 헤드 기억에 정리된다.
"""

from __future__ import annotations

import asyncio
import os

from fake_hermes import Complete, FakeHermes
from hejo_app import head_space, workspace as workspace_mod
from harness import Env, async_test, make_env, new_topic, send

from .test_acceptance_head import HEAD, SCRIBE, assign, digest, head_session, memory, reply, summary, tool, turns

HEAD_PROJECT = {"kind": "head", "name": "관제실"}


async def head_view(env: Env) -> dict:
    return await env.ok(await env.get("/head"))


async def project(env: Env, project_id: str) -> dict:
    return await env.ok(await env.get(f"/projects/{project_id}"))


def team() -> FakeHermes:
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    fake.add_profile(HEAD, "Hermes")
    return fake


@async_test
async def test_space_is_created_on_first_assign_follows_the_head_and_survives_clear(tmp_path):
    async with make_env(tmp_path, fake=team()) as env:
        general, _ = await new_topic(env, ("mira",))
        assert (await head_view(env))["project_id"] is None  # 헤드를 지정한 적이 없으면 관제실도 없다

        first = await assign(env)
        space_id = first["project_id"]
        assert isinstance(space_id, str) and space_id
        space = await project(env, space_id)
        assert {k: space[k] for k in HEAD_PROJECT} == HEAD_PROJECT
        assert (space["lead_profile"], [m["profile"] for m in space["members"]]) == (HEAD, [HEAD])
        assert space["members"][0]["display_name"] == "Hermes"
        home = os.path.realpath(os.path.expanduser("~"))
        assert space["workspace_path"] == ""  # 관제실은 작업 폴더가 없다
        assert not os.path.exists(os.path.join(home, "HEJO", "관제실"))
        assert workspace_mod.ensure_all(env.runtime.store) == 0  # 시작 때 빈 폴더 채우기에서도 빠진다
        assert (await project(env, space_id))["workspace_path"] == ""
        store = env.runtime.store
        assert store.scalar("SELECT value FROM meta WHERE key = 'head_project_id'") == space_id

        listed = (await env.ok(await env.get("/projects")))["items"]
        assert [p["id"] for p in listed] == [general]

        # 다른 헤드로 바꿔도 관제실은 하나이고 구성원·담당이 새 헤드로 바뀐다
        switched = await assign(env, profile="atlas")
        assert switched["project_id"] == space_id
        space = await project(env, space_id)
        assert (space["lead_profile"], [m["profile"] for m in space["members"]]) == ("atlas", ["atlas"])
        assert store.scalar("SELECT COUNT(*) FROM projects WHERE kind = 'head'") == 1

        # 해제해도 관제실과 주제는 남고 구성원·담당만 빈다
        topic = await env.ok(await env.post(f"/projects/{space_id}/topics", {"title": "오늘 할 일"}), 201)
        revision = (await head_view(env))["revision"]
        cleared = await env.ok(await env.put("/head", {"profile": "", "revision": revision}))
        assert cleared["project_id"] == space_id
        space = await project(env, space_id)
        assert (space["lead_profile"], space["members"], space["topic_count"]) == (None, [], 1)
        assert (await env.get(f"/topics/{topic['id']}")).status_code == 200


@async_test
async def test_general_project_routes_cannot_change_or_delete_the_space(tmp_path):
    async with make_env(tmp_path, fake=team()) as env:
        space_id = (await assign(env))["project_id"]
        template = (await env.ok(await env.get("/hire/templates")))["templates"][0]["id"]
        refused = [
            await env.request("PATCH", f"/projects/{space_id}", body={"name": "다른 이름"}),
            await env.delete(f"/projects/{space_id}"),
            await env.post(f"/projects/{space_id}/members", {"profiles": ["mira"]}),
            await env.delete(f"/projects/{space_id}/members/{HEAD}"),
            await env.put(f"/projects/{space_id}/lead", {"profile": HEAD}),
            await env.delete(f"/projects/{space_id}/lead"),
            await env.put(f"/projects/{space_id}/customer-channel", {"profile": HEAD, "sources": ["telegram"]}),
            await env.delete(f"/projects/{space_id}/customer-channel"),
            await env.post("/hire", {"template": template, "name": "newbie", "project_id": space_id}),
        ]
        for response in refused:
            assert response.status_code == 400
            assert response.json()["error"]["code"] == "invalid_request"
        space = await project(env, space_id)
        assert (space["name"], space["lead_profile"], [m["profile"] for m in space["members"]]) == ("관제실", HEAD, [HEAD])
        assert space["customer_channel"] is None
        assert "newbie" not in env.fake.profiles  # 거절된 고용은 프로필을 만들지 않는다


@async_test
async def test_v75_database_gets_its_space_on_get_head(tmp_path):
    async with make_env(tmp_path, fake=team()) as env:
        await assign(env)
        store = env.runtime.store
        store.run("DELETE FROM project_members WHERE project_id IN (SELECT id FROM projects WHERE kind = 'head')")
        store.run("DELETE FROM projects WHERE kind = 'head'")  # V7.5까지는 관제실이 없었다
        store.run("DELETE FROM meta WHERE key = 'head_project_id'")
        view = await head_view(env)
        assert view["project_id"] and view["project_id"] == (await head_view(env))["project_id"]
        space = await project(env, view["project_id"])
        assert (space["kind"], space["lead_profile"]) == ("head", HEAD)
        assert store.scalar("SELECT COUNT(*) FROM projects WHERE kind = 'head'") == 1


@async_test
async def test_messages_in_the_space_go_to_the_head_and_become_head_memory(tmp_path):
    async with make_env(tmp_path, fake=team()) as env:
        space_id = (await assign(env))["project_id"]
        topic = await env.ok(await env.post(f"/projects/{space_id}/topics", {"title": "오늘 할 일"}), 201)
        await send(env, topic["id"], "오늘은 랜딩 오픈 공지부터 하자")
        await env.idle()
        assert turns(env, HEAD) and turns(env, HEAD)[-1]["text"].endswith("오늘은 랜딩 오픈 공지부터 하자")

        env.fake.script(SCRIBE, reply(summary("관제실: 랜딩 오픈 공지 먼저", keywords=("공지",))))
        await digest(env)
        lines = [m["line"] for m in await memory(env)]
        assert "관제실: 랜딩 오픈 공지 먼저" in lines


@async_test
async def test_head_connect_cannot_target_the_space(tmp_path):
    async with make_env(tmp_path, fake=team()) as env:
        space_id = (await assign(env))["project_id"]
        own = await env.ok(await env.post(f"/projects/{space_id}/topics", {"title": "오늘 할 일"}), 201)
        _, general_topic = await new_topic(env, ("default", "mira"))
        env.fake.script(HEAD, Complete(text="알겠습니다"))
        await send(env, general_topic, "관제실로 넘겨 봐", ["default"])
        await env.idle()
        session = head_session(env)
        store = env.runtime.store
        counts = (store.scalar("SELECT COUNT(*) FROM topics"), store.scalar("SELECT COUNT(*) FROM messages"))
        for refused in (dict(profile="mira", project_id=space_id, title="새 주제"), dict(profile="mira", topic_id=own["id"]),
                        dict(profile=HEAD, project_id=space_id, title="새 주제"), dict(profile=HEAD, topic_id=own["id"])):
            assert tool(env, session, action="connect", **refused)["ok"] is False
        assert (store.scalar("SELECT COUNT(*) FROM topics"), store.scalar("SELECT COUNT(*) FROM messages")) == counts


@async_test
async def test_space_failure_does_not_block_the_head(tmp_path, monkeypatch):
    """관제실을 맞추지 못해도(저장소 오류 등) 헤드 지정·조회는 된다(관제실만 없음). 다시 되면 다음 조회가 만든다."""
    async with make_env(tmp_path, fake=team()) as env:
        def broken(*args, **kwargs):
            raise RuntimeError("저장소 오류")

        monkeypatch.setattr(head_space, "sync", broken)
        assigned = await assign(env)
        assert (assigned["profile"], assigned["project_id"]) == (HEAD, None)
        view = await head_view(env)
        assert (view["profile"], view["project_id"]) == (HEAD, None)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM projects WHERE kind = 'head'") == 0

        monkeypatch.undo()
        space_id = (await head_view(env))["project_id"]
        assert space_id and (await project(env, space_id))["lead_profile"] == HEAD


@async_test
async def test_get_waiting_on_hermes_does_not_restore_a_cleared_head(tmp_path):
    """`GET /head`가 Hermes 프로필을 기다리는 사이 헤드를 해제하면, 깨어난 조회는 옛 헤드가 아니라 해제 상태로 맞춘다."""
    async with make_env(tmp_path, fake=team()) as env:
        space_id = (await assign(env))["project_id"]
        service = env.runtime.service
        original = service._profiles
        entered, release = asyncio.Event(), asyncio.Event()

        async def slow_profiles(*args, **kwargs):
            entered.set()
            await release.wait()
            return await original(*args, **kwargs)

        service._profiles = slow_profiles
        pending = asyncio.ensure_future(env.get("/head"))
        await entered.wait()
        service._profiles = original
        revision = env.runtime.head.mem.state().revision
        cleared = await env.ok(await env.put("/head", {"profile": "", "revision": revision}))
        assert cleared["profile"] == ""
        release.set()
        assert (await pending).status_code == 200
        space = await project(env, space_id)
        assert (space["lead_profile"], space["members"]) == (None, [])
