"""계약 6절. 자동 내부 프로필의 생성, 역할 분리, 기존 배정 보존."""

import asyncio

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
        assert [(call["name"], call["clone_from"]) for call in env.fake.calls_of("create_profile")] == [
            ("hejo-hire", None), ("first", "hejo-hire"), ("second", "hejo-hire"),
            ("hejo-hire", None), ("third", "hejo-hire"),
        ]
        assert await env.ok(await env.get("/hire-template")) == {"profile": ""}


@async_test
async def test_auto_hire_failure_reports_only_safe_reason(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        create = env.fake.create_profile

        def fail_source(name, **kwargs):
            if name == "hejo-hire":
                raise HermesError("private-error")
            create(name, **kwargs)

        monkeypatch.setattr(env.fake, "create_profile", fail_source)
        response = await env.post("/hire", {"template": "writer", "name": "first"})
        assert (await env.ok(response, 201))["fallback_reason"] == "internal_profile_unavailable"
        assert "private-error" not in response.text
        assert env.fake.calls_of("create_profile")[-1]["clone_from"] == "default"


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
        body = await env.ok(await env.post("/hire", {"template": "writer", "name": "first"}), 201)
        assert body["fallback_reason"] == "internal_profile_unavailable"
        assert env.fake.calls_of("create_profile")[-1]["clone_from"] == "default"
