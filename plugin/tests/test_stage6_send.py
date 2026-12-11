"""6단계 전송(SPEC 1·3절): `client_message_id` 24시간 멱등, `attachments` 검증·연결, `mode` queue/steer, 중단.

보호하는 계약: 6절 전송(멱등·첨부·mode)·중단, 11.4절 순서, 12절 오류 코드(`attachment_not_found`·`too_many_attachments`·`invalid_request`)."""

from __future__ import annotations

import asyncio

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Gate, ToolStart, Wait
from harness import TestClock, async_test, make_env, messages, new_topic, settle, wait_for
from hejo_app.runner import HermesError, HermesUnavailable
from stage6_util import agent_replies, delivery_state, ok_message, post_message, stored_events, upload, wait_running


def counts(env, topic_id: str) -> tuple[int, int, int]:
    store = env.runtime.store
    return (
        store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ?", (topic_id,)),
        store.scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id = ?", (topic_id,)),
        store.scalar("SELECT COUNT(*) FROM events"),
    )


# -- 멱등 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_same_client_message_id_replays_the_first_response_without_new_rows_or_events(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        first = await ok_message(env, tid, text="안녕", to=["mira"], client_message_id="cmid-1")
        assert first["deliveries"][0]["state"] == "queued"
        await env.idle()
        before = counts(env, tid)
        assert delivery_state(env, first["deliveries"][0]["id"]) == "done"
        again = await post_message(env, tid, text="안녕", to=["mira"], client_message_id="cmid-1")
        assert again.status_code == 201
        assert again.json() == first  # 이미 끝난 전달이어도 처음 응답(queued) 그대로
        await env.idle()
        assert counts(env, tid) == before  # 메시지·전달·이벤트가 늘지 않는다
        assert len(fake.calls_of("run_turn")) == 1
        # 본문이 달라도 같은 키는 처음 응답을 돌려준다(키가 주인이다)
        other_text = await env.ok(await post_message(env, tid, text="다른 말", to=["mira"], client_message_id="cmid-1"), 201)
        assert other_text == first


@async_test
async def test_client_message_id_is_scoped_per_topic_and_unkeyed_sends_are_never_deduplicated(hermes_home):
    async with make_env(hermes_home) as env:
        _, t1 = await new_topic(env)
        _, t2 = await new_topic(env)
        a = await ok_message(env, t1, text="x", to=["mira"], client_message_id="same")
        b = await ok_message(env, t2, text="x", to=["mira"], client_message_id="same")
        assert a["message"]["id"] != b["message"]["id"]
        c = await ok_message(env, t1, text="x", to=["mira"])
        d = await ok_message(env, t1, text="x", to=["mira"])
        assert c["message"]["id"] != d["message"]["id"]
        await env.idle()


@async_test
async def test_client_message_id_is_remembered_24_hours_then_treated_as_new(hermes_home):
    clock = TestClock()
    async with make_env(hermes_home, clock=clock) as env:
        _, tid = await new_topic(env)
        first = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")
        await env.idle()
        clock.advance(23 * 3600 + 59 * 60)
        within = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")
        assert within == first
        clock.advance(2 * 60)  # 24시간 1분 뒤
        fresh = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")
        assert fresh["message"]["id"] != first["message"]["id"]
        await env.idle()
        users = env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user'", (tid,))
        assert users == 2
        replay = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")  # 새 키가 다시 24시간 기억된다
        assert replay == fresh


@async_test
async def test_replay_still_works_after_the_topic_was_archived_but_new_keys_are_refused(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        first = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")
        await env.idle()
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        assert await env.ok(await post_message(env, tid, text="a", to=["mira"], client_message_id="k"), 201) == first
        refused = await post_message(env, tid, text="a", to=["mira"], client_message_id="k2")
        assert refused.status_code == 409 and refused.json()["error"]["code"] == "topic_archived"


@async_test
async def test_failed_validation_does_not_consume_the_client_message_id(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        bad = await post_message(env, tid, text="a", to=["mira"], client_message_id="k", attachments=["att_nope"])
        assert bad.status_code == 404
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM client_messages") == 0
        good = await ok_message(env, tid, text="a", to=["mira"], client_message_id="k")  # 같은 키로 고쳐서 다시 보낼 수 있다
        assert good["message"]["text"] == "a"
        await env.idle()


# -- 본문 검증 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("extra, field", [
    ({"mode": "interrupt"}, "mode"),
    ({"mode": ""}, "mode"),
    ({"mode": 1}, "mode"),
    ({"mode": ["queue"]}, "mode"),
    ({"client_message_id": ""}, "client_message_id"),
    ({"client_message_id": "x" * 65}, "client_message_id"),
    ({"client_message_id": 5}, "client_message_id"),
    ({"attachments": "att_1"}, "attachments"),
    ({"attachments": [1]}, "attachments"),
    ({"attachments": [""]}, "attachments"),
    ({"unknown_field": 1}, "unknown_field"),
])
@async_test
async def test_invalid_send_options_are_400_and_nothing_is_saved(hermes_home, extra, field):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        before = counts(env, tid)
        response = await post_message(env, tid, text="a", to=["mira"], **extra)
        assert response.status_code == 400, response.text
        error = response.json()["error"]
        assert error["code"] == "invalid_request" and error["details"] == {"field": field}
        assert counts(env, tid) == before
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM client_messages") == 0


@async_test
async def test_client_message_id_of_exactly_64_chars_and_both_modes_are_accepted(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        await ok_message(env, tid, text="a", to=["mira"], client_message_id="x" * 64, mode="queue")
        await ok_message(env, tid, text="b", to=["mira"], client_message_id="y", mode="steer")
        await ok_message(env, tid, text="c", to=["mira"], mode=None, attachments=None, client_message_id=None)  # null은 없는 것과 같다
        await env.idle()


# -- 첨부 연결 ------------------------------------------------------------------------------------------------------
@async_test
async def test_unknown_and_other_topic_attachments_are_404_and_nothing_is_saved(hermes_home):
    async with make_env(hermes_home) as env:
        _, t1 = await new_topic(env)
        _, t2 = await new_topic(env)
        mine = await upload(env, t1)
        theirs = await upload(env, t2)
        before = counts(env, t1)
        for ids, missing in ((["att_missing"], "att_missing"), ([mine["id"], theirs["id"]], theirs["id"])):
            response = await post_message(env, t1, text="a", to=["mira"], attachments=ids)
            assert response.status_code == 404
            error = response.json()["error"]
            assert error["code"] == "attachment_not_found" and error["details"] == {"attachment_id": missing}
        assert counts(env, t1) == before


@async_test
async def test_attachment_count_limits_10_images_and_20_total(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        images = [(await upload(env, tid, f"i{n}.png"))["id"] for n in range(11)]
        files = [(await upload(env, tid, f"f{n}.txt", "text/plain", b"abc"))["id"] for n in range(11)]
        before = counts(env, tid)
        too_many_images = await post_message(env, tid, text="a", to=["mira"], attachments=images)  # 이미지 11
        assert too_many_images.status_code == 400
        assert too_many_images.json()["error"] == {
            "code": "too_many_attachments", "message": too_many_images.json()["error"]["message"],
            "details": {"kind": "image", "max": 10, "count": 11}}
        over_total = await post_message(env, tid, text="a", to=["mira"], attachments=images[:10] + files[:11])  # 총 21
        assert over_total.status_code == 400
        assert over_total.json()["error"]["code"] == "too_many_attachments"
        assert over_total.json()["error"]["details"] == {"kind": "total", "max": 20, "count": 21}
        assert counts(env, tid) == before  # 둘 다 아무것도 저장하지 않았다
        ok = await ok_message(env, tid, text="a", to=["mira"], attachments=images[:10] + files[:10])  # 이미지 10 + 파일 10 = 20
        assert ok["message"]["state"] == "completed"
        await env.idle()


@async_test
async def test_attachments_reach_the_runner_at_delivery_start_and_can_be_reused(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        image = await upload(env, tid, "shot.png", "image/png", b"\x89PNG\r\n\x1a\nXX")
        report = await upload(env, tid, "report.pdf", "application/pdf", b"%PDF-1.4 abc")
        await ok_message(env, tid, text="비교해줘", to=["mira"], attachments=[image["id"], report["id"], image["id"]])  # 중복은 한 번만
        await env.idle()
        call = fake.calls_of("run_turn")[0]
        assert [(a["kind"], a["name"], a["mime"], a["size"]) for a in call["attachments"]] == [
            ("image", "shot.png", "image/png", 10), ("file", "report.pdf", "application/pdf", 12)]
        assert all(a["path"].endswith(a["name"]) is False for a in call["attachments"])  # 경로는 저장된 id 파일(이름이 아니다)
        # 다시 전송해도 같은 첨부를 쓴다
        await ok_message(env, tid, text="한 번 더", to=["mira"], attachments=[report["id"]])
        await env.idle()
        assert [a["name"] for a in fake.calls_of("run_turn")[1]["attachments"]] == ["report.pdf"]
        # 첨부 없는 전송에는 첨부가 없다
        await ok_message(env, tid, text="그냥", to=["mira"])
        await env.idle()
        assert fake.calls_of("run_turn")[2]["attachments"] == []


@async_test
async def test_attachment_cleaned_before_delivery_is_skipped_not_fatal(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        att = await upload(env, tid)
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        await ok_message(env, tid, text="a", to=["mira"])  # 앞 전달이 막고 있어
        await wait_for(lambda: fake.calls_of("run_turn") != [])
        await ok_message(env, tid, text="b", to=["mira"], attachments=[att["id"]])
        env.runtime.store.run("DELETE FROM attachments WHERE id = ?", (att["id"],))  # 대기 중에 정리됨
        gate.open()
        await env.idle()
        assert fake.calls_of("run_turn")[1]["attachments"] == []
        assert delivery_state(env, env.runtime.store.scalar("SELECT id FROM deliveries ORDER BY seq DESC LIMIT 1")) == "done"


# -- queue ----------------------------------------------------------------------------------------------------------
@async_test
async def test_queue_mode_starts_after_the_running_delivery_for_the_same_session_in_order(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Delta("첫째"), Wait(gate), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        b = await ok_message(env, tid, text="B", to=["mira"], mode="queue")
        c = await ok_message(env, tid, text="C", to=["mira"])  # mode 기본값은 queue
        assert b["deliveries"][0]["state"] == "queued" and c["deliveries"][0]["state"] == "queued"
        await settle(env)
        assert delivery_state(env, b["deliveries"][0]["id"]) == "queued"  # 앞 전달이 끝나기 전에는 시작하지 않는다
        assert delivery_state(env, c["deliveries"][0]["id"]) == "queued"
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["A"]
        gate.open()
        await env.idle()
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["A", "B", "C"]  # 보낸 순서대로
        assert fake.max_active_by_session[next(iter(fake.max_active_by_session))] == 1
        replies = await agent_replies(env, tid)
        assert [r["delivery_id"] for r in replies] == [x["deliveries"][0]["id"] for x in (a, b, c)]
        assert all(delivery_state(env, x["deliveries"][0]["id"]) == "done" for x in (a, b, c))


@async_test
async def test_queue_mode_does_not_block_other_agents(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        other = await ok_message(env, tid, text="B", to=["atlas"])
        await wait_for(lambda: delivery_state(env, other["deliveries"][0]["id"]) == "done")  # atlas는 기다리지 않는다
        assert delivery_state(env, a["deliveries"][0]["id"]) == "running"
        gate.open()
        await env.idle()


# -- steer ----------------------------------------------------------------------------------------------------------
@async_test
async def test_steer_injects_into_the_running_reply_and_shares_its_message(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Delta("앞 "), Wait(gate), Delta("뒤"), Complete())
        a = await ok_message(env, tid, text="원래 일", to=["mira"])
        a_dlv = a["deliveries"][0]["id"]
        await wait_running(env, a_dlv)
        reply_id = env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (a_dlv,))
        att = await upload(env, tid, "note.txt", "text/plain", b"memo")
        async with env.stream() as stream:
            b = await ok_message(env, tid, text="방향 바꿔", to=["mira"], mode="steer", attachments=[att["id"]])
            b_dlv = b["deliveries"][0]
            assert b_dlv["state"] == "running" and b_dlv["reply_message_id"] == reply_id  # 만들어지자마자 running, 진행 중인 그 답
            await wait_for(lambda: fake.calls_of("steer") != [])
            steer = fake.calls_of("steer")[0]
            assert steer["text"] == "방향 바꿔" and steer["profile"] == "mira"
            assert [(x["kind"], x["name"]) for x in steer["attachments"]] == [("file", "note.txt")]
            assert len(fake.calls_of("run_turn")) == 1  # 새 턴을 시작하지 않는다
            assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE author_kind = 'agent'") == 1  # 새 답 메시지 없음
            assert delivery_state(env, b_dlv["id"]) == "running"
            gate.open()
            await env.idle()
            await stream.read_until(lambda t: t.count("event: message.completed") >= 2)
            events = stream.text
        assert delivery_state(env, a_dlv) == "done" and delivery_state(env, b_dlv["id"]) == "done"  # 그 답이 끝나면 함께 done
        (reply,) = await agent_replies(env, tid)
        assert reply["id"] == reply_id and reply["text"] == "앞 뒤" and reply["state"] == "completed"
        completed = [e for e in stored_events(env, "message.completed")]
        assert [e["data"]["delivery"]["id"] for e in completed] == [a_dlv, b_dlv["id"]]
        assert {e["data"]["message"]["id"] for e in completed} == {reply_id}
        created_agent = [e for e in stored_events(env, "message.created") if e["data"]["message"]["author_kind"] == "agent"]
        assert len(created_agent) == 1  # 직원 답의 created는 한 번뿐
        assert events.count("event: message.completed") == 2


@async_test
async def test_steer_when_nothing_is_running_behaves_like_queue(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        sent = await ok_message(env, tid, text="처음", to=["mira"], mode="steer")
        assert sent["deliveries"][0]["state"] == "queued" and sent["deliveries"][0]["reply_message_id"] is None
        await env.idle()
        assert fake.calls_of("steer") == [] and len(fake.calls_of("run_turn")) == 1
        assert delivery_state(env, sent["deliveries"][0]["id"]) == "done"


@async_test
async def test_steer_decision_is_per_recipient(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("미라"), Complete())
        first = await ok_message(env, tid, text="미라만", to=["mira"])
        await wait_running(env, first["deliveries"][0]["id"])
        both = await ok_message(env, tid, text="둘 다", to=["mira", "atlas"], mode="steer")
        states = {d["recipient_profile"]: d for d in both["deliveries"]}
        assert states["mira"]["state"] == "running" and states["mira"]["reply_message_id"]
        assert states["atlas"]["state"] == "queued" and states["atlas"]["reply_message_id"] is None  # atlas는 진행 중이 아니다
        gate.open()
        await env.idle()
        assert [c["profile"] for c in fake.calls_of("steer")] == ["mira"]
        assert [c["profile"] for c in fake.calls_of("run_turn")] == ["mira", "atlas"]
        assert all(delivery_state(env, d["id"]) == "done" for d in both["deliveries"])


@async_test
async def test_steer_failure_fails_only_the_steered_delivery_and_the_reply_continues(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("계속"), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        fake.steer_error = HermesError("거부됨")
        b = await ok_message(env, tid, text="B", to=["mira"], mode="steer")
        await wait_for(lambda: delivery_state(env, b["deliveries"][0]["id"]) == "failed")
        row = env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (b["deliveries"][0]["id"],))
        assert row["error_code"] == "hermes_error"
        assert delivery_state(env, a["deliveries"][0]["id"]) == "running"  # 진행 중인 답은 그대로
        gate.open()
        await env.idle()
        assert delivery_state(env, a["deliveries"][0]["id"]) == "done"
        fake.steer_error = HermesUnavailable("끊김")
        fake.script("mira", Wait(Gate()), Complete())  # 다음 턴은 열리지 않는 문(아래에서 중단한다)
        c = await ok_message(env, tid, text="C", to=["mira"])
        await wait_running(env, c["deliveries"][0]["id"])
        d = await ok_message(env, tid, text="D", to=["mira"], mode="steer")
        await wait_for(lambda: delivery_state(env, d["deliveries"][0]["id"]) == "failed")
        assert env.runtime.store.scalar("SELECT error_code FROM deliveries WHERE id = ?", (d["deliveries"][0]["id"],)) == "hermes_unavailable"
        fake.steer_error = None
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()


@async_test
async def test_steer_sent_just_as_the_reply_finishes_runs_as_a_normal_delivery(hermes_home):
    """진행 중이던 답이 Hermes에 끼워 넣기 전에 끝나면 그 전달은 새 답을 만드는 일반 전달로 처음부터 돈다(보낸 말이 사라지지 않는다)."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("끝"), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        engine = env.runtime.engine
        original = engine._run_steer
        started = asyncio.Event()

        async def delayed(delivery_id: str) -> None:  # 끼워 넣기 작업이 늦게 시작한다
            await started.wait()
            await original(delivery_id)

        engine._run_steer = delayed  # type: ignore[method-assign]
        b = await ok_message(env, tid, text="B", to=["mira"], mode="steer")
        assert b["deliveries"][0]["state"] == "running"
        gate.open()
        await wait_for(lambda: delivery_state(env, a["deliveries"][0]["id"]) == "done")
        assert delivery_state(env, b["deliveries"][0]["id"]) == "running"  # 아직 보내지 않았으니 앞 답이 대신 닫지 않는다
        started.set()
        await env.idle()
        assert fake.calls_of("steer") == []
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["A", "B"]  # B는 자기 턴으로 돌았다
        assert delivery_state(env, b["deliveries"][0]["id"]) == "done"
        assert len(await agent_replies(env, tid)) == 2


# -- 중단 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_interrupt_only_the_named_agent_keeps_streamed_text_and_cancels_the_reply(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        mira_gate, atlas_gate = Gate(), Gate()
        fake.script("mira", Delta("쓰던 말"), ToolStart("t1", "web_search", "검색"), Wait(mira_gate), Delta("안 쓰임"), Complete())
        fake.script("atlas", Delta("아틀라스"), Wait(atlas_gate), Complete())
        sent = await ok_message(env, tid, text="둘 다", to=["mira", "atlas"])
        dlv = {d["recipient_profile"]: d["id"] for d in sent["deliveries"]}
        await wait_running(env, dlv["mira"])
        await wait_running(env, dlv["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities") == 1)
        async with env.stream() as stream:
            result = await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
            assert result == {"interrupted": [dlv["mira"]]}
            assert [c["profile"] for c in fake.calls_of("interrupt")] == ["mira"]  # 그 직원 세션에만
            assert delivery_state(env, dlv["mira"]) == "failed" and delivery_state(env, dlv["atlas"]) == "running"
            await stream.read_until(lambda t: "event: message.completed" in t)
            events = stream.text
        mira_row = env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (dlv["mira"],))
        assert mira_row["error_code"] == "interrupted"
        replies = {r["author_profile"]: r for r in await agent_replies(env, tid)}
        assert replies["mira"]["state"] == "cancelled" and replies["mira"]["text"] == "쓰던 말"  # 보낸 만큼의 text 유지
        assert replies["mira"]["error"]["code"] == "interrupted"
        assert [(a["name"], a["state"]) for a in replies["mira"]["activities"]] == [("web_search", "failed")]  # 열린 활동은 닫힌다
        assert replies["atlas"]["state"] == "streaming"
        # 중단한 답은 message.completed로 끝났고, 활동 닫힘이 그보다 먼저다
        assert events.index("event: message.activity") < events.index("event: message.completed")
        atlas_gate.open()
        await env.idle()
        assert delivery_state(env, dlv["atlas"]) == "done"
        assert delivery_state(env, dlv["mira"]) == "failed"  # 나중에 Hermes가 턴을 끝내도 바뀌지 않는다


@async_test
async def test_interrupt_without_profiles_hits_every_running_delivery_and_leaves_queued_ones_to_start(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Delta("A 쓰는 중"), Wait(Gate()), Complete())
        fake.script("atlas", Wait(Gate()), Complete())
        fake.script("mira", Delta("B 답"), Complete())  # 대기하던 두 번째 전달의 턴
        a = await ok_message(env, tid, text="A", to=["mira", "atlas"])
        dlv = {d["recipient_profile"]: d["id"] for d in a["deliveries"]}
        await wait_running(env, dlv["mira"])
        await wait_running(env, dlv["atlas"])
        queued = await ok_message(env, tid, text="B", to=["mira"])  # mira 뒤에 줄 선 전달
        await settle(env)
        assert delivery_state(env, queued["deliveries"][0]["id"]) == "queued"
        result = await env.ok(await env.request("POST", f"/topics/{tid}/interrupt"))  # 본문 없음
        assert sorted(result["interrupted"]) == sorted(dlv.values())  # queued는 대상이 아니다
        await env.idle()
        assert delivery_state(env, queued["deliveries"][0]["id"]) == "done"  # 대기하던 전달은 이어서 시작해 끝났다
        assert env.runtime.store.scalar("SELECT error_code FROM deliveries WHERE id = ?", (dlv["mira"],)) == "interrupted"
        replies = await agent_replies(env, tid)
        by_delivery = {r["delivery_id"]: r for r in replies}
        assert by_delivery[queued["deliveries"][0]["id"]]["text"] == "B 답"
        assert by_delivery[dlv["mira"]]["state"] == "cancelled" and by_delivery[dlv["atlas"]]["state"] == "cancelled"


async def _interrupt_race(env, fake: FakeHermes) -> tuple[str, str, str, dict]:
    """중단 경합 시험 준비(REQ-HV11-11): mira의 진행 중 전달 A, 아직 Hermes에 보내지 않은 끼워 넣기 B(늦게 시작하도록 붙잡음),
    A 뒤에 줄 선 전달 C를 만들고 중단 요청을 보낸다. 대기는 모두 상태 조건으로 한다(고정 대기 없음)."""
    _, tid = await new_topic(env)
    fake.script("mira", Delta("A 쓰는 중"), Wait(Gate()), Complete())
    fake.script("mira", Delta("C 답"), Complete())
    a = (await ok_message(env, tid, text="A", to=["mira"]))["deliveries"][0]["id"]
    await wait_running(env, a)
    engine = env.runtime.engine
    original = engine._run_steer
    release = asyncio.Event()

    async def delayed(delivery_id: str) -> None:  # 끼워 넣기 작업이 중단 뒤에야 돈다(보내지 않은 steer)
        await release.wait()
        await original(delivery_id)

    engine._run_steer = delayed  # type: ignore[method-assign]
    b = (await ok_message(env, tid, text="B", to=["mira"], mode="steer"))["deliveries"][0]["id"]
    c = (await ok_message(env, tid, text="C", to=["mira"]))["deliveries"][0]["id"]
    await wait_for(lambda: b in engine._steer_pending and delivery_state(env, c) == "queued")
    result = await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
    return a, b, c, {"result": result, "release": release, "tid": tid}


async def _assert_interrupt_outcome(env, fake: FakeHermes, a: str, b: str, c: str, ctx: dict) -> None:
    assert ctx["result"] == {"interrupted": [a, b]}  # 진행 중이던 A와 그 끼워 넣기 B 모두
    assert delivery_state(env, a) == "failed" and delivery_state(env, b) == "failed"
    assert env.runtime.store.scalar("SELECT error_code FROM deliveries WHERE id = ?", (b,)) == "interrupted"
    ctx["release"].set()
    await env.idle()
    assert delivery_state(env, b) == "failed"  # 닫힌 steer는 새 전달로 다시 돌지 않는다
    assert fake.calls_of("steer") == []
    assert [t["delivery_id"] for t in fake.calls_of("run_turn")] == [a, c]
    assert delivery_state(env, c) == "done"  # 줄 서 있던 전달은 이어서 정상 시작해 끝났다
    replies = {r["delivery_id"]: r for r in await agent_replies(env, ctx["tid"])}
    assert replies[a]["state"] == "cancelled" and replies[a]["error"]["code"] == "interrupted"
    assert replies[c]["text"] == "C 답"


@async_test
async def test_interrupt_race_response_first_reports_and_closes_pending_steers(hermes_home):
    """순서 1: Hermes 중단 응답을 먼저 처리하고, 스트림의 `completed(interrupted)`는 그 뒤에 온다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        fake.hold_interrupted = Gate()  # 중단된 턴이 완료 이벤트를 내지 못하게 붙잡는다
        a, b, c, ctx = await _interrupt_race(env, fake)
        assert len(fake.calls_of("run_turn")) == 1  # 응답 시점에 완료 이벤트는 아직 오지 않았다
        fake.hold_interrupted.open()
        await _assert_interrupt_outcome(env, fake, a, b, c, ctx)


@async_test
async def test_interrupt_race_completed_event_first_still_reports_and_closes_pending_steers(hermes_home):
    """순서 2: Hermes 중단 호출이 돌아오기 전에 스트림의 `completed(interrupted)`가 먼저 처리된다(이전 코드는 응답에서 빠뜨리고
    보내지 않은 steer를 새 전달로 다시 돌렸다)."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        fake.interrupt_waits_for_turn_end = True  # 중단 호출은 그 턴의 스트림이 닫힌 뒤에야 돌아온다
        a, b, c, ctx = await _interrupt_race(env, fake)
        await _assert_interrupt_outcome(env, fake, a, b, c, ctx)


@async_test
async def test_failed_interrupt_leaves_the_delivery_running_and_the_queued_one_starts_after_it(hermes_home):
    """중단 호출 실패(503): 전달은 진행 중으로 남고 중단 표시도 남지 않는다. 그 턴이 스스로 끝나면 대기하던 전달이 정상 시작한다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Delta("A"), Wait(gate), Complete())
        fake.script("mira", Delta("B 답"), Complete())
        a = (await ok_message(env, tid, text="A", to=["mira"]))["deliveries"][0]["id"]
        await wait_running(env, a)
        b = (await ok_message(env, tid, text="B", to=["mira"]))["deliveries"][0]["id"]
        await wait_for(lambda: delivery_state(env, b) == "queued")
        fake.interrupt_error = HermesUnavailable("끊김")
        response = await env.post(f"/topics/{tid}/interrupt", {})
        assert response.status_code == 503 and response.json()["error"]["code"] == "hermes_unavailable"
        assert delivery_state(env, a) == "running" and delivery_state(env, b) == "queued"
        assert env.runtime.engine._interrupting == set()
        gate.open()
        await env.idle()
        assert delivery_state(env, a) == "done" and delivery_state(env, b) == "done"
        replies = {r["delivery_id"]: r for r in await agent_replies(env, tid)}
        assert replies[b]["text"] == "B 답"


@async_test
async def test_interrupt_with_nothing_running_is_empty_not_an_error(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        for body in ({}, {"profiles": None}, {"profiles": []}, {"profiles": ["nobody"]}):
            assert await env.ok(await env.post(f"/topics/{tid}/interrupt", body)) == {"interrupted": []}
        assert await env.ok(await env.request("POST", f"/topics/{tid}/interrupt")) == {"interrupted": []}
        assert env.fake.calls_of("interrupt") == []


@async_test
async def test_interrupt_errors_missing_topic_and_bad_profiles(hermes_home):
    async with make_env(hermes_home) as env:
        missing = await env.post("/topics/topic_missing/interrupt", {})
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "topic_not_found"
        _, tid = await new_topic(env)
        for bad in ({"profiles": "mira"}, {"profiles": [1]}, {"profiles": {"a": 1}}, {"other": 1}):
            response = await env.post(f"/topics/{tid}/interrupt", bad)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", bad
        notobject = await env.post(f"/topics/{tid}/interrupt", [1])
        assert notobject.status_code == 400


@async_test
async def test_interrupt_when_hermes_is_unreachable_reports_503_and_leaves_the_delivery_running(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        sent = await ok_message(env, tid, text="A", to=["mira"])
        dlv = sent["deliveries"][0]["id"]
        await wait_running(env, dlv)
        fake.interrupt_error = HermesUnavailable("끊김")
        response = await env.post(f"/topics/{tid}/interrupt", {})
        assert response.status_code == 503 and response.json()["error"]["code"] == "hermes_unavailable"
        assert delivery_state(env, dlv) == "running"
        fake.interrupt_error = None
        assert await env.ok(await env.post(f"/topics/{tid}/interrupt", {})) == {"interrupted": [dlv]}
        assert await env.ok(await env.post(f"/topics/{tid}/interrupt", {})) == {"interrupted": []}  # 두 번째는 대상 없음
        await env.idle()


@async_test
async def test_interrupt_also_closes_steered_deliveries_and_pending_requests(hermes_home):
    from fake_hermes import Approval

    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Delta("쓰는 중"), Approval(request_id="req_i"), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        b = await ok_message(env, tid, text="B", to=["mira"], mode="steer")
        await wait_for(lambda: fake.calls_of("steer") != [])
        result = await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
        assert result["interrupted"] == [a["deliveries"][0]["id"], b["deliveries"][0]["id"]]
        await env.idle()
        assert delivery_state(env, a["deliveries"][0]["id"]) == "failed" and delivery_state(env, b["deliveries"][0]["id"]) == "failed"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 0  # 대기 항목도 닫혔다
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DEPARTED"
        assert await messages(env, tid)


@async_test
async def test_interrupt_closes_a_steered_delivery_that_was_not_sent_yet_and_never_reruns_it(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Delta("쓰는 중"), Wait(Gate()), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        engine = env.runtime.engine
        original = engine._run_steer
        release = asyncio.Event()

        async def delayed(delivery_id: str) -> None:  # 끼워 넣기 작업이 늦게 시작한다
            await release.wait()
            await original(delivery_id)

        engine._run_steer = delayed  # type: ignore[method-assign]
        b = await ok_message(env, tid, text="B", to=["mira"], mode="steer")
        result = await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        assert result["interrupted"] == [a["deliveries"][0]["id"], b["deliveries"][0]["id"]]
        release.set()
        await env.idle()
        assert delivery_state(env, b["deliveries"][0]["id"]) == "failed"  # 중단되었으니 다시 시작하지 않는다
        assert fake.calls_of("steer") == [] and len(fake.calls_of("run_turn")) == 1
