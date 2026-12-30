"""이벤트(계약 11절): `<epoch>-<seq>` id, `since`(그 id 뒤의 이벤트만), 보관·재생(`message.delta`는 재생 안 함), SSE 형식, 발생 순서,
상태 이벤트(`agent.status`·`topic.updated`)와 요약(`takeoff`).

보호하는 계약: 11.1 SSE 형식과 id·since, 11.3 data 구조, 11.4 발생 순서 규칙, 6절 요약, 12절 `cursor_expired`·`invalid_cursor`."""

from __future__ import annotations

import asyncio
import json

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Gate, Usage, Wait
from harness import TestClock, async_test, make_env, new_topic, parse_sse, send, wait_for
from hejo_app.errors import ApiError
from hejo_app.events import EVENT_TYPES, EventBus, encode_data, format_sse_event
from hejo_app.store import Store


@async_test
async def test_context_percent_tracks_partial_usage_events(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        for usage, expected in ((Usage(10, 100), 10), (Usage(75, None), 75), (Usage(0, None), 0)):
            fake.script("mira", usage, Complete("답"))
            await send(env, tid, "요청", ["mira"])
            await env.idle()
            context = await env.ok(await env.get(f"/topics/{tid}/agents/mira/context"))
            assert (context["used"], context["limit"], context["percent"]) == (usage.used, 100, expected)


# -- SSE 형식 ---------------------------------------------------------------------------------------------------
def test_sse_event_block_format_and_multiline_data():
    block = format_sse_event("a1b2-7", "message.created", '{"a":1}')
    assert block == 'id: a1b2-7\nevent: message.created\ndata: {"a":1}\n\n'
    multi = format_sse_event("a1b2-8", "x", '{\n  "a": 1\n}')  # JSON이 여러 줄이면 줄마다 data:를 반복한다
    assert multi == 'id: a1b2-8\nevent: x\ndata: {\ndata:   "a": 1\ndata: }\n\n'
    (event,), _, _ = parse_sse(multi)
    assert event.data == {"a": 1}  # 받는 쪽은 \n으로 이어 붙인다
    # 실제 방출은 한 줄 JSON이고 한글은 이스케이프하지 않는다
    assert encode_data({"text": "한글\n줄바꿈"}) == '{"text":"한글\\n줄바꿈"}'


@async_test
async def test_stream_headers_retry_first_and_keepalive_comments(hermes_home):
    async with make_env(hermes_home, keepalive_seconds=0.05) as env:
        async with env.stream() as stream:
            assert stream.status == 200
            assert stream.response_headers["content-type"].startswith("text/event-stream")
            assert stream.response_headers["cache-control"] == "no-cache"
            await stream.read_until(lambda t: t.count(": keepalive") >= 2)
            assert stream.text.startswith("retry: 3000\n\n")  # 연결 첫머리에 한 번
            assert stream.text.count("retry:") == 1


# -- id·since·보관 -----------------------------------------------------------------------------------------------
@async_test
async def test_ids_are_epoch_dash_seq_and_since_replays_only_later_events(hermes_home):
    async with make_env(hermes_home) as env:
        epoch = (await env.ok(await env.get("/health")))["db_epoch"]
        pid, tid = await new_topic(env, ("mira",), lead="mira")
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        async with env.stream(since=f"{epoch}-0") as everything:
            all_events = await everything.events(1)
            await everything.read_until(lambda t: '"takeoff":true' in t)
            all_events = parse_sse(everything.text)[0]
        assert [e.id for e in all_events] == [f"{epoch}-{e.seq}" for e in all_events]
        assert all_events[0].event == "topic.updated"  # 주제 생성(created)
        seqs = [e.seq for e in all_events]
        assert seqs == sorted(set(seqs))
        cut = all_events[2]
        async with env.stream(since=cut.id) as later:
            await later.read_until(lambda t: '"takeoff":true' in t)
            got = parse_sse(later.text)[0]
        assert [e.id for e in got] == [e.id for e in all_events if e.seq > cut.seq]  # 그 id 자체는 다시 보내지 않는다
        # Last-Event-ID 헤더도 같은 뜻이고, 둘 다 있으면 since가 이긴다
        from harness import SseStream

        async with SseStream(env.app, "/api/plugins/hejo_app/events", {}, {"Last-Event-ID": cut.id}) as by_header:
            await by_header.read_until(lambda t: '"takeoff":true' in t)
            assert [e.id for e in parse_sse(by_header.text)[0]] == [e.id for e in got]
        async with SseStream(env.app, "/api/plugins/hejo_app/events", {"since": all_events[-2].id}, {"Last-Event-ID": cut.id}) as both:
            await both.read_until(lambda t: '"takeoff":true' in t)
            assert [e.id for e in parse_sse(both.text)[0]] == [all_events[-1].id]
        # since가 없으면 연결한 시점 이후의 실시간 이벤트만
        async with env.stream() as live:
            await send(env, tid, "둘", ["mira"])
            await live.read_until(lambda t: '"takeoff":true' in t)
            assert all(e.seq > all_events[-1].seq for e in parse_sse(live.text)[0])
        await env.idle()


@async_test
async def test_message_delta_consumes_a_number_but_is_neither_retained_nor_replayed(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("가"), Delta("나"), Delta("다"), Complete())
        await send(env, tid, "해줘", ["mira"])
        await env.idle()
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM events WHERE type = 'message.delta'") == 0
        epoch = store.epoch
        async with env.stream(since=f"{epoch}-0") as replay:
            await replay.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(replay.text)[0]
        assert not [e for e in events if e.event == "message.delta"]
        completed = next(e for e in events if e.event == "message.completed")
        assert completed.data["message"]["text"] == "가나다"  # delta가 빠져도 completed가 전체 본문을 담는다
        seqs = [e.seq for e in events]
        assert any(b - a > 1 for a, b in zip(seqs, seqs[1:]))  # delta가 번호를 써서 번호가 끊겨 보인다


@async_test
async def test_since_errors_expired_invalid_future_and_retention_boundary(hermes_home):
    async with make_env(hermes_home, retention=3) as env:
        epoch = (await env.ok(await env.get("/health")))["db_epoch"]
        pid = (await env.ok(await env.post("/projects", {"name": "p", "members": ["mira"]}), 201))["id"]
        for i in range(6):  # 주제 생성마다 topic.updated 한 번 → 6개 방출, 최근 3개만 보관
            await env.ok(await env.post(f"/projects/{pid}/topics", {"title": str(i)}), 201)
        store = env.runtime.store
        retained = [r["seq"] for r in store.all("SELECT seq FROM events ORDER BY seq")]
        assert retained == [4, 5, 6]
        for since, status, code, reason in [
            (f"{epoch}-2", 410, "cursor_expired", "retention"),   # 하한(가장 오래 남은 seq − 1 = 3)보다 작다
            ("deadbeef-4", 410, "cursor_expired", "epoch"),
            ("oops", 400, "invalid_cursor", None), ("", 400, "invalid_cursor", None), (f"{epoch}-x", 400, "invalid_cursor", None),
            (f"{epoch}-7", 400, "invalid_cursor", None),            # 아직 발행되지 않은 미래의 id
        ]:
            async with env.stream(since=since) as stream:
                body = json.loads(await stream.read_all())
                assert (stream.status, body["error"]["code"]) == (status, code), since
                if reason:
                    assert body["error"]["details"] == {"reason": reason}
        for since, expected in [(f"{epoch}-3", [4, 5, 6]), (f"{epoch}-5", [6]), (f"{epoch}-6", [])]:  # 하한 경계는 유효
            async with env.stream(since=since) as stream:
                assert stream.status == 200
                if expected:
                    got = await stream.events(len(expected))
                    assert [e.seq for e in got] == expected


@async_test
async def test_retry_write_does_not_reorder_live_delta_and_completion(hermes_home):
    async with make_env(hermes_home) as env:
        bus = env.runtime.bus
        bus.emit("message.created", {})
        stream = bus.stream(0)
        try:
            assert (await anext(stream)).startswith("retry:")
            bus.emit("message.delta", {})
            bus.emit("message.completed", {})
            blocks = [await anext(stream) for _ in range(3)]
            assert [e.seq for e in parse_sse("".join(blocks))[0]] == [1, 2, 3]
        finally:
            await stream.aclose()
        assert bus.subscriber_count == 0


@pytest.mark.parametrize("suffix", ["0\n", "9" * 5000], ids=["newline", "oversized"])
@async_test
async def test_invalid_since_is_rejected_before_streaming(hermes_home, suffix):
    async with make_env(hermes_home) as env:
        epoch = env.runtime.store.epoch
        with pytest.raises(ApiError) as error:
            env.runtime.bus.parse_since(f"{epoch}-{suffix}")
        assert (error.value.status, error.value.code) == (400, "invalid_cursor")


@async_test
async def test_live_events_after_replay_have_no_gap_and_no_duplicate(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        epoch = (await env.ok(await env.get("/health")))["db_epoch"]
        _, tid = await new_topic(env, ("mira",))
        gate = Gate()
        fake.script("mira", Delta("전"), Wait(gate), Delta("후"), Complete())
        await send(env, tid, "해줘", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_profile='mira'") == "전")
        async with env.stream(since=f"{epoch}-0") as stream:
            await stream.events(1)
            gate.open()  # 재생이 끝난 뒤 들어오는 실시간 이벤트
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(stream.text)[0]
        seqs = [e.seq for e in events]
        assert len(seqs) == len(set(seqs)) and seqs == sorted(seqs)
        assert "후" in [e.data["text"] for e in events if e.event == "message.delta"]


@async_test
async def test_subscribers_are_released_on_disconnect(hermes_home):
    async with make_env(hermes_home) as env:
        stream = env.stream()
        await stream.start()
        await stream.read_until(lambda t: "retry:" in t)
        assert env.runtime.bus.subscriber_count == 1
        await stream.close()
        await wait_for(lambda: env.runtime.bus.subscriber_count == 0)


def test_event_bus_rejects_unknown_types_and_keeps_ten_types(tmp_path):
    store = Store(tmp_path / "e.db", TestClock())
    bus = EventBus(store)
    with pytest.raises(ValueError):
        bus.emit("message.deleted", {})
    assert len(EVENT_TYPES) == 11 and len(set(EVENT_TYPES)) == 11 and EVENT_TYPES[9:] == ("message.activity", "topic_groups.updated")


# -- 발생 순서(11.4) ----------------------------------------------------------------------------------------------
@async_test
async def test_single_delivery_event_order_follows_contract_11_4(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("가"), Delta("나"), Complete())
        async with env.stream() as stream:
            await send(env, tid, "해줘", ["mira"])
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(stream.text)[0]
        names = [e.event for e in events]
        assert names == ["message.created", "topic.updated", "message.created", "agent.status", "message.delta", "message.delta",
                         "message.completed", "agent.status", "topic.updated"]
        user_created, to_boarding, reply_created, boarding, *_ = events
        assert user_created.data["message"]["author_kind"] == "user" and len(user_created.data["deliveries"]) == 1
        assert to_boarding.data["topic"]["status"] == "BOARDING" and to_boarding.data["previous_status"] == "DEPARTED"
        assert (to_boarding.data["reason"], to_boarding.data["takeoff"]) == ("status", False)
        assert reply_created.data["message"]["state"] == "streaming" and reply_created.data["message"]["text"] == "" and reply_created.data["deliveries"] == []
        assert (boarding.data["status"], boarding.data["previous"]) == ("BOARDING", "STANDBY")
        assert [e.data["index"] for e in events if e.event == "message.delta"] == [0, 1]
        completed, standby, departed = events[-3:]
        assert completed.data["message"]["text"] == "가나" and completed.data["delivery"]["state"] == "done"
        assert (standby.data["status"], standby.data["previous"]) == ("STANDBY", "BOARDING")  # agent.status가 topic.updated보다 먼저
        assert departed.data["topic"]["status"] == "DEPARTED" and departed.data["previous_status"] == "BOARDING"
        assert (departed.data["reason"], departed.data["takeoff"]) == ("status", True)


@async_test
async def test_failure_still_ends_with_message_completed_failed_and_delayed_status(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.unavailable = True
        async with env.stream() as stream:
            await send(env, tid, "안 닿아", ["mira"])
            await env.idle()
            await stream.read_until(lambda t: "DELAYED" in t and t.count("event: topic.updated") >= 2)
            events = parse_sse(stream.text)[0]
        completed = next(e for e in events if e.event == "message.completed")
        assert completed.data["message"]["state"] == "failed" and completed.data["delivery"]["error"]["code"] == "hermes_unavailable"
        assert [e.data["status"] for e in events if e.event == "agent.status"] == ["BOARDING", "DELAYED"]
        last = [e for e in events if e.event == "topic.updated"][-1].data
        assert (last["topic"]["status"], last["takeoff"]) == ("DELAYED", False)


@async_test
async def test_topic_created_archived_and_responder_reasons_and_no_event_without_change(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid = (await env.ok(await env.post("/projects", {"name": "p", "members": ["mira"]}), 201))["id"]
        async with env.stream() as stream:
            tid = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "새 주제"}), 201))["id"]
            await env.ok(await env.post(f"/topics/{tid}/archive"))
            await env.ok(await env.post(f"/topics/{tid}/archive"))  # 멱등: 두 번째는 이벤트 없음
            second = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "둘째"}), 201))["id"]
            await stream.read_until(lambda t: t.count("event: topic.updated") >= 3)
            await asyncio.sleep(0.05)
            events = parse_sse(stream.text)[0]
        updates = [e.data for e in events if e.event == "topic.updated"]
        assert [(u["reason"], u["previous_status"], u["takeoff"]) for u in updates] == [("created", None, False), ("archived", "DEPARTED", False), ("created", None, False)]
        assert updates[0]["topic"]["status"] == "DEPARTED" and updates[1]["topic"]["archived"] is True
        assert second != tid


# -- 요약(오늘 DEPARTED 전환 수) ------------------------------------------------------------------------------------
@async_test
async def test_summary_counts_takeoffs_not_new_topics_by_local_date(hermes_home):
    fake = FakeHermes.with_team()
    clock = TestClock("2026-01-01T23:30:00+00:00")
    async with make_env(hermes_home, fake=fake, clock=clock) as env:
        _, tid = await new_topic(env, ("mira",))
        assert await env.ok(await env.get("/summary")) == {"date": "2026-01-01", "utc_offset_minutes": 0, "departed_today": 0}  # 새 주제는 이륙이 아니다
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        await send(env, tid, "둘", ["mira"])  # 같은 주제가 여러 번 이륙하면 그만큼 센다
        await env.idle()
        assert (await env.ok(await env.get("/summary")))["departed_today"] == 2
        kst = await env.ok(await env.get("/summary", utc_offset_minutes=540))  # UTC 23:30은 UTC+9로 다음 날
        assert (kst["date"], kst["departed_today"]) == ("2026-01-02", 2)
        clock.advance(3600)  # 날짜가 바뀐 뒤
        assert (await env.ok(await env.get("/summary")))["departed_today"] == 0
        assert (await env.ok(await env.get("/summary", utc_offset_minutes=-840)))["date"] == "2026-01-01"
        for bad in ("841", "-841", "x", "1.5", ""):
            resp = await env.get("/summary", utc_offset_minutes=bad)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_request"), bad
        assert (await env.ok(await env.get("/summary", utc_offset_minutes=840)))["utc_offset_minutes"] == 840
