"""6단계 추가 경로 4개(SPEC 10.1): 주제 제목 바꾸기, 직원 정보, 전달 다시 시도, 대화 압축.

보호하는 계약: 4절 경로 표, 6절(rename·retry·compress·agent), 11.3절 `topic.updated`의 `reason: renamed`, 12절 새 오류 코드."""

from __future__ import annotations

import asyncio
import sys
import types

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, Wait
from harness import async_test, make_env, new_topic, settle, wait_for
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import HermesError, HermesUnavailable, SessionRef
from stage6_util import agent_replies, delivery_state, ok_message, stored_events, upload, wait_running


# -- PATCH /topics/{id} ---------------------------------------------------------------------------------------------
@async_test
async def test_rename_topic_updates_title_and_emits_renamed_topic_updated(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, title="처음 제목")
        before = await env.ok(await env.get(f"/topics/{tid}"))
        marker = env.runtime.bus.last_seq
        async with env.stream() as stream:
            renamed = await env.ok(await env.request("PATCH", f"/topics/{tid}", body={"title": "  새   제목  "}))
            assert renamed["title"] == "새   제목" and renamed["id"] == tid  # 앞뒤 공백만 정리
            assert renamed["flight_no"] == before["flight_no"] and renamed["status"] == before["status"]
            await stream.read_until(lambda t: "event: topic.updated" in t)
        (event,) = [e for e in stored_events(env, "topic.updated") if e["seq"] > marker]
        assert event["data"]["reason"] == "renamed" and event["data"]["takeoff"] is False
        assert event["data"]["previous_status"] == before["status"] == event["data"]["topic"]["status"]
        assert event["data"]["topic"]["title"] == "새   제목"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["title"] == "새   제목"
        listed = (await env.ok(await env.get(f"/projects/{pid}/topics")))["items"]
        assert listed[0]["title"] == "새   제목"
        # 상태 알림의 기준값은 건드리지 않아 이후 상태 이벤트가 어긋나지 않는다
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        assert [e["data"]["reason"] for e in stored_events(env, "topic.updated") if e["seq"] > event["seq"]] == ["status", "status"]


@pytest.mark.parametrize("body", [{}, {"title": ""}, {"title": "   "}, {"title": 5}, {"title": "x" * 121}, {"title": "a", "extra": 1}, [1]])
@async_test
async def test_rename_topic_rejects_bad_bodies(hermes_home, body):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, title="그대로")
        marker = env.runtime.bus.last_seq
        response = await env.request("PATCH", f"/topics/{tid}", body=body)
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["title"] == "그대로" and env.runtime.bus.last_seq == marker


@async_test
async def test_rename_topic_boundaries_missing_and_archived(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        assert (await env.ok(await env.request("PATCH", f"/topics/{tid}", body={"title": "가" * 120})))["title"] == "가" * 120
        missing = await env.request("PATCH", "/topics/topic_missing", body={"title": "a"})
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "topic_not_found"
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        marker = env.runtime.bus.last_seq
        archived = await env.request("PATCH", f"/topics/{tid}", body={"title": "바꿈"})
        assert archived.status_code == 409 and archived.json()["error"]["code"] == "topic_archived"
        assert env.runtime.bus.last_seq == marker


# -- GET /agents/{profile} ------------------------------------------------------------------------------------------
@async_test
async def test_agent_info_combines_profile_toolsets_and_skills(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        fake.profile_toolsets["mira"] = {"web", "file"}
        fake.profile_skills["mira"] = {"arxiv"}
        info = await env.ok(await env.get("/agents/mira"))
        assert set(info) == {"profile", "display_name", "role", "toolsets", "skills"}
        assert (info["profile"], info["display_name"], info["role"]) == ("mira", "Mira", "writer")
        toolsets = {t["name"]: t for t in info["toolsets"]}
        assert toolsets["web"] == {"name": "web", "configured": True, "enabled": True}
        assert toolsets["browser"]["configured"] is False and toolsets["browser"]["enabled"] is False  # 연결 필요
        assert all(set(t) == {"name", "configured", "enabled"} for t in info["toolsets"])
        skills = {s["name"]: s["enabled"] for s in info["skills"]}
        assert skills["arxiv"] is True and any(not v for v in skills.values())
        assert all(set(s) == {"name", "enabled"} for s in info["skills"])
        assert (await env.ok(await env.get("/agents/nova")))["role"] == "researcher"


@async_test
async def test_agent_info_unknown_profile_404_and_hermes_down_503(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        missing = await env.get("/agents/nobody")
        assert missing.status_code == 404
        assert missing.json()["error"]["code"] == "profile_not_found" and missing.json()["error"]["details"] == {"profiles": ["nobody"]}
        fake.unavailable = True
        down = await env.get("/agents/mira")
        assert down.status_code == 503 and down.json()["error"]["code"] == "hermes_unavailable"


@async_test
async def test_agent_info_uses_the_hired_display_name(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.post("/hire", {"template": "researcher", "name": "scout", "display_name": "정찰병"}), 201)
        info = await env.ok(await env.get("/agents/scout"))
        assert info["display_name"] == "정찰병" and info["role"] == "researcher"


# -- POST /deliveries/{id}/retry ------------------------------------------------------------------------------------
@async_test
async def test_retry_creates_a_new_queued_delivery_for_the_same_message_and_keeps_the_failed_one(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        att = await upload(env, tid, "shot.png")
        fake.script("mira", Delta("반쯤"), Raise(HermesUnavailable("끊김")))
        sent = await ok_message(env, tid, text="해줘", to=["mira"], attachments=[att["id"]])
        old = sent["deliveries"][0]
        await env.idle()
        assert delivery_state(env, old["id"]) == "failed"
        failed_reply = (await agent_replies(env, tid))[0]
        marker = env.runtime.bus.last_seq
        users_before = env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE author_kind = 'user'")

        fake.script("mira", Delta("이번엔 성공"), Complete())
        response = await env.request("POST", f"/deliveries/{old['id']}/retry")
        assert response.status_code == 201
        body = response.json()
        assert body["recipient_rule"] == "retry"
        assert body["message"] == await_message(env, tid, sent["message"]["id"])  # 원래 사용자 메시지
        (fresh,) = body["deliveries"]
        assert fresh["id"] != old["id"] and fresh["state"] == "queued" and fresh["reply_message_id"] is None
        assert (fresh["message_id"], fresh["recipient_profile"], fresh["topic_session_id"]) == (
            old["message_id"], "mira", old["topic_session_id"])
        await env.idle()
        assert delivery_state(env, fresh["id"]) == "done" and delivery_state(env, old["id"]) == "failed"  # 이전 전달은 그대로
        # 새 사용자 메시지·사용자 message.created는 없다. 직원 답 created는 평소처럼.
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE author_kind = 'user'") == users_before
        created = [e["data"]["message"] for e in stored_events(env, "message.created") if e["seq"] > marker]
        assert [m["author_kind"] for m in created] == ["agent"]
        replies = await agent_replies(env, tid)
        assert [r["id"] for r in replies][0] == failed_reply["id"] and replies[0]["state"] == "failed"  # 옛 답은 그대로
        assert replies[1]["text"] == "이번엔 성공" and replies[1]["delivery_id"] == fresh["id"]
        # 원래 첨부가 다시 붙고, 같은 본문이 다시 간다
        runs = fake.calls_of("run_turn")
        assert [r["text"] for r in runs] == ["해줘", "해줘"] and [a["name"] for a in runs[1]["attachments"]] == ["shot.png"]
        assert [e["data"]["topic"]["status"] for e in stored_events(env, "topic.updated") if e["seq"] > marker][:1] == ["BOARDING"]


def await_message(env, topic_id: str, message_id: str) -> dict:
    return env.runtime.views.message_by_id(message_id)


@async_test
async def test_retry_follows_the_queue_rule_and_interrupted_deliveries_are_retryable(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Wait(Gate()), Complete())
        a = await ok_message(env, tid, text="A", to=["mira"])
        await wait_running(env, a["deliveries"][0]["id"])
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
        old = a["deliveries"][0]["id"]
        assert env.runtime.store.scalar("SELECT error_code FROM deliveries WHERE id = ?", (old,)) == "interrupted"
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        busy = await ok_message(env, tid, text="B", to=["mira"])  # 이 직원이 다시 진행 중
        await wait_running(env, busy["deliveries"][0]["id"])
        retried = (await env.ok(await env.post(f"/deliveries/{old}/retry", {}), 201))["deliveries"][0]
        await settle(env)
        assert delivery_state(env, retried["id"]) == "queued"  # 앞 전달이 끝날 때까지 기다린다
        gate.open()
        await env.idle()
        assert delivery_state(env, retried["id"]) == "done"
        assert [r["text"] for r in fake.calls_of("run_turn")] == ["A", "B", "A"]


@async_test
async def test_retry_errors_not_found_not_failed_archived_and_bad_body(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        missing = await env.post("/deliveries/dlv_missing/retry", {})
        assert missing.status_code == 404
        assert missing.json()["error"]["code"] == "delivery_not_found" and missing.json()["error"]["details"] == {"delivery_id": "dlv_missing"}
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        sent = await ok_message(env, tid, text="A", to=["mira"])
        dlv = sent["deliveries"][0]["id"]
        for expected in ("queued", "running", "done"):
            if expected == "running":
                await wait_running(env, dlv)
            if expected == "done":
                gate.open()
                await env.idle()
            if expected == "queued":  # 아직 시작 전이면 queued이거나 이미 running일 수 있다: 둘 다 다시 시도 불가
                state = delivery_state(env, dlv)
                assert state in ("queued", "running")
            else:
                assert delivery_state(env, dlv) == expected
            response = await env.post(f"/deliveries/{dlv}/retry", {})
            assert response.status_code == 409 and response.json()["error"]["code"] == "delivery_not_retryable"
            assert response.json()["error"]["details"]["delivery_id"] == dlv
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries") == 1  # 아무것도 만들지 않았다
        # 실패한 전달이라도 보관된 주제는 409 topic_archived, 형식 오류는 400
        fake.script("mira", Raise(HermesError("실패")))
        failed = await ok_message(env, tid, text="B", to=["mira"])
        await env.idle()
        bad = await env.post(f"/deliveries/{failed['deliveries'][0]['id']}/retry", {"extra": 1})
        assert bad.status_code == 400 and bad.json()["error"]["code"] == "invalid_request"
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        archived = await env.post(f"/deliveries/{failed['deliveries'][0]['id']}/retry", {})
        assert archived.status_code == 409 and archived.json()["error"]["code"] == "topic_archived"


# -- POST /topics/{id}/agents/{profile}/compress --------------------------------------------------------------------
@async_test
async def test_compress_calls_hermes_and_updates_the_context_values(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Delta("답"), Complete(used=150000, limit=200000))
        await ok_message(env, tid, text="길게 얘기했다", to=["mira"])
        await env.idle()
        assert (await env.ok(await env.get(f"/topics/{tid}/agents/mira/context")))["used"] == 150000
        fake.compress_result = {"used": 20000, "limit": 200000}
        result = await env.ok(await env.request("POST", f"/topics/{tid}/agents/mira/compress"))
        assert set(result) == {"topic_id", "profile", "compressed", "used", "limit", "percent", "estimated", "source", "updated_at"}
        assert (result["topic_id"], result["profile"], result["compressed"]) == (tid, "mira", True)
        assert (result["used"], result["limit"], result["percent"], result["source"], result["estimated"]) == (20000, 200000, 10, "hermes_usage", False)
        assert result["updated_at"]
        assert [c["profile"] for c in fake.calls_of("compress")] == ["mira"]
        assert await env.ok(await env.get(f"/topics/{tid}/agents/mira/context")) == {k: v for k, v in result.items() if k != "compressed"}


@async_test
async def test_compress_when_hermes_did_not_compress_or_session_is_missing(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        no_session = await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {}))  # 세션이 아직 없다
        assert no_session["compressed"] is False and no_session["used"] is None and fake.calls_of("compress") == []
        fake.script("mira", Delta("답"), Complete(used=1000, limit=200000))
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        fake.compress_result = None  # Hermes가 압축하지 않음(중단·잠금)
        declined = await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {}))
        assert declined["compressed"] is False and declined["used"] == 1000  # 값은 그대로
        fake.compress_result = {"used": None, "limit": None}  # 압축했지만 사용량은 모름
        unknown = await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {}))
        assert unknown["compressed"] is True and unknown["used"] == 1000


@async_test
async def test_compress_is_409_agent_busy_while_a_delivery_runs_and_other_errors(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        sent = await ok_message(env, tid, text="a", to=["mira"])
        await wait_running(env, sent["deliveries"][0]["id"])
        busy = await env.post(f"/topics/{tid}/agents/mira/compress", {})
        assert busy.status_code == 409 and busy.json()["error"]["code"] == "agent_busy"
        assert fake.calls_of("compress") == []
        await env.ok(await env.post(f"/topics/{tid}/agents/atlas/compress", {}))  # 다른 직원은 막히지 않는다
        gate.open()
        await env.idle()
        await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {}))  # 끝난 뒤에는 된다

        not_member = await env.post(f"/topics/{tid}/agents/nova/compress", {})
        assert not_member.status_code == 422 and not_member.json()["error"]["code"] == "not_a_member"
        missing = await env.post("/topics/topic_missing/agents/mira/compress", {})
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "topic_not_found"
        bad = await env.post(f"/topics/{tid}/agents/mira/compress", {"x": 1})
        assert bad.status_code == 400
        fake.compress_error = HermesError("압축 실패")
        assert (await env.post(f"/topics/{tid}/agents/mira/compress", {})).status_code == 502
        fake.compress_error = HermesUnavailable("끊김")
        down = await env.post(f"/topics/{tid}/agents/mira/compress", {})
        assert down.status_code == 503 and down.json()["error"]["code"] == "hermes_unavailable"


@async_test
async def test_a_delivery_sent_during_compression_waits_until_it_finishes(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Complete(used=10, limit=100))
        await ok_message(env, tid, text="먼저", to=["mira"])
        await env.idle()
        started, release = asyncio.Event(), asyncio.Event()
        loop = asyncio.get_running_loop()

        def slow_compress(session):
            loop.call_soon_threadsafe(started.set)
            import time

            time.sleep(0.2)
            return {"used": 5, "limit": 100}

        fake.compress = slow_compress  # type: ignore[method-assign]
        task = asyncio.create_task(env.post(f"/topics/{tid}/agents/mira/compress", {}))
        await started.wait()
        await ok_message(env, tid, text="압축 중에 보냄", to=["mira"])
        await settle(env)
        assert len(fake.calls_of("run_turn")) == 1  # 압축이 끝나기 전에는 시작하지 않는다
        assert (await task).status_code == 200
        await env.idle()
        assert len(fake.calls_of("run_turn")) == 2


# -- 어댑터: session.compress ---------------------------------------------------------------------------------------
class _CompressGateway:
    def __init__(self, result: dict) -> None:
        self.requests: list[dict] = []
        self.result = result

    def dispatch(self, req: dict, transport):
        self.requests.append(req)
        rid = req["id"]
        if req["method"] == "client.capabilities":
            return {"jsonrpc": "2.0", "id": rid, "result": {}}
        if req["method"] == "session.resume":
            return {"jsonrpc": "2.0", "id": rid, "result": {"session_id": "rt_c"}}
        if req["method"] == "session.compress":
            if isinstance(self.result, Exception):
                return {"jsonrpc": "2.0", "id": rid, "error": {"code": 4009, "message": "session busy"}}
            return {"jsonrpc": "2.0", "id": rid, "result": self.result}
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


def _install(monkeypatch, gateway) -> None:
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = gateway.dispatch
    package = types.ModuleType("tui_gateway")
    package.server = server
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", server)


@async_test
async def test_adapter_compress_calls_session_compress_and_reads_only_the_usage(monkeypatch):
    gateway = _CompressGateway({"status": "compressed", "removed": 12, "messages": [{"role": "user", "text": "본문은 읽지 않는다"}],
                                "usage": {"context_used": 4200, "context_max": 128000, "total": 99}})
    _install(monkeypatch, gateway)
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_1")
    assert await asyncio.to_thread(adapter.compress, ref) == {"used": 4200, "limit": 128000}
    call = next(r for r in gateway.requests if r["method"] == "session.compress")
    assert call["params"] == {"session_id": "rt_c"}
    gateway.result = {"status": "compressed", "usage": {"model": "m"}}  # 사용량 필드가 없으면 값은 모름
    assert await asyncio.to_thread(adapter.compress, ref) == {"used": None, "limit": None}
    gateway.result = {"status": "aborted"}
    assert await asyncio.to_thread(adapter.compress, ref) is None
    gateway.result = {"compressed": False, "lock_held": True, "message": "다른 압축이 진행 중"}
    assert await asyncio.to_thread(adapter.compress, ref) is None
    gateway.result = RuntimeError()  # 진행 중인 턴이 있으면 Hermes가 4009로 거절
    with pytest.raises(HermesError):
        await asyncio.to_thread(adapter.compress, ref)
