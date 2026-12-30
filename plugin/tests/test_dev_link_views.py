"""헤드 주제와 개발 작업의 짝이 앱으로 가는 길: 주제 응답의 `dev_link`·`offers`·`sign_request`, `GET /pending`의 `card_topics`, 갱신 이벤트,
프로젝트 삭제 때 짝 풀기.

보호하는 계약: 5절 `Topic.dev_link`(항상 있는 키, 짝이 없으면 null)와 `offers`·`sign_request`(없으면 키 생략), 6절 `card_topics`, 11.3절
`topic.updated`. 개발 작업 서비스는 대역이다(저장·판정은 `tests/studio/test_head_link.py`와 `tests/studio/test_ship.py`가 다룬다)."""

from __future__ import annotations

import asyncio
import threading
from typing import Any

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Delta
from harness import async_test, make_env, messages, new_topic, send, settle
from hejo_app.constants import CUSTOMER_CARD_ASK_LABELS, PENDING_MAX_ITEMS
from hejo_app.dev_announce import DevNotifier, emit_dev
from hejo_app.head.types import DelegationLink
from hejo_app.studio.development import JobService
from seed import Seeder

LINK_KEYS = {"job_id", "topic_id", "flight", "title", "lead", "attention", "stage", "status", "hold"}
BASE_KEYS = {"group_id", "id", "project_id", "title", "flight_no", "flight_code", "status", "archived", "agents", "default_recipient", "pending_count",
             "created_at", "updated_at", "last_message_at", "origin"}


def head_view(lead_topic: str, **changes: Any) -> dict[str, Any]:
    """`JobService.head_view`가 돌려주는 모양(편명 없음)."""
    return {"job_id": "job_1", "topic_id": lead_topic, "title": "글자 크기 고치기", "lead": "atlas", "attention": "start",
            "stage": "plan", "status": "paging", "hold": None, **changes}


async def linked(env, **changes: Any) -> tuple[str, str, str]:
    """헤드 주제와 팀장 대화 주제를 만들고 짝을 건다. (project_id, 헤드 주제, 팀장 대화 주제)."""
    pid, head = await new_topic(env, title="헤드 주제")
    for n in range(2):  # 팀장 대화의 편명이 헤드 주제의 편명과 다르게
        lead = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": f"팀장 대화 {n}"}), 201))["id"]
    link = head_view(lead, **changes)
    env.runtime.views.dev_links = lambda topic_id: link if topic_id == head else None
    return pid, head, lead


async def topic_of(env, topic_id: str) -> dict[str, Any]:
    return await env.ok(await env.get(f"/topics/{topic_id}"))


def events_after(env, seq: int) -> list[Any]:
    return env.runtime.bus.replay_after(seq)


# -- 주제 응답의 dev_link (AC-06·10) -----------------------------------------------------------------------------------
@async_test
async def test_dev_link_is_null_without_a_link_and_other_keys_are_unchanged(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, tid = await new_topic(env)
        env.runtime.views.dev_links = None
        plain = await topic_of(env, tid)
        assert plain["dev_link"] is None and set(plain) == BASE_KEYS | {"dev_link"}
        asked: list[str] = []
        env.runtime.views.dev_links = asked.append  # 짝이 없음(None)
        assert await topic_of(env, tid) == plain
        assert asked == [tid]


@async_test
async def test_dev_link_fields_and_flight_come_from_the_lead_topic(tmp_path):
    async with make_env(tmp_path / "h") as env:
        env.runtime.views.dev_links = None
        _pid, head, lead = await linked(env, status="delayed", attention=None, hold="base_dirty")
        got = await topic_of(env, head)
        lead_topic = await topic_of(env, lead)
        assert set(got["dev_link"]) == LINK_KEYS
        assert got["dev_link"] == {
            "job_id": "job_1", "topic_id": lead, "flight": lead_topic["flight_code"], "title": "글자 크기 고치기", "lead": "atlas",
            "attention": None, "stage": "plan", "status": "delayed", "hold": "base_dirty"}
        assert got["dev_link"]["flight"] != got["flight_code"]
        assert lead_topic["dev_link"] is None  # 팀장 대화 주제에는 실리지 않는다
        env.runtime.views.dev_links = None
        assert await topic_of(env, head) == {**got, "dev_link": None}  # 짝은 다른 키와 값(상태 포함)을 바꾸지 않는다


@async_test
async def test_dev_link_is_null_when_the_lead_topic_row_is_gone(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, head, lead = await linked(env)
        assert (await topic_of(env, head))["dev_link"] is not None
        env.runtime.store.run("DELETE FROM topics WHERE id = ?", (lead,))
        assert (await topic_of(env, head))["dev_link"] is None


@async_test
async def test_failing_or_malformed_dev_links_do_not_break_topics(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, head, lead = await linked(env)

        def broken(_topic_id):
            raise RuntimeError("개발 작업 읽기 실패")

        for links in (broken, lambda _topic_id: {"topic_id": lead}):
            env.runtime.views.dev_links = links
            assert (await topic_of(env, head))["dev_link"] is None
            listed = await env.ok(await env.get(f"/projects/{pid}/topics"))
            assert len(listed["items"]) == 3 and all(t["dev_link"] is None for t in listed["items"])


# -- 말로 한 푸시의 키 -------------------------------------------------------------------------------------------------
OFFER = {"approval_id": "apr_example_1", "kind": "push"}
SHOWN = {"offers": [OFFER], "offer_messages": {"apr_example_1": "msg_0"}}
WAITING = {"message_id": "msg_1", "approval_id": "apr_example_1"}


@pytest.mark.parametrize("extra", [{}, SHOWN, {**SHOWN, "sign_request": WAITING}], ids=["none", "offers", "both"])
@async_test
async def test_offers_and_sign_request_are_carried_only_when_present(tmp_path, extra):
    async with make_env(tmp_path / "h") as env:
        pid, head, lead = await linked(env)
        plain = await topic_of(env, head)
        assert set(plain) == BASE_KEYS | {"dev_link"}
        env.runtime.views.dev_links = lambda topic_id: head_view(lead, **extra) if topic_id == head else None
        got = await topic_of(env, head)
        assert got == {**plain, **extra} and set(got["dev_link"]) == LINK_KEYS
        listed = {t["id"]: t for t in (await env.ok(await env.get(f"/projects/{pid}/topics")))["items"]}
        assert listed[head] == got and not {"offers", "offer_messages", "sign_request"} & set(listed[lead])
        seq = env.runtime.bus.last_seq
        emit_dev(env.runtime.bus, env.runtime.views, head)
        [event] = [e for e in events_after(env, seq) if e.type == "topic.updated"]
        assert event.data["topic"] == got
        env.runtime.store.run("DELETE FROM topics WHERE id = ?", (lead,))  # 짝의 팀장 대화가 없으면 함께 없다
        assert set(await topic_of(env, head)) == BASE_KEYS | {"dev_link"}


@async_test
async def test_dev_link_is_carried_by_list_single_change_and_event(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, head, _lead = await linked(env)
        link = (await topic_of(env, head))["dev_link"]
        listed = {t["id"]: t for t in (await env.ok(await env.get(f"/projects/{pid}/topics")))["items"]}
        assert listed[head]["dev_link"] == link
        assert [t["dev_link"] for tid, t in listed.items() if tid != head] == [None, None]
        seq = env.runtime.bus.last_seq
        archived = await env.ok(await env.post(f"/topics/{head}/archive"))
        assert archived["dev_link"] == link
        event = next(e for e in events_after(env, seq) if e.type == "topic.updated")
        assert event.data["reason"] == "archived" and event.data["topic"]["dev_link"] == link


@async_test
async def test_messages_and_delegations_keep_their_shape(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, head, lead = await linked(env)
        env.runtime.views.head_links = lambda _delivery: [
            DelegationLink(id="dlg_1", role="request", profile="atlas", project_id="proj_x", topic_id=lead)]
        env.fake.script("mira", Delta("맡겼어요."), Complete())
        await send(env, head, "고쳐 줘", ["mira"])
        await env.idle()
        with_link = await messages(env, head)
        assert with_link[-1]["author_kind"] == "agent"
        assert [set(d) for d in with_link[-1]["delegations"]] == [
            {"id", "role", "profile", "project_id", "topic_id", "flight_code", "title"}]
        assert all("dev_link" not in m for m in with_link)
        env.runtime.views.dev_links = None
        assert await messages(env, head) == with_link


@async_test
async def test_dev_link_change_alone_is_not_announced_by_the_announcer(tmp_path):
    """`Announcer`의 기억값에는 짝이 들어가지 않는다: 짝만 바뀌면 비교 방출은 없고 `emit_dev`만 알린다."""
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        assert env.runtime.announcer.topic(head) is False
        assert "dev_link" not in env.runtime.store.scalar("SELECT announced FROM topics WHERE id = ?", (head,))


# -- GET /pending의 card_topics (AC-18) --------------------------------------------------------------------------------
def entry(topic: dict[str, Any]) -> dict[str, Any]:
    return {"project_id": topic["project_id"], "topic_id": topic["id"], "created_at": topic["created_at"]}


async def card_topics(env, **query: Any) -> list[dict[str, Any]]:
    return (await env.ok(await env.get("/pending", **query)))["card_topics"]


def seed_card(env, topic_id: str) -> None:
    """고객 주제로 만들고 마지막 메시지를 가져온 승인 카드로 만든다(고객 카드 대기)."""
    card = card_board("승인 대기", next_buttons=CUSTOMER_CARD_ASK_LABELS)
    env.runtime.store.run("UPDATE topics SET origin_session_id = ? WHERE id = ?", (f"instagram_{topic_id}", topic_id))
    Seeder(env.runtime).agent_message(f"msg_card_{topic_id}", topic_id, 1, "mira", None, "카드", card=card, hermes_message_uid=f"u_{topic_id}")


@async_test
async def test_dev_waits_merge_into_card_topics_sorted_and_once(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, first = await new_topic(env, name="하나")
        env.clock.advance(10)
        _pid2, card = await new_topic(env, name="둘")
        env.clock.advance(10)
        _pid3, last = await new_topic(env, name="셋")
        seed_card(env, card)
        a, b, c = [entry(await topic_of(env, t)) for t in (first, card, last)]
        assert a["created_at"] < b["created_at"] < c["created_at"]
        assert await card_topics(env) == [b]
        env.runtime.views.dev_waits = lambda: [last, card, first, last]  # 순서가 섞이고 겹치고, 카드 대기와도 겹친다
        listed = await env.ok(await env.get("/pending"))
        assert listed["card_topics"] == [a, b, c]
        assert listed["items"] == [] and listed["count"] == 0 and listed["truncated"] is False
        env.runtime.views.dev_waits = lambda: []  # 결정이 끝나면 빠진다
        assert await card_topics(env) == [b]


@async_test
async def test_dev_waits_with_the_same_created_at_order_by_topic_id(tmp_path):
    async with make_env(tmp_path / "h") as env:
        ids = [(await new_topic(env, name=f"p{n}"))[1] for n in range(4)]  # 고정 시계라 같은 시각이다
        seed_card(env, ids[1])
        env.runtime.views.dev_waits = lambda: list(ids)
        assert [t["topic_id"] for t in await card_topics(env)] == sorted(ids)


@async_test
async def test_dev_waits_follow_filters_archive_missing_and_kind(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, one = await new_topic(env, name="하나")
        other_pid, two = await new_topic(env, name="둘")
        env.runtime.views.dev_waits = lambda: [one, two, "topic_gone"]
        a, b = entry(await topic_of(env, one)), entry(await topic_of(env, two))
        assert {t["topic_id"] for t in await card_topics(env)} == {one, two}
        assert await card_topics(env, project_id=pid) == [a]
        assert await card_topics(env, topic_id=two) == [b]
        assert await card_topics(env, project_id=other_pid, topic_id=one) == []
        assert await card_topics(env, kind="approval") == [] and await card_topics(env, kind="question") == []
        await env.ok(await env.post(f"/topics/{one}/archive"))
        assert await card_topics(env) == [b]


@async_test
async def test_failing_dev_waits_keep_the_existing_card_topics(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, card = await new_topic(env)
        seed_card(env, card)
        expected = [entry(await topic_of(env, card))]

        def broken():
            raise RuntimeError("개발 작업 읽기 실패")

        for waits in (None, broken, lambda: None):
            env.runtime.views.dev_waits = waits
            assert await card_topics(env) == expected


@pytest.mark.parametrize("extra", [0, 1])
@async_test
async def test_dev_waits_respect_the_item_limit(tmp_path, extra):
    async with make_env(tmp_path / "h") as env:
        pid, card = await new_topic(env)
        seed_card(env, card)
        seed = Seeder(env.runtime)
        waiting = [f"topic_wait_{n:03d}" for n in range(PENDING_MAX_ITEMS - 1 + extra)]
        for n, topic_id in enumerate(waiting):
            seed.topic(topic_id, pid, 100 + n, "개발")
        env.runtime.views.dev_waits = lambda: waiting
        listed = await env.ok(await env.get("/pending"))
        got = [t["topic_id"] for t in listed["card_topics"]]
        assert got == sorted([card, *waiting])[:PENDING_MAX_ITEMS] and len(got) == PENDING_MAX_ITEMS
        assert listed["truncated"] is bool(extra)


# -- 갱신 이벤트 (AC-07) -----------------------------------------------------------------------------------------------
@async_test
async def test_emit_dev_sends_topic_updated_with_the_current_status(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        store, bus, views = env.runtime.store, env.runtime.bus, env.runtime.views
        before = tuple(store.one("SELECT * FROM topics WHERE id = ?", (head,)))
        seq = bus.last_seq
        view = emit_dev(bus, views, head)
        (event,) = events_after(env, seq)
        topic = await topic_of(env, head)
        assert view == topic and topic["dev_link"]["attention"] == "start"
        assert event.type == "topic.updated"
        assert event.data == {"topic": topic, "previous_status": topic["status"], "reason": "status", "takeoff": False}
        # 알림은 주제 행(updated_at·기억값)·글·전달을 만들거나 바꾸지 않는다
        assert tuple(store.one("SELECT * FROM topics WHERE id = ?", (head,))) == before
        assert store.scalar("SELECT COUNT(*) FROM messages") == store.scalar("SELECT COUNT(*) FROM deliveries") == 0


@async_test
async def test_emit_dev_ignores_a_missing_topic_and_never_raises(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        bus, views = env.runtime.bus, env.runtime.views
        seq = bus.last_seq
        assert emit_dev(bus, views, "topic_gone") is None

        def broken(*_args, **_kwargs):
            raise RuntimeError("방출 실패")

        with monkeypatch.context() as patch:
            patch.setattr(bus, "emit", broken)
            assert emit_dev(bus, views, head) is None
        assert events_after(env, seq) == []


@async_test
async def test_notifier_emits_once_on_the_loop_from_another_thread(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        bus, loop = env.runtime.bus, asyncio.get_running_loop()
        emitted_on: list[int] = []
        emit = bus.emit
        monkeypatch.setattr(bus, "emit", lambda *a, **k: (emitted_on.append(threading.get_ident()), emit(*a, **k))[1])
        notifier = DevNotifier(bus, env.runtime.views, lambda: loop)
        seq = bus.last_seq
        await asyncio.to_thread(notifier, head)
        await settle(env)
        assert emitted_on == [threading.get_ident()]
        assert [(e.type, e.data["topic"]["id"]) for e in events_after(env, seq)] == [("topic.updated", head)]


@async_test
async def test_notifier_on_the_loop_thread_defers_and_emits_once(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        loop, seq = asyncio.get_running_loop(), env.runtime.bus.last_seq
        DevNotifier(env.runtime.bus, env.runtime.views, lambda: loop)(head)
        assert events_after(env, seq) == []  # 부른 쪽의 처리가 끝난 다음 차례에 낸다
        await settle(env)
        assert len(events_after(env, seq)) == 1


@async_test
async def test_notifier_drops_without_a_usable_loop(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _pid, head, _lead = await linked(env)
        closed = asyncio.new_event_loop()
        closed.close()

        def broken():
            raise RuntimeError("루프 없음")

        class ClosingLoop:  # 확인과 넘기기 사이에 닫힌 루프
            def is_closed(self):
                return False

            def call_soon_threadsafe(self, *_args):
                raise RuntimeError("Event loop is closed")

        seq = env.runtime.bus.last_seq
        for loop_of in (lambda: None, lambda: closed, broken, ClosingLoop):
            assert DevNotifier(env.runtime.bus, env.runtime.views, loop_of)(head) is None
        await settle(env)
        assert events_after(env, seq) == []


# -- 프로젝트 삭제 때 짝 풀기 (AC-05·19) --------------------------------------------------------------------------------
@async_test
async def test_project_delete_unlinks_its_head_topics_before_deleting(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, head = await new_topic(env)
        store, calls = env.runtime.store, []

        def unlink(db, project_id):
            topics = [r[0] for r in db.execute("SELECT id FROM topics WHERE project_id = ?", (project_id,))]
            calls.append((db is store.conn, project_id, db.in_transaction, topics))

        monkeypatch.setattr(JobService, "unlink_head_project", staticmethod(unlink), raising=False)
        assert await env.ok(await env.delete(f"/projects/{pid}")) == {"id": pid, "deleted": True}
        assert calls == [(True, pid, True, [head])]
        assert store.one("SELECT 1 FROM projects WHERE id = ?", (pid,)) is None


@async_test
async def test_refused_project_delete_does_not_unlink_and_failed_unlink_keeps_the_project(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await new_topic(env)
        store, calls = env.runtime.store, []
        monkeypatch.setattr(JobService, "unlink_head_project", staticmethod(lambda _db, project_id: calls.append(project_id)), raising=False)
        monkeypatch.setattr(env.runtime.service, "_busy_counts", lambda *_args: (1, 0))
        assert (await env.delete(f"/projects/{pid}")).status_code == 409
        assert calls == []
        monkeypatch.undo()

        def broken(_db, _project_id):
            raise RuntimeError("짝 풀기 실패")

        monkeypatch.setattr(JobService, "unlink_head_project", staticmethod(broken), raising=False)
        assert (await env.delete(f"/projects/{pid}")).status_code == 500
        assert store.one("SELECT 1 FROM topics WHERE id = ?", (tid,)) is not None  # 짝만 남고 주제가 지워지는 일은 없다
