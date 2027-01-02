"""고객 채널 결속과 문의 상태를 임시 홈 및 가짜 고객으로 확인한다."""

import asyncio
import json
import threading

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Raise
from harness import async_test, make_env
from hejo_app.constants import CUSTOMER_RESULT_GRACE_SECONDS, CUSTOMER_WAIT_RETURN_DAYS
from hejo_app.runner import HermesError
from test_hv14_card_holding import at, card_entry, connect, members_of, only_topic, pending, sid, topic_of


def inquiry_card(label, references, *, buttons=("의견", "종결")):
    card = card_board(label, next_buttons=buttons)
    block = card["cards"][0]
    card["cards"] = [dict(block, ref=ref) for ref in references] or [block]
    return card


@async_test
async def test_reassignment_stops_reads_of_the_previous_profiles_other_customers(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        for key, profile in ((1, "mira"), (2, "mira"), (3, "atlas")):
            env.customers.add_session(profile, sid(key), cwd=ws, title=f"가짜 고객 {key}")
            env.customers.add_card(profile, sid(key), uid=f"sample-{key}", ts=at(120))

        loop = asyncio.get_running_loop()
        started = asyncio.Event()
        resume = threading.Event()
        read = env.customers.read_history

        def read_until_reconnected(profile, root):
            if profile == "mira" and root == sid(1):
                loop.call_soon_threadsafe(started.set)
                if not resume.wait(timeout=5):
                    raise TimeoutError("시험 중 채널을 바꾸지 못했어요")
            return read(profile, root)

        monkeypatch.setattr(env.customers, "read_history", read_until_reconnected)
        poll = asyncio.create_task(env.runtime.customers.run_once())
        try:
            await asyncio.wait_for(started.wait(), timeout=5)
            env.clock.advance(60)
            await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "atlas", "sources": ["instagram"]}))
        finally:
            resume.set()
            old = await poll

        assert (old.topics, old.messages) == (0, 0)
        assert ("read_history", "mira", sid(2)) not in env.customers.calls
        current = await env.runtime.customers.run_once()
        assert (current.topics, current.messages) == (1, 1)
        topic = await only_topic(env, pid)
        assert topic["origin"]["hermes_session_id"] == sid(3)
        assert topic["agents"] == ["atlas"]
        assert not env.fake.calls_of("run_turn")


@pytest.mark.parametrize("already_bound", [False, True])
@async_test
async def test_history_read_before_same_second_reconnect_is_discarded(tmp_path, monkeypatch, already_bound):
    async with make_env(tmp_path / "h") as env:
        env.clock.advance(10)
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        if already_bound:
            env.customers.add_text("mira", root, "등록된 가짜 문의", uid="sample-bound", ts=at(10))
            assert (await env.runtime.customers.run_once()).messages == 1
            topic = await only_topic(env, project)
            path = f"/topics/{topic['id']}/messages"
            before_messages = (await env.ok(await env.get(path)))["items"]
        env.customers.add_text("mira", root, "이전 읽기의 가짜 문의", uid="sample-old-read", ts=at(10))
        loop = asyncio.get_running_loop()
        started = asyncio.Event()
        resume = threading.Event()
        read = env.customers.read_history

        def hold_first_history(profile, root_id):
            snapshot = read(profile, root_id)
            if not resume.is_set():
                loop.call_soon_threadsafe(started.set)
                if not resume.wait(timeout=5):
                    raise TimeoutError("시험 중 채널을 다시 연결하지 못했어요")
            return snapshot

        monkeypatch.setattr(env.customers, "read_history", hold_first_history)
        poll = asyncio.create_task(env.runtime.customers.run_once())
        try:
            await asyncio.wait_for(started.wait(), timeout=5)
            await reconnect_customer_channel(env, project)
            seq = env.runtime.bus.last_seq
        finally:
            resume.set()
            old = await poll

        assert (old.topics, old.messages) == (0, 0)
        assert not env.runtime.bus.replay_after(seq)
        if already_bound:
            assert (await env.ok(await env.get(path)))["items"] == before_messages
        else:
            assert (await env.ok(await env.get(f"/projects/{project}/topics")))["items"] == []
        env.customers.add_text("mira", root, "다시 읽은 가짜 문의", uid="sample-new-read", ts=at(10))
        current = await env.runtime.customers.run_once()
        assert (current.topics, current.messages) == (0 if already_bound else 1, 2)
        topic = await only_topic(env, project)
        latest = (await env.ok(await env.get(f"/topics/{topic['id']}/messages")))["items"][-1]
        assert latest["text"] == "다시 읽은 가짜 문의"
        assert not env.fake.calls_of("run_turn")


@async_test
async def test_result_and_new_cards_stay_in_their_own_customer_topics(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        for key in (1, 2):
            env.customers.add_session("mira", sid(key), cwd=ws, title=f"가짜 고객 {key}")
            env.customers.add_card("mira", sid(key), card_board(f"대기 {key}"), uid=f"sample-{key}", ts=at(10))
        await env.runtime.customers.run_once()
        page = await env.ok(await env.get(f"/projects/{pid}/topics"))
        by_root = {topic["origin"]["hermes_session_id"]: topic for topic in page["items"]}
        first, second = by_root[sid(1)], by_root[sid(2)]

        env.customers.add_card("mira", sid(1), card_board("종결", next_buttons=()), uid="sample-close", ts=at(20))
        await env.runtime.customers.run_once()
        assert (await topic_of(env, first["id"]))["status"] == "DEPARTED"
        assert (await pending(env))["card_topics"] == [card_entry(second)]

        board = card_board("새 문의", next_buttons=("의견", "종결"))
        env.customers.add_card("mira", sid(1), board, uid="sample-new", ts=at(20))
        env.customers.add_card("mira", sid(1), board, uid="sample-new", ts=at(20))
        assert (await env.runtime.customers.run_once()).messages == 1
        recent = await env.ok(await env.get(f"/topics/{first['id']}/messages"))
        assert [message["card"]["next"] for message in recent["items"]] == [
            ["승인", "거절", "의견", "종결"], [], ["의견", "종결"],
        ]
        assert recent["items"][-1]["card"] == board
        assert (await topic_of(env, first["id"]))["status"] == "HOLDING"
        assert (await topic_of(env, second["id"]))["status"] == "HOLDING"
        assert (await env.runtime.customers.run_once()).messages == 0
        assert not env.fake.calls_of("run_turn")


@async_test
async def test_only_matching_identified_results_close_waits_in_one_customer_topic(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=ws)
        source = [
            (inquiry_card("첫 문의", ("inquiry-a",)), True),
            (inquiry_card("다음 문의", ("inquiry-b", "inquiry-b")), True),
            (inquiry_card("대상 불명 결과", ("inquiry-a", "inquiry-b"), buttons=()), True),
            (inquiry_card("첫 문의 결과", ("inquiry-a",), buttons=()), True),
            (inquiry_card("구판 결과", (), buttons=()), True),
            (inquiry_card("다음 문의 결과", ("inquiry-b",), buttons=()), False),
        ]
        for index, (board, waiting) in enumerate(source):
            env.customers.add_card("mira", root, board, uid=f"sample-inquiry-{index}", ts=at(10 + index))
            assert (await env.runtime.customers.run_once()).messages == 1
            topic = await only_topic(env, pid)
            assert topic["status"] == ("HOLDING" if waiting else "DEPARTED")
            assert topic["pending_count"] == 0
            assert (await pending(env))["card_topics"] == ([card_entry(topic)] if waiting else [])

        page = await env.ok(await env.get(f"/topics/{topic['id']}/messages"))
        assert [message["card"] for message in page["items"]] == [board for board, _ in source]
        assert not env.fake.calls_of("run_turn")


@async_test
async def test_archive_announces_all_waiting_card_authors_in_one_topic(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, topic = await waiting_with_two_authors(env)
        assert (await pending(env))["card_topics"] == [card_entry(topic)]
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "HOLDING"}

        for path, reason, state in (("archive", "archived", "STANDBY"), ("unarchive", "unarchived", "HOLDING")):
            seq = env.runtime.bus.last_seq
            await env.ok(await env.post(f"/topics/{topic['id']}/{path}"))
            events = env.runtime.bus.replay_after(seq)
            assert [event.type for event in events] == ["agent.status", "agent.status", "topic.updated"]
            assert {(event.data["profile"], event.data["status"]) for event in events[:2]} == {("mira", state), ("atlas", state)}
            assert events[-1].data["reason"] == reason
            assert events[-1].data["topic"]["status"] == "HOLDING"
        assert not env.fake.calls_of("run_turn")


async def waiting_with_two_authors(env):
    pid, ws = await connect(env)
    root = sid(1)
    env.customers.add_session("mira", root, cwd=ws)
    env.customers.add_card("mira", root, inquiry_card("첫 문의", ("inquiry-a",)), uid="sample-a", ts=at(10))
    await env.runtime.customers.run_once()

    env.clock.advance(60)
    await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "atlas", "sources": ["instagram"]}))
    env.customers.add_session("atlas", root, cwd=ws)
    env.customers.add_card("atlas", root, inquiry_card("다음 문의", ("inquiry-b",)), uid="sample-b", ts=at(80))
    await env.runtime.customers.run_once()
    return pid, await only_topic(env, pid)


@async_test
async def test_only_answered_inquiry_waits_for_result_and_returns_on_timeout(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, topic = await waiting_with_two_authors(env)
        path = f"/topics/{topic['id']}/messages"
        _, second = (await env.ok(await env.get(path)))["items"]
        env.clock.advance(40)
        env.fake.bind_session(sid(1), "atlas")
        env.fake.script("atlas", Complete("종결 결과 미확인"))
        await env.ok(await env.post(path, {"text": "종결", "customer_card_id": second["id"], "client_message_id": "sample-close"}), 201)
        await env.idle()
        assert (await topic_of(env, topic["id"]))["status"] == "HOLDING"
        assert (await pending(env))["card_topics"] == [card_entry(topic)]
        assert await members_of(env, pid) == {"mira": "HOLDING", "atlas": "STANDBY"}

        env.clock.advance(CUSTOMER_RESULT_GRACE_SECONDS)
        seq = env.runtime.bus.last_seq
        await env.runtime.customers.run_once()
        [event] = env.runtime.bus.replay_after(seq)
        assert event.type == "agent.status"
        assert (event.data["profile"], event.data["status"], event.data["topic_id"]) == ("atlas", "HOLDING", topic["id"])
        assert (await pending(env))["card_topics"] == [card_entry(topic)]
        assert len(env.fake.calls_of("run_turn")) == 1

        env.clock.advance(at(80 + CUSTOMER_WAIT_RETURN_DAYS * 86400) - env.clock.now().timestamp())
        seq = env.runtime.bus.last_seq
        await env.runtime.customers.run_once()
        [event] = env.runtime.bus.replay_after(seq)
        assert event.type == "agent.status"
        assert (event.data["profile"], event.data["status"]) == ("atlas", "STANDBY")
        assert (await pending(env))["card_topics"] == [card_entry(topic)]


async def show_approval_inquiry(env, project, root, references, *, delivery_number):
    board = inquiry_card("승인 요청", references, buttons=("승인", "거절"))
    env.customers.add_card("mira", root, board, uid=f"sample-approval-{delivery_number}", ts=at(10 * delivery_number))
    assert (await env.runtime.customers.run_once()).messages == 1
    topic = await only_topic(env, project)
    path = f"/topics/{topic['id']}/messages"
    snapshot = await env.ok(await env.get(path))
    assert snapshot["items"][-1]["card"] == board
    return path, snapshot


async def assert_card_request_refused(env, path, body):
    response = await env.post(path, body)
    assert response.status_code == 400
    error = response.json()["error"]
    assert (error["code"], error["details"]["field"]) == ("invalid_request", "customer_card_id")


@async_test
async def test_multiple_inquiry_references_refuse_even_the_latest_button(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a", "inquiry-b"), delivery_number=1)
        [card] = snapshot["items"]
        topic = await only_topic(env, project)
        assert topic["status"] == "HOLDING"
        assert (await pending(env))["card_topics"] == [card_entry(topic)]
        seq = env.runtime.bus.last_seq

        await assert_card_request_refused(env, path, {
            "text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-ambiguous",
        })
        await env.idle()
        assert (await env.ok(await env.get(path))) == snapshot
        assert not env.runtime.bus.replay_after(seq)
        assert not env.fake.calls_of("run_turn")
        assert (await topic_of(env, topic["id"]))["status"] == "HOLDING"


@async_test
async def test_ambiguous_approval_waits_until_every_named_inquiry_has_its_own_card(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        await show_approval_inquiry(env, project, root, ("inquiry-a", "inquiry-b"), delivery_number=1)
        for index, (ref, waiting) in enumerate((("inquiry-a", True), ("inquiry-b", False))):
            env.customers.add_card("mira", root, inquiry_card("결과", (ref,), buttons=()),
                                   uid=f"sample-result-{index}", ts=at(20 + index))
            assert (await env.runtime.customers.run_once()).messages == 1
            topic = await only_topic(env, project)
            assert topic["status"] == ("HOLDING" if waiting else "DEPARTED")
            assert (await pending(env))["card_topics"] == ([card_entry(topic)] if waiting else [])


@async_test
async def test_latest_card_without_reference_waits_beside_a_closed_inquiry(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.customers.add_card("mira", root, inquiry_card("종결", ("inquiry-a",), buttons=()), uid="sample-closed", ts=at(10))
        assert (await env.runtime.customers.run_once()).messages == 1
        assert (await only_topic(env, project))["status"] == "DEPARTED"

        await show_approval_inquiry(env, project, root, (), delivery_number=2)
        topic = await only_topic(env, project)
        assert topic["status"] == "HOLDING"
        assert (await pending(env))["card_topics"] == [card_entry(topic)]


@pytest.mark.parametrize("references", [("inquiry-a",), ("inquiry-a", "inquiry-b")], ids=["identified", "ambiguous"])
@async_test
async def test_typed_answer_follows_the_result_grace_and_expires(tmp_path, references):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, _ = await show_approval_inquiry(env, project, root, references, delivery_number=1)
        env.clock.advance(40)
        env.fake.script("mira", Complete("처리하겠습니다"))
        await env.ok(await env.post(path, {"text": "승인", "client_message_id": "sample-typed"}), 201)
        await env.idle()
        topic = await only_topic(env, project)
        assert topic["status"] == "DEPARTED" and (await pending(env))["card_topics"] == []

        env.clock.advance(CUSTOMER_RESULT_GRACE_SECONDS)
        assert (await topic_of(env, topic["id"]))["status"] == "HOLDING"

        env.customers.add_text("mira", root, "보냈어요", uid="sample-plain-result", ts=at(120))
        assert (await env.runtime.customers.run_once()).messages == 1
        env.clock.advance(40 * 86400)
        assert (await topic_of(env, topic["id"]))["status"] == "DEPARTED"
        assert (await pending(env))["card_topics"] == []
        await env.ok(await env.delete(f"/topics/{topic['id']}"))


@async_test
async def test_typed_answer_does_not_answer_a_newer_inquiry(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, _ = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        env.clock.advance(40)
        env.fake.script("mira", Complete("처리하겠습니다"))
        await env.ok(await env.post(path, {"text": "승인", "client_message_id": "sample-typed"}), 201)
        await env.idle()

        await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=8)
        topic = await only_topic(env, project)
        assert topic["status"] == "HOLDING"
        env.clock.advance(40 * 86400)
        # 답이 없는 새 문의는 기간이 지나도 남는다.
        assert (await topic_of(env, topic["id"]))["status"] == "HOLDING"
        assert (await pending(env))["card_topics"] == [card_entry(topic)]


@async_test
async def test_failed_approval_cannot_be_retried_after_new_inquiry_arrives(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [first] = snapshot["items"]
        env.fake.script("mira", Raise(HermesError("승인 접수 미확인")))
        before = await env.ok(await env.post(path, {
            "text": "승인", "customer_card_id": first["id"], "client_message_id": "sample-failed-approval",
        }), 201)
        await env.idle()
        [failed] = before["deliveries"]

        _, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=2)
        assert snapshot["items"][-1]["id"] != first["id"]
        seq = env.runtime.bus.last_seq
        refused = await env.post(f"/deliveries/{failed['id']}/retry", {})
        assert refused.status_code == 409
        error = refused.json()["error"]
        assert error["code"] == "delivery_not_retryable"
        assert error["details"] == {"delivery_id": failed["id"], "state": "failed"}
        await env.idle()
        assert (await env.ok(await env.get(path))) == snapshot
        assert not env.runtime.bus.replay_after(seq)
        assert [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")] == [failed["id"]]


@async_test
async def test_customer_button_receipt_replays_exact_request_after_channel_disconnect(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [first] = snapshot["items"]
        request = {"text": "승인", "customer_card_id": first["id"], "client_message_id": "sample-first-approval"}
        env.fake.script("mira", Complete("승인 처리 결과는 고객 기록이 알려 줍니다"))
        receipt = await env.ok(await env.post(path, request), 201)
        await env.idle()

        _, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=2)
        second = snapshot["items"][-1]
        seq = env.runtime.bus.last_seq
        assert (await env.ok(await env.post(path, request), 201)) == receipt
        await assert_card_request_refused(env, path, dict(request, customer_card_id=second["id"]))
        await assert_card_request_refused(env, path, dict(request, text="거절"))
        await env.ok(await env.delete(f"/projects/{project}/customer-channel"))
        assert (await env.ok(await env.post(path, request), 201)) == receipt
        await assert_card_request_refused(env, path, dict(request, customer_card_id=second["id"], client_message_id="sample-next-approval"))
        await env.idle()
        assert (await env.ok(await env.get(path))) == snapshot
        assert not env.runtime.bus.replay_after(seq)
        assert [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")] == [receipt["deliveries"][0]["id"]]


@pytest.mark.parametrize("change", ["none", "new_card", "new_text", "disconnect", "reassign", "source", "reconnect",
                                    "same_second"])
@async_test
async def test_queued_approval_rechecks_customer_card_and_channel_before_running(tmp_path, change):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        if change == "same_second":
            env.clock.advance(10)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [card] = snapshot["items"]
        topic = card["topic_id"]
        store = env.runtime.store
        session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id=? AND profile='mira'", (topic,))
        request = {"text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-waiting-approval"}
        env.fake.script("mira", Complete("승인 처리 결과 확인 대기"))

        async with env.runtime.engine.session_lock(session):
            receipt = await env.ok(await env.post(path, request), 201)
            [delivery] = receipt["deliveries"]
            assert delivery["state"] == "queued"
            assert store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],)) == "queued"
            assert not env.fake.calls_of("run_turn")
            await assert_card_request_refused(env, path, dict(request, client_message_id="sample-second-click"))
            if change == "new_card":
                await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=2)
            elif change == "new_text":
                env.customers.add_text("mira", root, "새 가짜 문의가 들어왔어요", uid="sample-next-inquiry", ts=at(20))
                assert (await env.runtime.customers.run_once()).messages == 1
            elif change in ("disconnect", "reconnect", "same_second"):
                await env.ok(await env.delete(f"/projects/{project}/customer-channel"))
                if change == "reconnect":
                    env.clock.advance(60)
                if change != "disconnect":
                    await env.ok(await env.put(f"/projects/{project}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
            elif change == "reassign":
                await env.ok(await env.put(f"/projects/{project}/customer-channel", {"profile": "atlas", "sources": ["instagram"]}))
            elif change == "source":
                await env.ok(await env.put(f"/projects/{project}/customer-channel", {"profile": "mira", "sources": ["naver_talk"]}))

        await env.idle()
        assert (await env.ok(await env.post(path, request), 201)) == receipt
        await env.idle()
        observed = store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],))
        turns = [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")]
        if change == "none":
            assert observed == "done"
            assert turns == [delivery["id"]]
        else:
            assert observed == "failed"
            assert turns == []


@async_test
async def test_gateway_checks_customer_card_again_after_prepare_wait(tmp_path, fake_gateway, monkeypatch):
    from hejo_app.hermes_gateway import GatewayPool
    from test_delivery_restart import Server

    loop = asyncio.get_running_loop()
    ready_to_submit = asyncio.Event()
    resume = threading.Event()
    rpc = GatewayPool.rpc

    async def wait_before_submit(pool, profile, method, params, **kwargs):
        if method == "prompt.submit":
            loop.call_soon_threadsafe(ready_to_submit.set)
            if not await asyncio.to_thread(resume.wait, 5):
                raise TimeoutError("시험 중 새 문의를 읽지 못했어요")
        return await rpc(pool, profile, method, params, **kwargs)

    monkeypatch.setattr(GatewayPool, "rpc", wait_before_submit)
    root = sid(1)
    fake_gateway.add_session("mira", root)
    async with Server(tmp_path / "h", fake_gateway).run() as env:
        project, workspace = await connect(env)
        env.customers.add_session("mira", root, cwd=workspace)
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [card] = snapshot["items"]
        receipt = await env.ok(await env.post(path, {
            "text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-gateway-approval",
        }), 201)
        try:
            await asyncio.wait_for(ready_to_submit.wait(), 5)
            await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=2)
        finally:
            resume.set()
        await env.idle()

        [delivery] = receipt["deliveries"]
        store = env.runtime.store
        assert store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],)) == "failed"
        assert not fake_gateway.calls_of("prompt.submit")


async def reconnect_customer_channel(env, project):
    path = f"/projects/{project}/customer-channel"
    old = (await env.ok(await env.get(f"/projects/{project}")))["customer_channel"]
    assert (await env.ok(await env.delete(path)))["customer_channel"] is None
    new = await env.ok(await env.put(path, {"profile": old["profile"], "sources": old["sources"]}))
    assert new["customer_channel"] == old


def assert_disconnection_is_private(*payloads):
    assert "customer_card_disconnected" not in json.dumps(payloads, ensure_ascii=False)


@pytest.mark.parametrize("reconnect", [False, True])
@async_test
async def test_running_customer_button_not_yet_submitted_before_restart(tmp_path, fake_gateway, monkeypatch, reconnect):
    from test_delivery_restart import Server

    root = sid(1)
    fake_gateway.add_session("mira", root)
    server = Server(tmp_path / "h", fake_gateway)
    server.clock.advance(10)
    running = asyncio.Event()
    release = asyncio.Event()

    async with server.run() as env:
        project, workspace = await connect(env)
        env.customers.add_session("mira", root, cwd=workspace)
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [card] = snapshot["items"]
        request = {"text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-before-restart"}
        async def pause_before_execution(*_):
            running.set()
            # 종료할 때 취소된다. 새 런타임은 실제 복구 경로로 시작한다.
            await release.wait()

        monkeypatch.setattr(env.runtime.engine, "_execute", pause_before_execution)
        receipt = await env.ok(await env.post(path, request), 201)
        [delivery] = receipt["deliveries"]
        await asyncio.wait_for(running.wait(), 5)
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],)) == "running"
        assert not fake_gateway.calls_of("prompt.submit")
        if reconnect:
            await reconnect_customer_channel(env, project)

    async with server.run() as env:
        await env.idle()
        assert (await env.ok(await env.post(path, request), 201)) == receipt
        state = env.runtime.store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],))
        submits = [call["submission_id"] for call in fake_gateway.calls_of("prompt.submit")]
        assert (state, submits) == (("failed", []) if reconnect else ("done", [delivery["id"]]))
        assert_disconnection_is_private(receipt, await env.ok(await env.get(path)))


@pytest.mark.parametrize("lost_receipt", [False, True])
@async_test
async def test_customer_button_already_submitted_before_reconnect_and_restart_is_only_listened_to(tmp_path, fake_gateway, lost_receipt):
    from fake_gateway import Complete as GatewayComplete, Hold
    from test_delivery_restart import Server

    root = sid(1)
    fake_gateway.add_session("mira", root)
    server = Server(tmp_path / "h", fake_gateway)
    server.clock.advance(10)
    release = threading.Event()
    if lost_receipt:
        fake_gateway.trouble("prompt.submit", after=True)
    fake_gateway.script("mira", Hold(release), GatewayComplete(text="이미 접수한 가짜 문의의 결과"))
    try:
        async with server.run() as env:
            project, workspace = await connect(env)
            env.customers.add_session("mira", root, cwd=workspace)
            path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
            [card] = snapshot["items"]
            request = {"text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-already-submitted"}
            receipt = await env.ok(await env.post(path, request), 201)
            [delivery] = receipt["deliveries"]
            await server.started()
            assert server.asked() == [delivery["id"]]
            await reconnect_customer_channel(env, project)

        async with server.run() as env:
            release.set()
            await env.idle()
            assert (await env.ok(await env.post(path, request), 201)) == receipt
            messages = await env.ok(await env.get(path))
            assert messages["items"][-1]["text"] == "이미 접수한 가짜 문의의 결과"
            assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id=?", (delivery["id"],)) == "done"
            assert server.asked() == [delivery["id"]]
            assert [call["submission_id"] for call in fake_gateway.calls_of("prompt.submit")] == [delivery["id"]]
            assert_disconnection_is_private(receipt, messages)
    finally:
        release.set()


@pytest.mark.parametrize("change", ["disconnect", "replace_profile", "remove_one_source", "remove_member"])
@async_test
async def test_first_click_on_disconnected_card_refuses_and_other_source_is_untouched(tmp_path, change):
    async with make_env(tmp_path / "h") as env:
        env.clock.advance(10)
        project, workspace = await connect(env)
        roots = [sid(1), sid(2, "naver_talk")]
        for root, source in zip(roots, ("instagram", "naver_talk"), strict=True):
            env.customers.add_session("mira", root, source=source, cwd=workspace)
            env.fake.bind_session(root, "mira")
            env.customers.add_card("mira", root, inquiry_card("승인 요청", (f"sample-{source}",), buttons=("승인",)),
                                   uid=f"sample-approval-{source}", ts=at(10))
        assert (await env.runtime.customers.run_once()).messages == 2
        topics = (await env.ok(await env.get(f"/projects/{project}/topics")))["items"]
        paths = {topic["origin"]["hermes_session_id"]: f"/topics/{topic['id']}/messages" for topic in topics}
        snapshots = {root: await env.ok(await env.get(paths[root])) for root in roots}

        if change == "disconnect":
            await reconnect_customer_channel(env, project)
        elif change == "remove_member":
            removed = await env.ok(await env.delete(f"/projects/{project}/members/mira"))
            assert removed["customer_channel"] is None
            await env.ok(await env.post(f"/projects/{project}/members", {"profiles": ["mira"]}))
            await env.ok(await env.put(f"/projects/{project}/customer-channel", {"profile": "mira", "sources": ["instagram", "naver_talk"]}))
        else:
            channel = f"/projects/{project}/customer-channel"
            original = {"profile": "mira", "sources": ["instagram", "naver_talk"]}
            changed = (dict(original, profile="atlas") if change == "replace_profile"
                       else dict(original, sources=["naver_talk"]))
            await env.ok(await env.put(channel, changed))
            await env.ok(await env.put(channel, original))

        seq = env.runtime.bus.last_seq
        [disconnected, other] = [snapshots[root]["items"][0] for root in roots]
        if change == "remove_member":
            assert [env.runtime.store.scalar("SELECT customer_card_disconnected FROM messages WHERE id=?", (card["id"],))
                    for card in (disconnected, other)] == [1, 1]
        await assert_card_request_refused(env, paths[roots[0]], {
            "text": "승인", "customer_card_id": disconnected["id"], "client_message_id": "sample-first-stale-click",
        })
        other_request = {"text": "승인", "customer_card_id": other["id"], "client_message_id": "sample-other-source-click"}
        if change != "remove_one_source":
            await assert_card_request_refused(env, paths[roots[1]], other_request)
            assert (await env.ok(await env.get(paths[roots[1]]))) == snapshots[roots[1]]
        assert (await env.ok(await env.get(paths[roots[0]]))) == snapshots[roots[0]]
        assert not env.runtime.bus.replay_after(seq)
        assert not env.fake.calls_of("run_turn")
        if change == "remove_one_source":
            receipt = await env.ok(await env.post(paths[roots[1]], other_request), 201)
            await env.idle()
            assert [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")] == [receipt["deliveries"][0]["id"]]
            assert_disconnection_is_private(receipt)
        assert_disconnection_is_private(
            *[await env.ok(await env.get(paths[root])) for root in roots],
            [event.data for event in env.runtime.bus.replay_after(0)],
        )


@async_test
async def test_legacy_unmarked_card_before_current_connection_cannot_be_submitted(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project, workspace = await connect(env)
        root = sid(1)
        env.customers.add_session("mira", root, cwd=workspace)
        env.fake.bind_session(root, "mira")
        path, snapshot = await show_approval_inquiry(env, project, root, ("inquiry-a",), delivery_number=1)
        [card] = snapshot["items"]
        env.clock.advance(60)
        store = env.runtime.store
        # 구판에서 연결 시각만 바뀌고 원본 카드에 해제 표식이 남지 않은 자료다.
        store.run("UPDATE projects SET customer_connected_at=? WHERE id=?", (store.now_ts(), project))
        assert not store.scalar("SELECT customer_card_disconnected FROM messages WHERE id=?", (card["id"],))
        seq = env.runtime.bus.last_seq
        request = {"text": "승인", "customer_card_id": card["id"], "client_message_id": "sample-unmarked-old-card"}
        await assert_card_request_refused(env, path, request)
        assert (await env.ok(await env.get(path))) == snapshot
        assert not env.runtime.bus.replay_after(seq)
        assert not env.fake.calls_of("run_turn")

        _, fresh = await show_approval_inquiry(env, project, root, ("inquiry-b",), delivery_number=7)
        receipt = await env.ok(await env.post(path, dict(request, customer_card_id=fresh["items"][-1]["id"])), 201)
        await env.idle()
        assert [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")] == [receipt["deliveries"][0]["id"]]
