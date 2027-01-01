"""6단계 전송(SPEC 1·3절): `client_message_id` 24시간 멱등, `attachments` 검증·연결, `mode` queue/steer, 중단.

보호하는 계약: 6절 전송(멱등·첨부·mode)·중단, 11.4절 순서, 12절 오류 코드(`attachment_not_found`·`too_many_attachments`·`invalid_request`)."""

from __future__ import annotations

import asyncio
import threading

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, ToolStart, Wait
from harness import TestClock, async_test, make_env, messages, new_topic, run_counts, settle, wait_for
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
        assert [c["text"] for c in fake.calls_of("run_turn")] == ["A", "B\n\nC"]  # 보낸 순서대로
        assert fake.max_active_by_session[next(iter(fake.max_active_by_session))] == 1
        replies = await agent_replies(env, tid)
        assert [r["delivery_id"] for r in replies] == [x["deliveries"][0]["id"] for x in (a, c)]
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
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE id=?", (reply_id,)) == "앞 ")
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
        front, reply = await agent_replies(env, tid)
        assert front["text"] == "앞 " and front["reply_part"]
        assert front["seq"] < b["message"]["seq"] < reply["seq"]
        assert reply["id"] == reply_id and reply["text"] == "뒤" and reply["state"] == "completed"
        completed = [e for e in stored_events(env, "message.completed") if e["data"]["message"]["state"] == "completed"]
        assert [e["data"]["delivery"]["id"] for e in completed] == [a_dlv, b_dlv["id"]]
        assert {e["data"]["message"]["id"] for e in completed} == {reply_id}
        created_agent = [e for e in stored_events(env, "message.created") if e["data"]["message"]["author_kind"] == "agent"]
        assert len(created_agent) == 2  # 앞글 사본과 진행 중인 답
        replacement = next(e for e in stored_events(env, "message.completed")
                           if e["data"]["message"]["state"] == "streaming" and e["data"]["message"]["seq"] == reply["seq"])
        assert created_agent[-1]["data"]["message"]["id"] == front["id"]
        assert created_agent[-1]["seq"] < replacement["seq"]
        assert events.count("event: message.completed") >= 2


@async_test
async def test_message_page_contains_each_delta_before_publication(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seen = []
        emit = env.runtime.bus.emit

        def observe(kind, data, **kwargs):
            if kind == "message.delta":
                rows = env.runtime.service.list_messages(topic, {})["items"]
                row = next(item for item in rows if item["id"] == data["message_id"])
                seen.append((data["index"], data["text"], row["text"]))
            return emit(kind, data, **kwargs)

        monkeypatch.setattr(env.runtime.bus, "emit", observe)
        env.fake.script("mira", Delta("가"), Delta("나"), Complete())
        await ok_message(env, topic, text="확인", to=["mira"])
        await env.idle()
        assert seen == [(0, "가", "가"), (1, "나", "가나")]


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


@pytest.mark.parametrize("case", ["none", "close", "profile", "workspace", "all", "system", "primary"])
@async_test
async def test_group_keeps_latest_available_user_device(hermes_home, case):
    import secrets

    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, _, gate = await streaming(env, topic, "먼저", "mira")
        finish = Gate()
        env.fake.script("mira", Wait(finish), Complete())
        broker = env.runtime.engine.devices
        first, last, own = (secrets.token_hex(32) for _ in range(3))
        ids = []
        try:
            for text, channel in [("첫째", first), ("둘째", last), ("셋째", own if case == "primary" else None)]:
                if text == "둘째" and case == "system":
                    env.runtime.service.send_message(topic, dict(text=text, to=["mira"]), written_by="system",
                                                     device_channel=channel, device_workspace="desktop")
                    continue
                options = dict(device_channel=channel, device_workspace="desktop", device_version=2) if channel else {}
                sent = await ok_message(env, topic, text=text, to=["mira"], mode="queue", **options)
                ids.append(sent["deliveries"][0]["id"])
            if case in ("close", "all"):
                broker.exchange(dict(action="close", channel=last))
            if case == "all":
                broker.exchange(dict(action="close", channel=first))
            if case in ("profile", "workspace"):
                broker.exchange(dict(action="poll", channel=last, profiles=[] if case == "profile" else ["mira"],
                                     workspace="desktop" if case == "profile" else "isolated"))
            gate.open()
            await wait_running(env, ids[-1])
            await wait_for(lambda: len(env.fake.calls_of("run_turn")) == 2)
            expected = "첫째\n\n셋째" if case == "system" else "첫째\n\n둘째\n\n셋째"
            assert env.fake.calls_of("run_turn")[-1]["text"] == expected
            assert all(key not in broker._bindings for key in ids[:-1])
            if case == "all":
                assert ids[-1] not in broker._bindings
            else:
                binding = broker._bindings[ids[-1]]
                assert binding.channel == {"none": last, "primary": own}.get(case, first)
                assert (binding.topic, binding.profile, binding.workspace) == (topic, "mira", "desktop")
        finally:
            gate.open()
            finish.open()
        await env.idle()
        assert not broker._bindings


@async_test
async def test_refused_steer_is_sent_once_after_the_running_reply(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        a, reply, gate = await streaming(env, tid, "A", "mira")
        fake.script("mira", Delta("B 답"), Complete())
        fake.steer_error = HermesError("거부됨")
        b = (await ok_message(env, tid, text="B", to=["mira"], mode="steer"))["deliveries"][0]["id"]
        await wait_for(lambda: delivery_state(env, b) == "queued")
        assert delivery_state(env, a) == "running"  # 진행 중인 답은 그대로
        gate.open()
        await env.idle()
        assert delivery_state(env, a) == delivery_state(env, b) == "done"
        assert [(r["id"] == reply, r["delivery_id"], r["text"]) for r in await agent_replies(env, tid)] == [
            (True, a, "mira 답"), (False, b, "B 답")]
        assert run_counts(env) == [1, 1]


@async_test
async def test_steer_with_a_lost_connection_fails_in_its_own_reply_and_can_be_tried_again(hermes_home):
    """전해졌는지 알 수 없는 끼워 넣기는 저절로 다시 보내지 않는다. 진행 중인 답은 그대로 이어진다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        a, reply, gate = await streaming(env, tid, "A", "mira")
        fake.steer_error = HermesUnavailable("끊김")
        b = (await ok_message(env, tid, text="B", to=["mira"], mode="steer"))["deliveries"][0]["id"]
        await wait_for(lambda: delivery_state(env, b) == "failed")
        assert delivery_state(env, a) == "running"
        replies = {r["delivery_id"]: r for r in await agent_replies(env, tid)}
        assert replies[a]["id"] == reply and replies[a]["state"] == "streaming"
        assert replies[b]["state"] == "failed"
        assert (replies[b]["error"]["code"], replies[b]["error"]["message"]) == (
            "hermes_unavailable", "연결이 끊겨 전해졌는지 확인하지 못했어요. 다시 시도해 주세요.")
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "BOARDING"  # 진행 중인 답이 있다
        gate.open()
        await env.idle()
        assert delivery_state(env, a) == "done" and run_counts(env) == [1]
        again = await retry(env, b)
        await env.idle()
        assert delivery_state(env, again["id"]) == "done" and run_counts(env) == [1, 1]


async def retry(env, delivery_id: str) -> dict:
    """다시 시도를 누른다. 돌려받은 전달."""
    (delivery,) = (await env.ok(await env.post(f"/deliveries/{delivery_id}/retry", {}), 201))["deliveries"]
    return delivery


@async_test
async def test_retry_pressed_twice_returns_the_same_delivery_and_runs_once(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Raise(HermesError("오류")))
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        failed = (await ok_message(env, tid, text="A", to=["mira"]))["deliveries"][0]["id"]
        await env.idle()
        first = await retry(env, failed)
        assert first["id"] != failed and (await retry(env, failed))["id"] == first["id"]
        await wait_running(env, first["id"])
        assert (await retry(env, failed))["state"] == "running"
        gate.open()
        await env.idle()
        done = await retry(env, failed)  # 답이 온 뒤에 눌러도 새로 만들지 않는다
        await env.idle()
        assert (done["id"], done["state"]) == (first["id"], "done")
        assert [c["delivery_id"] for c in fake.calls_of("run_turn")] == [failed, first["id"]]


@async_test
async def test_retry_after_the_retry_failed_makes_a_new_delivery(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Raise(HermesError("오류")))
        fake.script("mira", Raise(HermesError("또 오류")))
        failed = (await ok_message(env, tid, text="A", to=["mira"]))["deliveries"][0]["id"]
        await env.idle()
        first = await retry(env, failed)
        await env.idle()
        second = await retry(env, failed)
        await env.idle()
        assert len({failed, first["id"], second["id"]}) == 3 and delivery_state(env, second["id"]) == "done"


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


# -- 끼워 넣은 글의 순서(계약 6절 `moved`) ------------------------------------------------------------------------------
async def order(env, topic_id: str) -> list[str]:
    """목록의 글 순서. 사용자 글은 본문, 직원 답은 `@직원`이다. 목록은 언제나 `seq` 오름차순이고 번호가 겹치지 않는다."""
    items = await messages(env, topic_id)
    seqs = [m["seq"] for m in items]
    assert seqs == sorted(set(seqs))
    return [m["text"] if m["author_kind"] == "user" else f"@{m['author_profile']}" for m in items]


async def streaming(env, topic_id: str, text: str, profile: str) -> tuple[str, str, Gate]:
    """`profile`이 답하는 중인 글을 보낸다. (전달 id, 답 메시지 id, 답을 끝낼 문)."""
    gate = Gate()
    env.fake.script(profile, Wait(gate), Delta(f"{profile} 답"), Complete())
    dlv = (await ok_message(env, topic_id, text=text, to=[profile]))["deliveries"][0]["id"]
    await wait_running(env, dlv)
    return dlv, env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (dlv,)), gate


def seq_of(env, message_id: str) -> int:
    return env.runtime.store.scalar("SELECT seq FROM messages WHERE id = ?", (message_id,))


def created_event(env, message_id: str) -> dict:
    (event,) = [e["data"] for e in stored_events(env, "message.created") if e["data"]["message"]["id"] == message_id]
    return event


@async_test
async def test_steered_messages_sit_above_the_running_reply_and_moved_matches_everywhere(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        before = seq_of(env, reply)
        for text in ("둘째", "셋째"):
            sent = await ok_message(env, tid, text=text, to=["mira"], mode="steer")
            assert "moved" not in sent
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        gate.open()
        await env.idle()
        assert await order(env, tid) == ["첫째", "둘째", "셋째", "@mira"]
        assert seq_of(env, reply) > before
        completed = [e["data"]["message"] for e in stored_events(env, "message.completed") if e["data"]["message"]["state"] == "completed"]
        assert [(m["id"], m["seq"]) for m in completed] == [(reply, seq_of(env, reply))] * 3


@async_test
async def test_steer_moves_only_the_joined_replies_and_keeps_their_order(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira", "atlas", "nova"))
        gates, replies = [], {}
        for profile in ("atlas", "mira", "nova"):
            _, replies[profile], gate = await streaming(env, tid, f"{profile}에게", profile)
            gates.append(gate)
        nova_seq = seq_of(env, replies["nova"])
        both = await ok_message(env, tid, text="둘 다", to=["mira", "atlas"], mode="steer")
        one = await ok_message(env, tid, text="atlas만", to=["atlas"], mode="steer")
        assert "moved" not in both and "moved" not in one
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        assert seq_of(env, replies["nova"]) == nova_seq
        for profile, gate in zip(replies, gates):
            gate.open()
            await wait_for(lambda: seq_of(env, replies[profile]) > one["message"]["seq"])
        await env.idle()
        assert one["message"]["seq"] < seq_of(env, replies["atlas"]) < seq_of(env, replies["mira"]) < seq_of(env, replies["nova"])
        assert seq_of(env, replies["mira"]) > both["message"]["seq"]
        assert seq_of(env, replies["atlas"]) > one["message"]["seq"]
        assert "moved" not in created_event(env, both["message"]["id"])


@async_test
async def test_steer_to_a_running_and_an_idle_agent_moves_only_the_running_reply(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        both = await ok_message(env, tid, text="둘째", to=["mira", "atlas"], mode="steer")
        assert "moved" not in both
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        await wait_for(lambda: delivery_state(env, both["deliveries"][1]["id"]) == "done")
        gate.open()
        await env.idle()
        assert await order(env, tid) == ["첫째", "둘째", "@atlas", "@mira"]


@async_test
async def test_nothing_moves_without_a_running_reply_or_in_queue_mode(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        idle = await ok_message(env, tid, text="쉬는 중 끼워 넣기", to=["mira"], mode="steer")
        await env.idle()
        dlv, reply, gate = await streaming(env, tid, "첫째", "mira")
        seq = seq_of(env, reply)
        queued = await ok_message(env, tid, text="대기", to=["mira"])
        assert seq_of(env, reply) == seq
        gate.open()
        await env.idle()
        assert await order(env, tid) == ["쉬는 중 끼워 넣기", "@mira", "첫째", "대기", "@mira", "@mira"]
        for sent in (idle, queued):
            assert "moved" not in sent and "moved" not in created_event(env, sent["message"]["id"])
        # 다시 시도 응답에도 없다
        env.runtime.store.run("UPDATE deliveries SET state = 'failed' WHERE id = ?", (dlv,))
        assert "moved" not in await env.ok(await env.post(f"/deliveries/{dlv}/retry", {}), 201)
        await env.idle()


@async_test
async def test_steer_puts_the_reply_below_a_message_already_waiting_in_the_queue(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        queued = await ok_message(env, tid, text="대기", to=["mira"])
        steered = await ok_message(env, tid, text="끼움", to=["mira"], mode="steer")
        assert "moved" not in steered
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        assert seq_of(env, queued["message"]["id"]) == queued["message"]["seq"]  # 기다리던 글은 옮기지 않는다
        gate.open()
        await env.idle()
        items = await messages(env, tid)
        assert [m["id"] for m in items[:4]] == [items[0]["id"], queued["message"]["id"], steered["message"]["id"], reply]
        assert items[4]["delivery_id"] == queued["deliveries"][0]["id"] and len(items) == 5  # 기다리던 글의 답은 그 아래


@async_test
async def test_a_moved_reply_stays_when_hermes_refuses_the_steer(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        env.fake.steer_error = HermesError("거부됨")
        b = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        await wait_for(lambda: delivery_state(env, b["deliveries"][0]["id"]) == "queued")
        gate.open()
        await env.idle()
        assert seq_of(env, reply) > b["message"]["seq"]
        assert await order(env, tid) == ["첫째", "둘째", "@mira", "@mira"]
        assert "moved" not in b and "moved" not in created_event(env, b["message"]["id"])


@pytest.mark.parametrize("how", ["interrupt", "restart"])
@async_test
async def test_a_moved_reply_stays_when_it_is_stopped_or_the_plugin_restarts(hermes_home, how):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        b = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        await wait_for(lambda: fake.calls_of("steer") != [])
        if how == "interrupt":
            await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
    async with make_env(hermes_home, fake=fake) as env:
        gate.open()
        await env.idle()
        assert "moved" not in b
        (row,) = await agent_replies(env, tid)
        assert (row["id"], row["state"]) == (reply, "cancelled" if how == "interrupt" else "completed")
        assert row["seq"] > b["message"]["seq"]
        assert {e["data"]["message"]["seq"] for e in stored_events(env, "message.completed")} == {row["seq"]}


@async_test
async def test_replayed_steer_returns_the_first_moved_and_moves_nothing_again(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "첫째", "mira")
        first = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer", client_message_id="cmid-s")
        later = await ok_message(env, tid, text="셋째", to=["mira"], mode="steer")
        await wait_for(lambda: len(env.fake.calls_of("steer")) == 2)
        before = counts(env, tid)
        assert await ok_message(env, tid, text="둘째", to=["mira"], mode="steer", client_message_id="cmid-s") == first
        assert "moved" not in first and "moved" not in later
        gate.open()
        await env.idle()
        assert counts(env, tid)[:2] == before[:2]


@async_test
async def test_moved_in_the_event_equals_the_response_even_if_the_reply_moves_again_or_ends_first(hermes_home):
    """이벤트는 응답 뒤 다른 작업에서 나간다. 그 사이 다음 글이 답을 또 옮기거나 답이 끝나도 응답과 같은 값이어야 한다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        dlv, reply, gate = await streaming(env, tid, "첫째", "mira")
        engine = env.runtime.engine
        original = engine._after_send
        release = asyncio.Event()

        async def delayed(*args) -> None:  # 이벤트를 늦게 낸다
            await release.wait()
            await original(*args)

        engine._after_send = delayed  # type: ignore[method-assign]
        b = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        c = await ok_message(env, tid, text="셋째", to=["mira"], mode="steer")
        gate.open()
        await wait_for(lambda: delivery_state(env, dlv) == "done")
        release.set()
        await env.idle()
        for sent in (b, c):
            assert "moved" not in sent and "moved" not in created_event(env, sent["message"]["id"])
        assert await order(env, tid) == ["첫째", "둘째", "셋째", "@mira", "@mira"]
        assert (await messages(env, tid))[3]["id"] == reply


@async_test
async def test_another_agents_words_are_still_attached_after_the_reply_moved_below_them(hermes_home):
    """옮긴 답의 번호가 못 본 발화보다 커져도, 그 발화는 다음 전달에 맥락으로 붙는다(계약 9.3절)."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, _reply, gate = await streaming(env, tid, "첫째", "mira")
        env.fake.script("atlas", Delta("아틀라스 발화"), Complete())
        other = await ok_message(env, tid, text="아틀라스에게", to=["atlas"])
        await wait_for(lambda: delivery_state(env, other["deliveries"][0]["id"]) == "done")
        await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        await wait_for(lambda: not env.runtime.engine._steer_pending)
        gate.open()
        await env.idle()
        assert await order(env, tid) == ["첫째", "아틀라스에게", "@atlas", "둘째", "@mira"]
        for text, seen in (("다음", True), ("그다음", False)):  # 한 번만 붙는다
            await ok_message(env, tid, text=text, to=["mira"])
            await env.idle()
            assert ("아틀라스 발화" in (env.fake.calls_of("run_turn")[-1]["context_block"] or "")) is seen


@async_test
async def test_client_message_id_is_only_on_the_senders_own_created_event(hermes_home):
    async with make_env(hermes_home) as env:
        project, tid = await new_topic(env)
        keyed = await ok_message(env, tid, text="키 있음", to=["mira"], client_message_id="cmid-e")
        await env.idle()  # 서로 다른 세 차례의 이벤트를 검사한다.
        plain = await ok_message(env, tid, text="키 없음", to=["mira"])
        started = await env.ok(await env.post(f"/projects/{project}/topics/start",
                                              {"text": "새 주제", "to": ["mira"], "client_message_id": "cmid-t"}), 201)
        await env.idle()
        assert created_event(env, keyed["message"]["id"])["client_message_id"] == "cmid-e"
        assert created_event(env, started["message"]["id"])["client_message_id"] == "cmid-t"
        assert "client_message_id" not in created_event(env, plain["message"]["id"])
        replies = [e["data"] for e in stored_events(env, "message.created") if e["data"]["message"]["author_kind"] == "agent"]
        assert len(replies) == 3 and not any({"client_message_id", "moved"} & set(data) for data in replies)
        assert not any("moved" in sent for sent in (keyed, plain, started))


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
    """Hermes가 중단을 거절하면(502) 전달은 진행 중으로 남고 중단 표시도 남지 않는다. 그 턴이 스스로 끝나면 대기하던 전달이 시작한다."""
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
        fake.interrupt_error = HermesError("거부됨")
        response = await env.post(f"/topics/{tid}/interrupt", {})
        assert response.status_code == 502 and response.json()["error"]["code"] == "hermes_error"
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
async def test_interrupt_when_hermes_is_unreachable_stops_on_the_screen_and_frees_the_session(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        dlv, _reply, _gate = await streaming(env, tid, "A", "mira")
        waiting = (await ok_message(env, tid, text="B", to=["mira"]))["deliveries"][0]["id"]
        fake.interrupt_error = HermesUnavailable("끊김")
        assert await env.ok(await env.post(f"/topics/{tid}/interrupt", {})) == {"interrupted": [dlv]}
        (reply,) = [r for r in await agent_replies(env, tid) if r["delivery_id"] == dlv]
        assert reply["state"] == "cancelled"
        assert (reply["error"]["code"], reply["error"]["message"]) == ("interrupted", "Hermes에 연결되지 않아 화면에서만 멈췄습니다.")
        await env.idle()  # 그 답의 문은 열리지 않았다: 듣던 작업이 끝나 줄 선 글이 시작한다
        assert delivery_state(env, waiting) == "done" and run_counts(env) == [1, 1]
        assert await env.ok(await env.post(f"/topics/{tid}/interrupt", {})) == {"interrupted": []}  # 두 번째는 대상 없음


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


@pytest.mark.parametrize("refused", [False, True])
@async_test
async def test_five_updates_during_long_answer(hermes_home, refused):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        _, reply, gate = await streaming(env, tid, "긴 일", "mira")
        if refused:
            fake.steer_error = HermesError("거부")
        texts = [f"추가 {i}" for i in range(5)]
        sent = [await ok_message(env, tid, text=text, to=["mira"], mode="steer") for text in texts]
        ids = [x["deliveries"][0]["id"] for x in sent]
        if not refused:
            await wait_for(lambda: len(fake.calls_of("steer")) == 5)
        if refused:
            await wait_for(lambda: all(delivery_state(env, i) == "queued" for i in ids))
        gate.open()
        await env.idle()
        replies = await agent_replies(env, tid)
        assert len(replies) == (2 if refused else 1)
        assert replies[0]["id"] == reply
        assert replies[-1]["seq"] > sent[-1]["message"]["seq"]
        assert all(delivery_state(env, i) == "done" for i in ids)
        assert all(env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id=?", (i,)) == replies[-1]["id"] for i in ids)
        if refused:
            assert fake.calls_of("run_turn")[-1]["text"] == "\n\n".join(texts)


@pytest.mark.parametrize("stop", [False, True])
@async_test
async def test_group_failure_retry(hermes_home, stop):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, _, gate = await streaming(env, tid, "첫 글", "mira")
        hold = Gate()
        env.fake.script("mira", Wait(hold), Raise(HermesError("실패")))
        ids = [(await ok_message(env, tid, text=t, to=["mira"]))["deliveries"][0]["id"] for t in ("둘", "셋")]
        gate.open()
        await wait_running(env, ids[-1])
        session = env.fake.calls_of("run_turn")[-1]["session"]
        assert env.runtime.head.mem.bound_message(ids[-1]) is None
        assert env.runtime.head.mem.secure_input_origin("mira", session, ids[-1]) == (tid, None)
        if stop:
            await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        hold.open()
        await env.idle()
        assert all(delivery_state(env, i) == "failed" for i in ids)
        for i in reversed(ids):
            await retry(env, i)
        await env.idle()
        assert [c["text"] for c in env.fake.calls_of("run_turn")] == ["첫 글", "둘\n\n셋", "둘\n\n셋"]
        assert len(await agent_replies(env, tid)) == 3


@async_test
async def test_automatic_delivery_waits_for_redirect_decision(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        first, _, gate = await streaming(env, tid, "처음", "mira")
        started, release = threading.Event(), threading.Event()

        def refused(ref, text, attachments, sending):
            sending()
            started.set()
            assert release.wait(8)
            raise HermesError("거절")

        monkeypatch.setattr(env.fake, "steer", refused)
        env.runtime.service.send_message(tid, {"text": "예약", "to": ["mira"]}, written_by="system")
        await ok_message(env, tid, text="긴급", to=["mira"], mode="steer")
        await wait_for(started.is_set)
        gate.open()
        await wait_for(lambda: delivery_state(env, first) == "done")
        await settle(env)
        release.set()
        await env.idle()
        assert [c["text"] for c in env.fake.calls_of("run_turn")] == ["처음", "긴급", "예약"]


@async_test
async def test_group_keeps_recipient_and_file_boundaries(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        _, _, gate = await streaming(env, tid, "시작", "mira")
        image = await upload(env, tid)
        for text, extra in (("개인", {}), ("공동", {"to": ["mira", "atlas"]}), ("개인 둘", {}),
                            ("사진", {"attachments": [image["id"]]}), ("끝 하나", {}), ("끝 둘", {})):
            await ok_message(env, tid, text=text, **{"to": ["mira"], **extra})
        gate.open()
        await env.idle()
        calls = [call for call in env.fake.calls_of("run_turn") if call["profile"] == "mira"]
        assert [call["text"] for call in calls] == ["시작", "개인", "공동", "개인 둘", "사진", "끝 하나\n\n끝 둘"]
        assert [call["text"] for call in calls if call["attachments"]] == ["사진"]


@pytest.mark.parametrize("mode", ["queue", "steer"])
@async_test
async def test_busy_employee_settings_stay_separate(hermes_home, mode):
    import re

    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        for i in range(2):
            _, _, gate = await streaming(env, tid, f"작업 {i}", "mira")
            await ok_message(env, tid, text="설정 확인 메일을 써 줘", to=["mira"], mode="steer")
            await wait_for(lambda: len(env.fake.calls_of("steer")) == i + 1)
            await ok_message(env, tid, text="앞", to=["mira"])
            await ok_message(env, tid, text=command if i else "이 주제 추론 높게로 바꿔 줘", to=["mira"], mode=mode)
            await ok_message(env, tid, text="뒤", to=["mira"])
            gate.open()
            await env.idle()
            replies = [r["text"] for r in await agent_replies(env, tid)]
            assert len(env.fake.calls_of("steer")) == i + 1
            assert [c["text"] for c in env.fake.calls_of("run_turn")][-2:] == ["앞", "뒤"]
            if not i:
                command = re.search(r"설정 확인 [0-9]{6}", "\n".join(replies))[0]
            else:
                assert any("저장" in text for text in replies)


@async_test
async def test_next_user_can_pass_stalled_correction_without_resend(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        first, _, gate = await streaming(env, tid, "처음", "mira")
        started, release = threading.Event(), threading.Event()
        calls = []

        def stalled(ref, text, attachments, sending):
            sending()
            calls.append(text)
            started.set()
            assert release.wait(8)

        monkeypatch.setattr(env.fake, "steer", stalled)
        env.runtime.service.send_message(tid, {"text": "예약", "to": ["mira"]}, written_by="system")
        await ok_message(env, tid, text="긴급", to=["mira"], mode="steer")
        await wait_for(started.is_set)
        gate.open()
        await wait_for(lambda: delivery_state(env, first) == "done")
        try:
            await ok_message(env, tid, text="그 다음", to=["mira"])
            await wait_for(lambda: len(env.fake.calls_of("run_turn")) >= 2, timeout=3)
        finally:
            release.set()
        await env.idle()
        assert calls == ["긴급"]
        assert [c["text"] for c in env.fake.calls_of("run_turn")] == ["처음", "그 다음", "예약"]
