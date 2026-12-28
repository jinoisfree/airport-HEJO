"""단일 주제 삭제의 거절, 트랜잭션, 커밋 후 파일 정리와 재전송 경계."""

import json

import pytest

from harness import async_test, make_env
from hejo_app import attachments, topic_title
from hejo_app.finance_store import state_for
from hejo_app.hermes_cron import CronDraft
from hejo_app.runner import HermesUnavailable
from seed import Seeder, T0


def seed_pair(env):
    seed = Seeder(env.runtime)
    seed.project("p", "공통", next_flight_no=3, members=[("mira", "직원", None)], lead="mira")
    for no, tid in enumerate(("topic_1", "topic_10"), 1):
        seed.topic(tid, "p", no, "같은 제목")
        seed.session("s" + tid, tid, "mira", hermes_session_id="h" + tid)
        seed.user_message("m" + tid, tid, 1, "메시지", ["mira"])
        seed.attachment("a" + tid, tid, "첨부.txt", "text/plain", tid.encode())
    return seed


async def offer(service, topic_id):
    """확인을 기다리는 설정 변경 하나를 만든다."""
    assert "설정 확인 " in await service.control.handle(service, topic_id, "mira", "주제 제목을 새이름으로 바꿔줘")


async def waiting(service, topic_id):
    """확인을 기다리던 설정 변경이 남아 있었는가(물어보면서 취소한다)."""
    return await service.control.handle(service, topic_id, "mira", "설정 취소") == "설정 변경을 취소했습니다."


@pytest.mark.parametrize("busy",["queued", "running", "question", "approval"])
@async_test
async def test_reject_active_and_pending_without_changes(hermes_home, busy):
    async with make_env(hermes_home) as env:
        seed = seed_pair(env)
        if busy in ("queued", "running"):
            seed.delivery("d", "mtopic_1", "topic_1", "p", "mira", "stopic_1", busy)
        else:
            pending = seed.pending_question if busy == "question" else seed.pending_approval
            pending("request", "p", "topic_1", "d", "mira", created_at=T0)
        before = await env.ok(await env.get("/topics/topic_1"))
        response = await env.delete("/topics/topic_1")
        assert response.status_code == 409 and response.json()["error"]["code"] == "topic_busy"
        assert await env.ok(await env.get("/topics/topic_1")) == before
        assert attachments.attachment_path(seed.store, "atopic_1").read_bytes() == b"topic_1"


@async_test
async def test_delegation_blocks_both_topics_until_closed(hermes_home):
    async with make_env(hermes_home) as env:
        seed_pair(env)
        mem = env.runtime.head.mem
        delegation = mem.delegation_add(
            head_profile="atlas", origin_topic_id="topic_1", origin_message_id="mtopic_1",
            origin_delivery_id="origin", origin_session_id="stopic_1", target_profile="mira",
            target_topic_id="topic_10", target_message_id="mtopic_10", target_delivery_id="target",
            created_topic=False, digest="example", round=1,
        )
        for tid in ("topic_1", "topic_10"):
            response = await env.delete("/topics/" + tid)
            assert response.status_code == 409 and response.json()["error"]["code"] == "topic_busy"
        assert mem.delegation_claim(delegation.id, "report")
        assert (await env.delete("/topics/topic_1")).status_code == 409
        assert mem.delegation_reported(delegation.id)
        await env.ok(await env.delete("/topics/topic_1"))
        assert mem.delegation(delegation.id) is None
        assert (await env.get("/topics/topic_10")).status_code == 200


@async_test
async def test_archived_topic_exact_cascade_and_independent_copies(hermes_home):
    async with make_env(hermes_home) as env:
        seed = seed_pair(env)
        store, head, service = seed.store, env.runtime.head, env.runtime.service
        memories = {}
        for tid in ("topic_1", "topic_10"):
            seed.delivery("d" + tid, "m" + tid, tid, "p", "mira", "s" + tid, "done")
            seed.settings(tid, "mira", provider=None, model_id=None, reasoning=None)
            seed.pending_approval("req" + tid, "p", tid, "d" + tid, "mira", created_at=T0, state="resolved")
            store.run("INSERT INTO topic_grants VALUES (?, 'grant', ?)", (tid, T0))
            store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, 'mira', '예약', ?)", (tid, tid, T0))
            store.run("INSERT INTO topic_departures(topic_id, project_id, departed_at) VALUES (?, 'p', ?)", (tid, T0))
            topic_title.mark_pending(store, tid)
            memories[tid] = head.mem.add(kind="topic_summary", project_id="p", topic_id=tid, line="기억")
            head.mem.set_cursor(tid, 1)
            await offer(service, tid)
        with state_for(store) as ledger:
            ledger["transactions"].append({"id": "entry", "amount": 1200})
        attachment = dict(store.one("SELECT * FROM attachments WHERE id='atopic_1'"))
        copies, missed = head.files.register_upload("topic_1", "mtopic_1", [attachment])
        assert not missed
        copy, = copies
        await env.ok(await env.post("/topics/topic_1/archive"))
        calls = list(env.fake.calls)
        assert await env.ok(await env.delete("/topics/topic_1")) == {"id": "topic_1", "deleted": True}
        assert env.fake.calls == calls
        assert store.scalar("SELECT next_flight_no FROM projects WHERE id='p'") == 3
        assert [r["id"] for r in store.all("SELECT id FROM topics")] == ["topic_10"]
        for table in ("topic_sessions", "messages", "deliveries", "pending", "attachments", "daily_jobs",
                      "agent_settings", "topic_grants", "topic_departures"):
            assert [r["topic_id"] for r in store.all(f"SELECT topic_id FROM {table}")] == ["topic_10"]
        assert not topic_title.is_pending(store, "topic_1") and topic_title.is_pending(store, "topic_10")
        assert not await waiting(service, "topic_1") and await waiting(service, "topic_10")
        assert not attachments.attachment_path(store, "atopic_1").exists()
        assert attachments.attachment_path(store, "atopic_10").read_bytes() == b"topic_10"
        assert head.mem.cursor("topic_1") == 0 and head.mem.get(memories["topic_1"].id) is None
        assert head.mem.cursor("topic_10") == 1 and head.mem.get(memories["topic_10"].id) == memories["topic_10"]
        assert head.files.get(copy.id) == copy and head.files.path(copy.id).read_bytes() == b"topic_1"
        with state_for(store, read_only=True) as ledger:
            assert ledger["transactions"] == [{"id": "entry", "amount": 1200}]
        assert store.all("PRAGMA foreign_key_check") == []


@async_test
async def test_deleting_a_topic_removes_only_its_untouched_chat_reservations(hermes_home):
    """계약 6절 **예약**의 대화를 지웠을 때. 지우기는 Hermes를 기다리지 않고 다음 점검이 정리한다."""
    async with make_env(hermes_home) as env:
        seed_pair(env)
        schedules = env.runtime.service.schedules
        made = {}
        for name, topic, owner in (("chat", "topic_1", "chat"), ("edited", "topic_1", "chat"), ("head", "topic_1", "head"),
                                   ("other", "topic_10", "chat")):
            made[name] = schedules.make(f"msg:{name}", profile="mira", draft=CronDraft(name, "정리", "0 9 * * *"),
                                        topic_id=topic, owner=owner).job_id
        schedules.book.put("mira", made["edited"], {"name": "고친 이름"})
        calls = list(env.cron.calls)
        await env.ok(await env.delete("/topics/topic_1"))
        assert env.cron.calls == calls
        env.cron.fail("remove", HermesUnavailable("끊김"))
        await schedules.tick()
        assert ("mira", made["chat"]) in env.cron.stored  # 지우지 못했으면 다음 점검이 다시 한다
        await schedules.tick()
        assert {job_id for _, job_id in env.cron.stored} == {made["edited"], made["head"], made["other"]}
        links = {row.job_id: row.link()["destination"] for row in schedules.book.links()}
        assert links == {made["edited"]: "lost", made["head"]: "lost", made["other"]: "topic"}


@async_test
async def test_failed_db_delete_rolls_back_and_failed_file_delete_retries_at_sweep(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        store = seed_pair(env).store
        target = attachments.attachment_path(store, "atopic_1")
        topic_title.mark_pending(store, "topic_1")
        env.runtime.bus.emit("message.activity", {"topic_id": "topic_1"})
        await offer(env.runtime.service, "topic_1")
        store.run("CREATE TRIGGER fail_delete AFTER DELETE ON topics BEGIN SELECT RAISE(ABORT,'test'); END")
        result = await env.delete("/topics/topic_1")
        assert result.status_code == 503 and result.json()["error"]["code"] == "db_unavailable"
        assert target.exists() and store.scalar("SELECT COUNT(*) FROM attachments") == 2
        assert topic_title.is_pending(store, "topic_1") and env.runtime.bus.replay_after(0)
        assert await waiting(env.runtime.service, "topic_1")
        store.run("DROP TRIGGER fail_delete")

        def fail_remove(db, ids):
            assert not db.conn.in_transaction and ids == ["atopic_1"]
            raise PermissionError

        with monkeypatch.context() as patch:
            patch.setattr(attachments, "remove_files", fail_remove)
            await env.ok(await env.delete("/topics/topic_1"))
        assert target.exists() and store.scalar("SELECT COUNT(*) FROM attachments") == 1
        attachments.sweep(store)
        assert not target.exists() and attachments.attachment_path(store, "atopic_10").exists()


@async_test
async def test_event_replay_exact_match_and_no_sequence_reuse(hermes_home):
    async with make_env(hermes_home) as env:
        seed_pair(env)
        bus = env.runtime.bus
        for tid in ("topic_10", "topic_1"):
            bus.emit("topic.updated", {"topic": {"id": tid, "title": "topic_1"}})
            bus.emit("question.requested", {"pending": {"topic_id": tid}})
            bus.emit("message.completed", {"message": {"topic_id": tid, "text": "topic_1"}})
            bus.emit("agent.status", {"topic_id": tid})
        before = bus.replay_after(0)
        assert (await env.request("DELETE", "/topics/topic_1", body={})).status_code == 400
        await env.ok(await env.delete("/topics/topic_1"))
        for tid in ("topic_1", "missing"):
            result = await env.delete("/topics/" + tid)
            assert result.status_code == 404 and result.json()["error"]["code"] == "topic_not_found"
        assert bus.replay_after(0) == before[:4]
        bus.emit("agent.status", {"topic_id": "topic_10"})
        assert bus.last_seq == before[-1].seq + 1


@async_test
async def test_deleted_start_key_uses_original_24_hour_deadline(hermes_home):
    async with make_env(hermes_home) as env:
        seed = Seeder(env.runtime)
        seed.project("p", "프로젝트", members=[("mira", "직원", None)], lead="mira")
        path = "/projects/p/topics/start"
        body = {"text": "첫 글", "client_message_id": "a"}
        created = await env.ok(await env.post(path, body), 201)
        await env.idle()
        env.clock.advance(3600)
        await env.ok(await env.delete("/topics/" + created["topic"]["id"]))
        marker = seed.store.scalar("SELECT value FROM meta WHERE key='topic_start:p:a'")
        assert json.loads(marker) == {"created_at": T0, "deleted": True}
        other = await env.ok(await env.post(path, dict(body, client_message_id="ab")), 201)
        await env.idle()
        assert other["topic"]["flight_no"] == 2
        env.clock.advance(23 * 3600 - 1)
        before = env.runtime.bus.last_seq
        result = await env.post(path, body)
        assert result.status_code == 409 and result.json()["error"]["code"] == "topic_deleted"
        assert env.runtime.bus.last_seq == before
        env.clock.advance(1)
        fresh = await env.ok(await env.post(path, body), 201)
        await env.idle()
        assert fresh["topic"]["flight_no"] == 3
        assert await env.ok(await env.post(path, dict(body, client_message_id="ab")), 201) == other
