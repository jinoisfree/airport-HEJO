"""AC6: 허락 요청·직원의 질문이 대기 목록·이벤트로 노출되고, 응답(`allow_once`·`allow_always_topic`·`deny`)이 Hermes로 전달된다.
이미 응답된 요청에 다시 응답하면 충돌 오류, `allow_always_topic`은 같은 주제의 같은 종류 요청을 다시 묻지 않는다.

보호하는 계약: 6절 대기 규칙, 11.4절 4번(요청·응답·자동 허락의 순서), 12절 `already_resolved`·`pending_not_found`."""

from __future__ import annotations

from fake_hermes import Approval, Complete, Delta, FakeHermes, Question
from harness import async_test, make_env, messages, new_topic, parse_sse, send, wait_for
from hejo_app.constants import PENDING_MAX_ITEMS
from seed import Seeder, contract_world


async def pending_items(env, **query):
    return (await env.ok(await env.get("/pending", **query)))["items"]


@async_test
async def test_approval_is_exposed_as_pending_item_and_event_and_allow_once_reaches_hermes(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("atlas",))
        fake.script("atlas", Delta("확인할게요. "), Approval(request_id="req_1", tool_name="terminal", command="rm -rf ./build", pattern_key="terminal:rm"),
                    Delta("지웠습니다."), Complete())
        async with env.stream() as stream:
            await send(env, tid, "빌드 폴더를 지워줘", ["atlas"])
            await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
            (item,) = await pending_items(env)
            assert item["kind"] == "approval" and item["topic_id"] == tid and item["profile"] == "atlas"
            assert item["command"] == "rm -rf ./build" and item["pattern_key"] == "terminal:rm"
            assert item["choices"] == ["allow_once", "allow_always_topic", "deny"] and item["flight_code"] == "HJ001"
            # 대기 중인 동안 주제는 HOLDING, 직원도 HOLDING, '내 답 필요'에 잡힌다
            assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "HOLDING"
            assert (await env.ok(await env.get(f"/topics/{tid}")))["pending_count"] == 1
            assert (await env.ok(await env.get(f"/projects/{pid}")))["status"] == "HOLDING"
            assert [m["status"] for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"]] == ["HOLDING"]
            response = await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"}))
            assert response["state"] == "resolved" and response["choice"] == "allow_once" and response["resolved_by"] == "user"
            await env.idle()
            assert fake.calls_of("respond_approval") == [
                {"profile": "atlas", "session": fake.calls_of("run_turn")[0]["session"], "request_id": "req_1", "choice": "once"}]
            reply = [m for m in await messages(env, tid) if m["author_kind"] == "agent"][0]
            assert reply["state"] == "completed" and reply["cleared"] is True  # 허락한 일 → CLEARED 도장
            assert await pending_items(env) == []
            await stream.read_until(lambda t: '"takeoff":true' in t)
            names = [e.event for e in parse_sse(stream.text)[0]]
            assert names.index("approval.requested") < names.index("approval.resolved")
            assert [e.data["status"] for e in parse_sse(stream.text)[0] if e.event == "agent.status"] == ["BOARDING", "HOLDING", "BOARDING", "STANDBY"]


@async_test
async def test_deny_reaches_hermes_and_does_not_clear_the_reply(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        fake.script("atlas", Approval(request_id="req_d"), Delta("거절당했어요"), Complete())
        await send(env, tid, "지워줘", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "deny"}))
        await env.idle()
        assert fake.calls_of("respond_approval")[0]["choice"] == "deny"
        reply = [m for m in await messages(env, tid) if m["author_kind"] == "agent"][0]
        assert reply["cleared"] is False


@async_test
async def test_duplicate_response_is_a_conflict_and_reaches_hermes_only_once(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        fake.script("atlas", Approval(request_id="req_x"), Complete())
        await send(env, tid, "지워줘", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        first = await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"})
        again = await env.post(f"/pending/{item['id']}/respond", {"choice": "deny"})
        assert first.status_code == 200
        assert again.status_code == 409 and again.json()["error"]["code"] == "already_resolved"
        details = again.json()["error"]["details"]
        assert details["resolved_by"] == "user" and details["resolved_at"] == first.json()["resolved_at"]  # 처음 응답의 값
        await env.idle()
        assert len(fake.calls_of("respond_approval")) == 1 and fake.calls_of("respond_approval")[0]["choice"] == "once"
        # 질문도 같다
        assert (await env.post("/pending/pnd_missing/respond", {"choice": "deny"})).status_code == 404


@async_test
async def test_allow_always_topic_is_not_asked_again_for_the_same_kind_in_the_same_topic(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("atlas", "mira"))
        other_topic = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "다른 주제"}), 201))["id"]
        fake.script("atlas", Approval(request_id="r1", pattern_key="terminal:rm"), Delta("끝"), Complete())
        await send(env, tid, "첫 허락", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_always_topic"}))
        await env.idle()
        assert fake.calls_of("respond_approval")[0]["choice"] == "session"  # Hermes `session`(제공되는 경우)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_grants WHERE topic_id = ?", (tid,)) == 1

        async with env.stream() as stream:
            # 같은 주제의 같은 종류 → 같은 직원이든 다른 직원이든 묻지 않고 자동 응답한다
            for who in ("atlas", "mira"):
                fake.script(who, Approval(request_id=f"auto_{who}", pattern_key="terminal:rm"), Delta("됨"), Complete())
                await send(env, tid, f"다시 {who}", [who])
                await env.idle()
            assert await pending_items(env) == []
            await stream.read_until(lambda t: t.count("event: approval.resolved") >= 2 and t.count('"takeoff":true') >= 2)
            events = parse_sse(stream.text)[0]
        autos = [e.data for e in events if e.event == "approval.resolved"]
        assert [a["resolved_by"] for a in autos] == ["auto", "auto"] and {a["choice"] for a in autos} == {"allow_once"}
        names = [e.event for e in events]
        for i, e in enumerate(events):  # approval.requested 바로 뒤에 approval.resolved, HOLDING 상태 변화는 없다
            if e.event == "approval.requested":
                assert events[i + 1].event == "approval.resolved"
        assert "HOLDING" not in [e.data["status"] for e in events if e.event == "agent.status"]
        assert "HOLDING" not in [e.data["topic"]["status"] for e in events if e.event == "topic.updated"]
        assert [c["choice"] for c in fake.calls_of("respond_approval")[1:]] == ["once", "once"]
        assert names.count("approval.requested") == 2

        # 허락은 다른 주제로 번지지 않는다
        fake.script("atlas", Approval(request_id="other", pattern_key="terminal:rm"), Complete())
        await send(env, other_topic, "다른 주제에서", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        assert (await pending_items(env))[0]["topic_id"] == other_topic
        # 같은 주제라도 다른 종류(pattern_key)는 다시 묻는다
        fake.script("atlas", Approval(request_id="diff", pattern_key="terminal:curl"), Complete())
        await send(env, tid, "다른 종류", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending' AND topic_id = ?", (tid,)) == 1)


@async_test
async def test_allow_always_topic_is_refused_when_session_is_not_offered(hermes_home):
    """REQ-HV15-09(D1)이 옛 동작(선택지에 session이 없으면 once로 보내고 주제 허용을 기록)을 바꿨다: 400이고 아무것도 보내지 않는다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        fake.script("atlas", Approval(request_id="r1", offers=("once", "deny")), Complete())
        await send(env, tid, "허락", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        assert item["choices"] == ["allow_once", "deny"]
        resp = await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_always_topic"})
        assert resp.status_code == 400 and resp.json()["error"]["details"] == {"field": "choice"}
        assert fake.calls_of("respond_approval") == []
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"}))
        await env.idle()
        assert fake.calls_of("respond_approval")[0]["choice"] == "once"


@async_test
async def test_question_is_exposed_answered_and_delivered(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("nova",))
        fake.script("nova", Delta("분류 기준을 물어볼게요. "), Question(request_id="srv_q1"), Delta("월별로 나눴어요."), Complete())
        await send(env, tid, "지출을 분류해줘", ["nova"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        (item,) = await pending_items(env, kind="question")
        assert item["questions"][0]["qid"] == "q1" and item["questions"][0]["choices"] == ["월별", "카테고리별"]
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "PAGING"
        assert [m["status"] for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"]] == ["PAGING"]
        assert await pending_items(env, kind="approval") == []
        for bad in ({"choice": "allow_once"}, {"answers": {}}, {"answers": {"q1": 3}}, {"answers": {"q1": "월별", "q2": "x"}}, {"answers": ["월별"]}):
            resp = await env.post(f"/pending/{item['id']}/respond", bad)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_request"), bad
        assert fake.calls_of("answer_question") == []
        ok = await env.ok(await env.post(f"/pending/{item['id']}/respond", {"answers": {"q1": "월별"}}))
        assert ok["answers"] == {"q1": "월별"} and ok["state"] == "resolved"
        await env.idle()
        assert fake.calls_of("answer_question")[0]["answers"] == {"q1": "월별"} and fake.calls_of("answer_question")[0]["request_id"] == "srv_q1"
        again = await env.post(f"/pending/{item['id']}/respond", {"answers": {"q1": "카테고리별"}})
        assert again.status_code == 409 and again.json()["error"]["code"] == "already_resolved"


@async_test
async def test_question_may_be_skipped_with_null_answers(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("nova",))
        fake.script("nova", Question(request_id="srv_q2"), Complete())
        await send(env, tid, "물어봐", ["nova"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"answers": {"q1": None}}))
        await env.idle()
        assert fake.calls_of("answer_question")[0]["answers"] == {"q1": None}


@async_test
async def test_request_closed_by_hermes_resolves_as_timeout_and_later_responses_conflict(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas", "nova"))
        fake.script("atlas", Approval(request_id="req_t", cancel_reason="timeout"), Delta("그냥 진행"), Complete())
        fake.script("nova", Question(request_id="srv_t", cancel_reason="timeout"), Complete())
        async with env.stream() as stream:
            await send(env, tid, "둘 다", ["atlas", "nova"])
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(stream.text)[0]
        approval = next(e.data for e in events if e.event == "approval.resolved")
        question = next(e.data for e in events if e.event == "question.resolved")
        assert (approval["choice"], approval["resolved_by"]) == ("deny", "timeout")
        assert question["answers"] == {"q1": None} and question["resolved_by"] == "timeout"
        row = env.runtime.store.one("SELECT id FROM pending WHERE kind = 'approval'")
        resp = await env.post(f"/pending/{row['id']}/respond", {"choice": "allow_once"})
        assert resp.status_code == 409 and resp.json()["error"]["details"]["resolved_by"] == "timeout"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DEPARTED"


@async_test
async def test_hermes_failure_while_answering_reopens_the_pending_item(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        fake.script("atlas", Approval(request_id="req_f"), Complete())
        await send(env, tid, "허락", ["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        item = (await pending_items(env))[0]
        fake.unavailable = True
        resp = await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"})
        assert resp.status_code == 503 and resp.json()["error"]["code"] == "hermes_unavailable"
        assert [i["id"] for i in await pending_items(env)] == [item["id"]]  # 다시 대기 상태
        fake.unavailable = False
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"}))
        await env.idle()


@async_test
async def test_pending_list_filters_order_and_truncation(hermes_home):
    async with make_env(hermes_home) as env:
        contract_world(Seeder(env.runtime))
        assert [i["id"] for i in await pending_items(env)] == ["pnd_example_1", "pnd_example_2"]  # 오래된 것부터
        assert [i["id"] for i in await pending_items(env, project_id="proj_example_2")] == ["pnd_example_2"]
        assert [i["id"] for i in await pending_items(env, topic_id="topic_example_1")] == ["pnd_example_1"]
        assert [i["id"] for i in await pending_items(env, kind="question")] == ["pnd_example_2"]
        body = await env.ok(await env.get("/pending"))
        assert body["count"] == 2 and body["truncated"] is False
        seed = Seeder(env.runtime)
        for n in range(PENDING_MAX_ITEMS):
            seed.pending_approval(f"pnd_bulk_{n}", "proj_example_1", "topic_example_1", "dlv_example_4", "atlas",
                                  created_at="2026-01-02T00:00:00Z", request_id=f"bulk{n}")
        body = await env.ok(await env.get("/pending"))
        assert body["truncated"] is True and body["count"] == PENDING_MAX_ITEMS == len(body["items"])
        assert (await env.get("/pending", kind="other")).status_code == 400
