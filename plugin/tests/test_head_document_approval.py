"""REQ-HED-02. 문서 작업의 질문·삭제 승인과 보고를 게이트웨이 대역까지 확인한다."""

from contextlib import asynccontextmanager

import pytest

from fake_gateway import Approve, Clarify, Complete
from fake_hermes import FakeHermes
from harness import async_test, make_env, messages, new_topic, send, wait_for
from head.test_acceptance_delegation import reports, stage, tool
from hejo_app.adapter import GatewayRunner
from hejo_app.runner import HermesUnavailable
from test_head_mail_approval import approval, fake_gateway, pending

TASK = "가상 문서의 중복 행 정리"
QUESTION = "비고 열이 없어요. 추가할까요?"
ANSWER = "기존 열만 사용"
DELETE = "가상 문서의 중복 행 2 삭제"


@asynccontextmanager
async def document(home, gateway, pool):
    admin = FakeHermes.with_team()
    runner = GatewayRunner(pool)
    admin.open_session = runner.open_session
    admin.run_turn = runner.run_turn
    admin.respond_approval = runner.respond_approval
    admin.answer_question = runner.answer_question
    async with make_env(home, fake=admin) as env:
        project, topic = await stage(env)
        request = await send(env, topic, TASK, ["default"])
        await wait_for(lambda: bool(gateway.calls_of("prompt.submit")))
        session = gateway.calls_of("prompt.submit")[0]["session_id"]
        try:
            linked = tool(session, action="connect", profile="mira", project_id=project,
                          title=TASK, instruction=TASK)
            assert linked["ok"], linked
        finally:
            gateway.connected.set()
        origin = {"topic_id": topic, "project_id": project, "message_id": request["message"]["id"]}
        yield env, origin, linked["rows"][0]["topic_id"]
        assert gateway.violations == []
        assert len([p for profile, method, p in gateway.calls if profile == "mira" and method == "prompt.submit"]) == 1
        (report,) = reports(env, "done")
        assert (report["topic_id"], report["message_id"]) == (topic, origin["message_id"])


@pytest.mark.parametrize(("choice", "wire", "result"), [
    ("allow_once", "once", "중복 행 2 삭제 완료"),
    ("deny", "deny", "삭제 거절로 원본 유지"),
])
@async_test
async def test_document_question_then_deletion(hermes_home, fake_gateway, gateway_pool, choice, wire, result):
    fake_gateway.script("mira", Clarify(QUESTION, (ANSWER, "열 추가")), Approve(DELETE, ("once", "deny")), Complete(result))
    fake_gateway.script("default", Complete("위임 완료"))
    fake_gateway.script("default", Complete(result))
    async with document(hermes_home, fake_gateway, gateway_pool) as (env, origin, target):
        (question,) = await pending(env, 1)
        assert (question["origin"], question["topic_id"], question["profile"]) == (origin, target, "mira")
        assert question["questions"][0]["question"] == QUESTION
        await env.ok(await env.post(f"/pending/{question['id']}/respond", {"answers": {"q1": ANSWER}}))
        (item,) = await pending(env, 1)
        assert (item["origin"], item["topic_id"], item["profile"]) == (origin, target, "mira")
        assert item["command"] == DELETE and item["choices"] == ["allow_once", "deny"]
        assert not fake_gateway.calls_of("approval.respond") and not reports(env)
        ref = approval(fake_gateway, DELETE)
        (event,) = [e for e in fake_gateway.sessions[ref["session_id"]].ring if e["type"] == "clarify.request"]
        assert fake_gateway.calls_of("clarify.respond") == [
            {**ref, "prompt_id": event["payload"]["prompt_id"], "answer": ANSWER}]
        url = f"/pending/{item['id']}/respond"
        await env.ok(await env.post(url, {"choice": choice}))
        duplicate = await env.post(url, {"choice": "allow_once"})
        assert duplicate.status_code == 409 and duplicate.json()["error"]["code"] == "already_resolved"
        await env.idle()
        assert fake_gateway.calls_of("approval.respond") == [{**ref, "choice": wire}]
        assert fake_gateway.sent == ([(ref["session_id"], ref["prompt_id"])] if wire == "once" else [])
        assert len(reports(env)) == 1
        assert result in fake_gateway.calls_of("prompt.submit")[-1]["text"]
        assert (await messages(env, origin["topic_id"]))[-1]["text"] == result


@async_test
async def test_retry_only_failed_response_then_only_failed_report(hermes_home, fake_gateway, gateway_pool, monkeypatch):
    fake_gateway.script("mira", Approve(DELETE, ("once", "deny")), Complete("중복 행 정리 완료"))
    fake_gateway.script("atlas", Approve("다른 문서 삭제", ("once", "deny")), Complete())
    fake_gateway.script("default", Complete("위임 완료"))
    fake_gateway.script("default", Complete("보고 실패", status="error"))
    async with document(hermes_home, fake_gateway, gateway_pool) as (env, origin, target):
        _, other = await new_topic(env, ("atlas",))
        await send(env, other, "다른 문서 작업", ["atlas"])
        items = await pending(env, 2)
        (plain,) = [i for i in items if i["topic_id"] == other]
        assert "origin" not in plain
        (item,) = [i for i in items if i.get("origin") == origin]
        assert item["topic_id"] == target and item["command"] == DELETE
        url = f"/pending/{item['id']}/respond"

        def offline(profile, method, params):
            assert (profile, method) == ("mira", "approval.respond")
            raise HermesUnavailable("연결 끊김")

        with monkeypatch.context() as patch:
            patch.setattr(gateway_pool, "call", offline)
            failed = await env.post(url, {"choice": "allow_once"})
            assert failed.status_code == 503 and failed.json()["error"]["code"] == "hermes_unavailable"
        assert await pending(env, 2) == items
        assert not fake_gateway.calls_of("approval.respond")
        await env.ok(await env.post(f"/pending/{plain['id']}/respond", {"choice": "deny"}))
        ref = approval(fake_gateway, DELETE)
        fake_gateway.drop_all()
        await wait_for(lambda: any(p["session_id"] == ref["session_id"] for p in fake_gateway.calls_of("session.events.since")))
        assert await pending(env, 1) == [item]
        await env.ok(await env.post(url, {"choice": "allow_once"}))
        await env.idle()
        (failed_report,) = reports(env, "failed")
        await env.ok(await env.post(f"/deliveries/{failed_report['id']}/retry"), 201)
        await env.idle()
        await pending(env, 0)
        assert fake_gateway.calls_of("approval.respond") == [
            {**approval(fake_gateway, "다른 문서 삭제"), "choice": "deny"}, {**ref, "choice": "once"}]
        assert fake_gateway.sent == [(ref["session_id"], ref["prompt_id"])]
        assert "중복 행 정리 완료" in fake_gateway.calls_of("prompt.submit")[-1]["text"]
