"""로그인별 실제 HTTP 경로와 가짜 Paseo에서 SSE까지의 한 주기를 확인한다."""

import asyncio
import json
import time
from types import SimpleNamespace
from uuid import uuid4

from harness import async_test, make_env
from test_head_dev_integration import HEAD_PROFILE, LEAD, asked, attached
from hejo_app.studio.paseo import PaseoConnector
from paseo_fake_daemon import FakeDaemon


@async_test
async def test_owner_stream(hermes_home, tmp_path, monkeypatch):
    monkeypatch.setenv("HEJO_DEV_HUB_PROVIDER", "example")
    monkeypatch.setenv("HEJO_DEV_HUB_USER_ID", "owner")
    session = SimpleNamespace(provider="example", user_id="other")
    daemon = FakeDaemon("example")
    try:
        (tmp_path / "local-credential").write_text("example")
        worker = daemon.add_agent(status="running")
        daemon.agents[worker]["activeTurn"] = {"turnId": "sample", "startedAt": "2026-12-31T01:00:00Z"}
        daemon.agents[worker]["lastUserMessageAt"] = "2026-12-31T01:00:00Z"
        daemon.timelines[worker] = [{"seqStart": 1, "timestamp": "2026-12-31T01:00:00Z",
                                     "item": {"type": "user_message", "clientMessageId": "first-input"}}]
        async with make_env(hermes_home) as env:
            @env.app.middleware("http")
            async def identity(request, call_next):
                request.state.session = session
                return await call_next(request)

            service, jobs = await attached(env, tmp_path)
            topic, _ = await asked(env)
            jobs.connector = PaseoConnector(tmp_path, daemon.endpoint)
            row = dict(title="표시", checkout=dict(root="/w", branch="work"), state="open",
                       implementation=worker, verification=None)
            service.store.run("INSERT INTO studio_branches VALUES(?,?,?,?,?,?)",
                              ("br_" + uuid4().hex, "local", topic, HEAD_PROFILE, LEAD, json.dumps(row)))
            url = f"/topics/{topic}"
            assert "subtasks" not in await env.ok(await env.get(url))
            assert not daemon.requests
            session.user_id = "owner"
            response = await env.get(url)
            assert response.headers["cache-control"] == "no-store"
            watch = service.subtask_watch
            async with env.stream() as stream:
                await stream.events(1)
                data = await env.ok(await env.get(url))
                original = data["subtasks"]["items"][0]
                assert original["state"] == "working" and original["instruction_id"].startswith("ins_")
                before = time.monotonic()
                daemon.timelines[worker].append({"seqStart": 2, "timestamp": "2026-12-31T01:00:00Z",
                                                 "item": {"type": "user_message", "clientMessageId": "second-input"}})
                event = (await stream.events(2))[-1]
                print("Paseo to SSE ms", round((time.monotonic() - before) * 1000, 2))
                second = event.data["topic"]["subtasks"]["items"][0]
                assert second["instructed_at"] == original["instructed_at"]
                assert second["instruction_id"] != original["instruction_id"]
                assert all(private not in str(event.data) for private in (worker, "first-input", "second-input"))
            assert len(daemon.of_type("fetch_agent_request")) == 2
            assert len(daemon.of_type("fetch_agent_timeline_request")) == 2
            expiry = watch.expiry
            assert 29 < expiry.when() - asyncio.get_running_loop().time() <= 30
            await asyncio.sleep(2.1)
            assert len(daemon.of_type("fetch_agent_request")) == 2
            project = service.get_topic(topic)["project_id"]
            page = await env.ok(await env.get(f"/projects/{project}/topics"))
            first = next(item for item in page["items"] if item["id"] == topic)
            assert first["subtasks"] == event.data["topic"]["subtasks"]
            # 하위 작업을 조회해도 같은 주제의 새 글은 읽은 것으로 처리하지 않는다.
            unread = (await env.ok(await env.get("/unread-topics")))["items"]
            [arrival] = [item for item in unread if item["topic_id"] == first["id"]]
            assert arrival["project_id"] == project
            await env.ok(await env.post(f"{url}/read", {"seq": arrival["seq"]}))
            assert topic not in {item["topic_id"] for item in (await env.ok(await env.get("/unread-topics")))["items"]}
            refreshed = await env.ok(await env.get(f"/projects/{project}/topics"))
            assert next(item for item in refreshed["items"] if item["id"] == topic)["subtasks"] == first["subtasks"]
            session.user_id = "other"
            assert "subtasks" not in await env.ok(await env.get(url))
            session.user_id = "owner"
            with monkeypatch.context() as m:
                m.setattr(service.head.mem, "protected", lambda key: True)
                assert watch.get(topic) is None
            service.store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
            assert watch.get(topic) is None
            service.store.run("UPDATE topics SET archived=0 WHERE id=?", (topic,))
            assert watch.get(topic) == first["subtasks"]
            assert len(daemon.of_type("fetch_agent_request")) == 2
            monkeypatch.setattr("hejo_app.subtask_watch.CACHE_TTL", .1)
            daemon.agents[worker]["status"] = "idle"
            daemon.agents[worker]["activeTurn"] = None
            async with env.stream() as stream:
                event = (await stream.events(1))[0]
                assert expiry.cancelled()
                assert event.data["topic"]["subtasks"]["items"][0]["state"] == "waiting"
                session.user_id = "other"
                assert "subtasks" not in await env.ok(await env.get(url))
            assert watch.get(topic)
            service.store.run("DELETE FROM studio_branches WHERE topic_id=?", (topic,))
            assert watch.get(topic) is None
            await asyncio.sleep(.2)
            assert not watch.cache and not watch.deadlines
    finally:
        daemon.stop()
