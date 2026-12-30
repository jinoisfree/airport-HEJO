"""주제 고정과 최근 대화의 우선순위(계약 6·10·11절)."""

from __future__ import annotations

from harness import Env, async_test, make_env, new_topic
from hejo_app import finance_space
from seed import Seeder
from test_dev_topic_filter import patch_live
from test_recent_topics import add_customers, add_project, add_topic, recent, rejected, titles
from test_topic_reads import mark, put


async def pin(env: Env, topic: str, pinned: bool = True) -> dict:
    return await env.ok(await env.put(f"/topics/{topic}/pin", {"pinned": pinned}))


@async_test
async def test_pin_and_unpin_are_idempotent_and_announce_the_topic_only_after_commit(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        bus, store = env.runtime.bus, env.runtime.store
        seq, emit = bus.last_seq, bus.emit

        def checked_emit(*args, **kwargs):
            assert not store.conn.in_transaction
            return emit(*args, **kwargs)

        monkeypatch.setattr(bus, "emit", checked_emit)
        before = await env.ok(await env.get(f"/topics/{topic}"))
        assert await pin(env, topic, False) == before
        env.clock.advance(1)
        pinned = await pin(env, topic)
        assert pinned == {**before, "pin_order": 1, "updated_at": store.now_ts()}
        assert (await env.ok(await env.get(f"/projects/{project}/topics")))["items"] == [pinned]
        env.clock.advance(1)
        assert await pin(env, topic) == pinned
        released = await pin(env, topic, False)
        assert released == {**before, "updated_at": store.now_ts()}
        assert await pin(env, topic, False) == released
        assert [(e.type, e.data) for e in bus.replay_after(seq)] == [
            ("topic.updated", {"topic": item, "reason": "status", "previous_status": "DEPARTED", "takeoff": False})
            for item in (pinned, released)]


@async_test
async def test_three_per_project_in_pin_order_and_archive_frees_a_slot(hermes_home):
    async with make_env(hermes_home) as env:
        project, other = await add_project(env), await add_project(env, "다른")
        a, b, c, d = [await add_topic(env, project, title) for title in "abcd"]
        x = await add_topic(env, other, "x")
        for tid in (c, x, a, b):
            await pin(env, tid)  # 같은 초, 다른 프로젝트
        seq = env.runtime.bus.last_seq
        assert (await pin(env, a))["pin_order"] == 3
        response = await env.put(f"/topics/{d}/pin", {"pinned": True})
        assert (response.status_code, response.json()["error"]["code"]) == (409, "topic_pin_limit")
        assert env.runtime.bus.last_seq == seq
        assert await titles(env, priority="true") == list("cxabd")
        assert await titles(env, project_id=project, priority="true") == list("cabd")
        assert await titles(env, priority="false") == await titles(env) == list("xdcba")
        await pin(env, a, False)
        await pin(env, a)
        assert await titles(env, project_id=project, priority="true") == list("cbad")
        seq = env.runtime.bus.last_seq
        archived = await env.ok(await env.post(f"/topics/{c}/archive"))
        assert "pin_order" not in archived
        event, = env.runtime.bus.replay_after(seq)
        assert (event.data["reason"], event.data["topic"]) == ("archived", archived)
        response = await env.put(f"/topics/{c}/pin", {"pinned": True})
        assert (response.status_code, response.json()["error"]["code"]) == (409, "topic_archived")
        await pin(env, d)
        assert "pin_order" not in await env.ok(await env.post(f"/topics/{c}/unarchive"))
        assert await titles(env, project_id=project, priority="true") == list("badc")


@async_test
async def test_rejects_unknown_topic_bad_pin_body_and_bad_priority(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        changes = env.runtime.store.conn.total_changes
        missing = await env.put("/topics/topic_missing/pin", {"pinned": True})
        assert (missing.status_code, missing.json()["error"]["code"]) == (404, "topic_not_found")
        for body in (None, [], {}, {"pinned": None}, {"pinned": 1}, {"pinned": "true"}, {"pinned": True, "extra": 0}):
            response = await env.put(f"/topics/{topic}/pin", body)
            assert (response.status_code, response.json()["error"]["code"]) == (400, "invalid_request")
        await rejected(env, 400, "invalid_request", "priority", priority="1")
        assert env.runtime.store.conn.total_changes == changes


@async_test
async def test_priority_finds_old_active_and_unread_topics_before_cutting_the_list(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        pid = await add_project(env)
        dev = await add_topic(env, pid, "개발", "01:00")
        unread = await add_topic(env, pid, "새 답", "03:00")
        waiting = await add_topic(env, pid, "위임", "02:00")
        put(env, unread)
        patch_live(monkeypatch, dev)
        monkeypatch.setattr(env.runtime.service.views, "head_waiting",
                            lambda ids: {waiting: [{"state": "working"}]} if waiting in ids else {})
        seed = Seeder(env.runtime)
        for n in range(4, 305):
            seed.topic(f"t{n}", pid, n, f"일반 {n}", last_message_at="2026-01-03T00:00:00Z")
        changes = env.runtime.store.conn.total_changes
        for query in ({}, {"project_id": pid}):
            for limit, expected in ((1, ["새 답"]), (3, ["새 답", "위임", "개발"]), (4, ["새 답", "위임", "개발", "일반 304"])):
                result = await recent(env, priority="true", limit=limit, **query)
                assert ([t["title"] for t in result["items"]], result["truncated"]) == (expected, True)
        assert await titles(env, priority="true", q="일반", limit=1) == ["일반 304"]
        assert await titles(env, limit=1) == ["일반 304"]
        assert env.runtime.store.conn.total_changes == changes
        await mark(env, unread, 1)
        assert await titles(env, priority="true", limit=2) == ["위임", "개발"]


@async_test
async def test_a_pinned_topic_with_a_new_reply_goes_up_once_and_returns_to_its_pin_place_after_reading(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await add_project(env)
        first, second = await add_topic(env, pid, "고정 1", "01:00"), await add_topic(env, pid, "고정 2", "02:00")
        await add_topic(env, pid, "일반", "04:00")
        fresh = await add_topic(env, pid, "새 답", "03:00")
        for tid in (first, second):
            await pin(env, tid)
        assert await titles(env, priority="true") == ["고정 1", "고정 2", "일반", "새 답"]
        put(env, fresh)
        put(env, second)
        assert await titles(env, priority="true") == ["새 답", "고정 2", "고정 1", "일반"]
        assert (await recent(env, priority="true"))["items"][1]["pin_order"] == 2
        # limit이 좁으면 고정한 주제를 모두 싣고 남는 자리를 새 답부터 채운다
        assert await titles(env, priority="true", limit=3) == ["새 답", "고정 2", "고정 1"]
        assert await titles(env, priority="true", limit=1) == ["고정 2", "고정 1"]
        for tid in (fresh, second):
            await mark(env, tid, 1)
        assert await titles(env, priority="true") == ["고정 1", "고정 2", "일반", "새 답"]


@async_test
async def test_fifteen_hundred_unread_topics_stay_within_the_limit_and_only_pins_may_exceed_it(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await add_project(env)
        pins = [await add_topic(env, pid, f"고정 {n}", "00:01") for n in range(3)]
        for tid in pins:
            await pin(env, tid)
        store = env.runtime.store
        with store.txn():
            for n in range(4, 1504):
                at = f"2026-01-03T{n // 60:02}:{n % 60:02}:00Z"
                store.run("INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at, last_message_at) "
                          "VALUES (?, ?, ?, ?, 0, ?, ?, ?)", (f"t{n}", pid, n, f"새 글 {n}", at, at, at))
                store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, created_at) "
                          "VALUES (?, ?, 1, 'agent', 'mira', '답', 'completed', ?)", (f"m{n}", f"t{n}", at))
        assert len((await env.ok(await env.get("/unread-topics")))["items"]) == 1500
        pinned = [f"고정 {n}" for n in range(3)]
        for query in ({}, {"project_id": pid}):
            for limit, count in ((None, 30), (30, 30), (100, 100), (5000, 100), (4, 4), (3, 3), (1, 3)):
                result = await recent(env, priority="true", **({} if limit is None else {"limit": limit}), **query)
                assert [t["title"] for t in result["items"]] == [f"새 글 {n}" for n in range(1503, 1506 - count, -1)] + pinned
                assert result["truncated"]


@async_test
async def test_priority_includes_pinned_customer_and_only_explicit_finance(hermes_home):
    async with make_env(hermes_home) as env:
        project, ids = await add_customers(env)
        for tid in ids.values():
            await mark(env, tid, 1000)
        finance = finance_space.ensure(env.runtime.store)
        await pin(env, await add_topic(env, finance, "금융"))
        await pin(env, ids["DEPARTED"])
        assert await titles(env, project_id=finance, priority="true") == ["금융"]
        assert await recent(env, priority="true", limit=1) == {
            "items": [await env.ok(await env.get(f"/topics/{ids['DEPARTED']}"))], "truncated": True}
        assert await titles(env, priority="true") == ["PAGING", "HOLDING", "DEPARTED"]
        result = await recent(env, priority="true", project_id=project, limit=5)
        assert [t["title"] for t in result["items"]] == ["DELAYED", "BOARDING", "PAGING", "HOLDING", "DEPARTED"]
        assert not result["truncated"]


@async_test
async def test_version_four_database_without_pin_column_upgrades_once_and_keeps_existing_data(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        put(env, topic)
        await mark(env, topic, 1)
        original = await env.ok(await env.get(f"/topics/{topic}"))
        store = env.runtime.store
        if "pin_order" in {r["name"] for r in store.all("PRAGMA table_info(topics)")}:
            store.run("ALTER TABLE topics DROP COLUMN pin_order")  # 0.8.19의 topics
        epoch = store.epoch
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        assert (store.schema_version, store.epoch) == (4, epoch)
        assert "pin_order" in {r["name"] for r in store.all("PRAGMA table_info(topics)")}
        assert await env.ok(await env.get(f"/topics/{topic}")) == original
        assert store.scalar("SELECT read_seq FROM topic_reads WHERE topic_id = ?", (topic,)) == 1
        pinned = await pin(env, topic)
    async with make_env(hermes_home) as env:
        assert (await recent(env, priority="true", project_id=project))["items"] == [pinned]
        assert await env.ok(await env.get(f"/topics/{topic}")) == pinned
        assert env.runtime.store.all("PRAGMA foreign_key_check") == []


@async_test
async def test_topic_archived_by_the_rolled_back_version_does_not_keep_its_pin(hermes_home):
    async with make_env(hermes_home) as env:
        project = await add_project(env)
        a, b, c, d = [await add_topic(env, project, title) for title in "abcd"]
        for tid in (a, b, c):
            await pin(env, tid)
        env.runtime.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (a,))  # 0.8.19의 보관: pin_order를 모른다
    async with make_env(hermes_home) as env:
        assert "pin_order" not in await env.ok(await env.get(f"/topics/{a}"))
        await pin(env, d)
        assert "pin_order" not in await env.ok(await env.post(f"/topics/{a}/unarchive"))
        assert await titles(env, project_id=project, priority="true") == list("bcda")
