"""계약 6절. 자동 내부 프로필의 생성, 역할 분리, 기존 배정 보존."""

import asyncio

import pytest

from harness import async_test, make_env, new_topic
from hejo_app.runner import HermesError
from hejo_app.studio.service import ServiceChat, StudioAdmin


@async_test
async def test_auto_hire_recreates_missing_source_and_keeps_settings_unset(hermes_home):
    async with make_env(hermes_home) as env:
        for name in ("hejo-hire", "hejo-memory"):
            response = await env.post("/hire", {"template": "writer", "name": name})
            assert response.status_code == 400
        assert not env.fake.calls_of("create_profile")
        for name in ("first", "second", "third"):
            if name == "third":
                del env.fake.profiles["hejo-hire"]
            body = await env.ok(await env.post("/hire", {"template": "developer", "name": name}), 201)
            assert "fallback_reason" not in body
            assert body["needs_connection"] == [{"toolset": "code_execution"}]
        blank = ("blank_profile", "hejo-hire", None)
        assert [(kind, call["name"], call.get("clone_from")) for kind, call in env.fake.calls
                if kind in ("create_profile", "blank_profile")] == [
            ("create_profile", "hejo-hire", "default"), blank, ("create_profile", "first", "hejo-hire"),
            blank, ("create_profile", "second", "hejo-hire"),
            ("create_profile", "hejo-hire", "default"), blank, ("create_profile", "third", "hejo-hire"),
        ]
        assert await env.ok(await env.get("/hire-template")) == {"profile": ""}


@pytest.mark.parametrize("step", ["create_profile", "blank_profile"])
@async_test
async def test_auto_hire_fails_without_a_new_agent_when_the_source_is_not_ready(hermes_home, monkeypatch, step):
    async with make_env(hermes_home) as env:
        real = getattr(env.fake, step)

        def fail_source(name, **kwargs):
            if name == "hejo-hire":
                raise HermesError("private-error")
            real(name, **kwargs)

        monkeypatch.setattr(env.fake, step, fail_source)
        response = await env.post("/hire", {"template": "writer", "name": "first"})
        assert response.status_code == 502
        assert response.json()["error"] == {
            "code": "hermes_error",
            "message": "새 직원의 원본을 준비하지 못해 고용하지 않았어요. 잠시 뒤 다시 하거나 설정에서 고용 템플릿을 고르세요."}
        assert "first" not in env.fake.profiles
        assert "first" not in {row["profile"] for row in (await env.ok(await env.get("/agents")))["items"]}


@async_test
async def test_dedicated_names_excluded_from_public_roles_and_each_other(hermes_home):
    async with make_env(hermes_home) as env:
        roles = {"hejo-hire": "hire_template", "hejo-memory": "memory_profile"}
        for name in roles:
            env.fake.add_profile(name, name)
        project, topic = await new_topic(env)
        for path, key in (("/agents", "items"), ("/head/scope", "agents")):
            names = {item["profile"] for item in (await env.ok(await env.get(path)))[key]}
            assert "atlas" in names and names.isdisjoint(roles)
        finance = await env.post("/finance", {"action": "chat_state"})
        assert finance.status_code == 200 and "atlas" in finance.text
        chat = ServiceChat(env.runtime.service)
        chat.loop = asyncio.get_running_loop()
        studio = StudioAdmin(env.runtime.service, chat)
        assert await asyncio.to_thread(studio.display_name, "atlas")
        revision = (await env.ok(await env.get("/head")))["revision"]
        for name, role in roles.items():
            assert name not in finance.text
            assert await asyncio.to_thread(studio.display_name, name) is None
            assert (await env.post("/projects", {"name": "배치", "members": [name], "lead": name})).status_code == 404
            assert (await env.post(f"/projects/{project}/members", {"profiles": [name]})).status_code == 404
            assert (await env.post(f"/topics/{topic}/messages", {"text": "확인", "to": [name]})).status_code == 422
            as_head = await env.put("/head", {"profile": name, "revision": revision})
            if name == "hejo-memory":
                other = await env.put("/hire-template", {"profile": name})
            else:
                other = await env.put("/head", {"profile": "default", "memory_profile": name, "revision": revision})
            for response in (as_head, other):
                assert response.status_code == 409
                assert response.json()["error"]["details"] == {"profile": name, "role": role}
        assert not env.fake.calls_of("create_profile")


@async_test
async def test_existing_assignments_are_not_claimed_as_internal_profiles(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env)
        # 이전 설치의 프로젝트 구성원과 미배치 고용 직원.
        store = env.runtime.store
        for name in ("hejo-hire", "hejo-memory"):
            env.fake.add_profile(name, name)
        store.run("INSERT INTO project_members(project_id, profile, display_name, joined_at) VALUES (?, ?, ?, ?)",
                  (project, "hejo-hire", "기존 구성원", store.now_ts()))
        store.run("INSERT INTO hired_profiles(name, display_name, role, created_at) VALUES (?, ?, ?, ?)",
                  ("hejo-memory", "기존 직원", "writer", store.now_ts()))
        names = {row["profile"] for row in (await env.ok(await env.get("/agents")))["items"]}
        assert {"hejo-hire", "hejo-memory"} <= names
        response = await env.post("/hire", {"template": "writer", "name": "first"})
        assert (response.status_code, response.json()["error"]["code"]) == (502, "hermes_error")
        assert not env.fake.calls_of("create_profile") and not env.fake.calls_of("blank_profile")
        # 고용 템플릿을 고르면 그 원본으로 고용할 수 있다.
        env.fake.add_profile("base", "base")
        await env.ok(await env.put("/hire-template", {"profile": "base"}))
        await env.ok(await env.post("/hire", {"template": "writer", "name": "first"}), 201)
        assert [call["clone_from"] for call in env.fake.calls_of("create_profile")] == ["base"]
        assert not env.fake.calls_of("blank_profile")
