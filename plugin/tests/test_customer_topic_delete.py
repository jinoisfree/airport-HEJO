"""개별 삭제한 고객 행은 다시 수집하지 않고, 처음 보는 문의만 다음 편명으로 받는다."""

import asyncio
import threading

import pytest

from harness import async_test, make_env
from hejo_app.customer_channel import CustomerChannelSync
from test_stage10_sync import connect, messages_of, sid, topics_of


@async_test
async def test_delete_blocks_approval_even_when_archived(hermes_home):
    async with make_env(hermes_home) as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, with_card=True)
        await env.runtime.customers.run_once()
        topic, = await topics_of(env, pid)
        path = f"/topics/{topic['id']}"
        for archived in (False, True):
            if archived:
                await env.ok(await env.post(path + "/archive"))
            response = await env.delete(path)
            assert response.status_code == 409 and response.json()["error"]["code"] == "topic_busy"
            assert (await env.ok(await env.get(path)))["archived"] is archived
            assert not env.runtime.store.scalar("SELECT COUNT(*) FROM customer_deleted_messages")
        env.customers.add_text("mira", sid(1), "처리됨")
        await env.runtime.customers.run_once()
        await env.ok(await env.delete(path))
        assert (await env.runtime.customers.run_once()).topics == 0


@pytest.mark.parametrize("before_delete", [False, True])
@async_test
async def test_only_imported_rows_are_marked_including_fallback_uid(hermes_home, before_delete):
    async with make_env(hermes_home) as env:
        pid, ws = await connect(env)
        source = env.customers
        source.add_session("mira", sid(1), cwd=ws)
        source.add_text("mira", sid(1), "과거 문의", uid="A")
        fallback = source.add_text("mira", sid(1), "과거 답변", uid=None)
        source.add_turn("mira", sid(1), "assistant", "일반 직원 답변")
        await env.runtime.customers.run_once()
        first, = await topics_of(env, pid)
        if before_delete:
            source.add_text("mira", sid(1), "미수집", uid="B")
        await env.ok(await env.delete(f"/topics/{first['id']}"))
        marks = env.runtime.store.all("SELECT * FROM customer_deleted_messages")
        assert {tuple(r) for r in marks} == {
            ("mira", sid(1), uid, env.runtime.store.now_ts()) for uid in ("A", f"id:{fallback.id}")
        }
        if not before_delete:
            await env.runtime.customers.run_once()
            assert await topics_of(env, pid) == []

    async with make_env(hermes_home, customers=source) as env:
        if not before_delete:
            await env.runtime.customers.run_once()
            assert await topics_of(env, pid) == []
        source.add_text("mira", sid(1), "새 문의", uid="C")
        for _ in range(2):
            await env.runtime.customers.run_once()
        second, = await topics_of(env, pid)
        assert second["id"] != first["id"] and second["flight_no"] == first["flight_no"] + 1
        texts = [m["text"] for m in await messages_of(env, second["id"])]
        assert texts == (["미수집", "새 문의"] if before_delete else ["새 문의"])


@async_test
async def test_marks_survive_channel_and_project_removal_without_bypassing_connected_at(hermes_home):
    async with make_env(hermes_home) as env:
        pid, ws = await connect(env)
        source = env.customers
        source.add_session("mira", sid(1), cwd=ws)
        now = env.clock.now().timestamp()
        source.add_text("mira", sid(1), "삭제 대상", uid="A", ts=now + 1)
        await env.runtime.customers.run_once()
        first, = await topics_of(env, pid)
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        await env.ok(await env.delete(f"/topics/{first['id']}"))
        source.add_text("mira", sid(1), "연결 전", uid="B", ts=now)
        env.clock.advance(1)
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []
        await env.ok(await env.delete(f"/projects/{pid}"))
        project = await env.ok(await env.post("/projects", {
            "name": "다른 프로젝트", "members": ["mira"], "workspace_path": ws}), 201)
        pid = project["id"]
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []
        source.add_text("mira", sid(1), "다른 UID", uid="C", ts=now + 1)
        source.add_session("mira", sid(2), cwd=ws)
        source.add_text("mira", sid(2), "다른 세션", uid="A", ts=now + 1)
        await env.runtime.customers.run_once()
        assert [[m["text"] for m in await messages_of(env, t["id"])] for t in await topics_of(env, pid)] == [
            ["다른 세션"], ["다른 UID"]]


@async_test
async def test_failed_delete_keeps_original_rows_eligible_and_other_profile_can_reuse_uid(hermes_home):
    async with make_env(hermes_home) as env:
        pid, ws = await connect(env)
        for profile in ("mira", "atlas"):
            env.customers.add_session(profile, sid(1), cwd=ws)
            env.customers.add_text(profile, sid(1), profile, uid="shared")
        await env.runtime.customers.run_once()
        topic, = await topics_of(env, pid)
        store = env.runtime.store
        store.run("CREATE TRIGGER fail_delete AFTER DELETE ON topics BEGIN SELECT RAISE(ABORT,'test'); END")
        assert (await env.delete(f"/topics/{topic['id']}")).status_code == 503
        assert not store.scalar("SELECT COUNT(*) FROM customer_deleted_messages")
        assert [m["text"] for m in await messages_of(env, topic["id"])] == ["mira"]
        store.run("DROP TRIGGER fail_delete")
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "atlas", "sources": ["instagram"]}))
        await env.ok(await env.delete(f"/topics/{topic['id']}"))
        await env.runtime.customers.run_once()
        next_topic, = await topics_of(env, pid)
        assert [m["text"] for m in await messages_of(env, next_topic["id"])] == ["atlas"]


@pytest.mark.parametrize("discovering", [True, False])
@async_test
async def test_history_read_before_delete_cannot_restore_topic(hermes_home, monkeypatch, discovering):
    async with make_env(hermes_home) as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws)
        env.customers.add_text("mira", sid(1), "원본")
        runtime = env.runtime
        if not discovering:
            await runtime.customers.run_once()
        read = env.customers.read_history
        ready, resume = threading.Event(), threading.Event()

        def delayed_read(*args):
            rows = read(*args)
            ready.set()
            assert resume.wait(5)
            return rows

        with monkeypatch.context() as patch:
            patch.setattr(env.customers, "read_history", delayed_read)
            sync = asyncio.create_task(runtime.customers.run_once())
            try:
                assert await asyncio.to_thread(ready.wait, 5)
                if discovering:
                    # 첫 발견이 원본을 읽는 동안 별도 주기가 같은 원본을 먼저 수집한 뒤 사용자가 삭제한다.
                    patch.setattr(env.customers, "read_history", read)
                    other = CustomerChannelSync(runtime.store, runtime.bus, runtime.service.views,
                                                runtime.service.announcer, env.customers, env.clock)
                    assert (await other.run_once()).messages == 1
                topic, = await topics_of(env, pid)
                await env.ok(await env.delete(f"/topics/{topic['id']}"))
            finally:
                resume.set()
                result = await sync
        assert result.skipped == result.messages == result.topics == 0
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []
