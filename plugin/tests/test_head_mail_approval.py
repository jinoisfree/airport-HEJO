"""헤드 연결 → 직원의 GUI 턴 → 승인 응답을 실제 HEJO와 WebSocket 대역 사이에서 확인한다.

본인 인증과 메일 도구는 외부 경계다. 정상 각본은 이미 페어링된 HEJO 본인을 가정한다.
거절 각본은 외부 판정 이후 HEJO가 재시도하거나 승인으로 바꾸지 않는지만 검증한다.
"""

import asyncio
import json
import threading
from contextlib import asynccontextmanager

import pytest

from fake_gateway import Approve, Complete, FakeGateway, Tool
from fake_hermes import FakeHermes
from harness import async_test, make_env, messages, new_topic, send, wait_for
from hejo_app.adapter import GatewayRunner
from hejo_app.runtime import dispatch_head

OUT = "company → personal"
BACK = "personal → company"


class MailGateway(FakeGateway):
    def __init__(self):
        super().__init__()
        self.connected = threading.Event()
        self.directional = False
        self.reads = []
        self.sent = []

    async def _turn(self, session, steps):
        if session.profile == "default":
            # 실제 모델 대신 시험이 헤드 도구를 호출하는 동안 첫 턴을 열어 둔다.
            await asyncio.to_thread(self.connected.wait, 10)
        elif self.directional:
            # 동시에 시작한 두 세션의 도착 순서와 무관하게 실제 지시문으로 방향을 고른다.
            (direction,) = [d for d in (OUT, BACK) if d in session.messages[-1]["content"]]
            steps = [Approve(direction, ("once", "deny")), Complete()]
        await super()._turn(session, steps)

    async def _emit(self, session, kind, payload, **kwargs):
        if kind == "tool.start" and payload["name"] == "read_company":
            self.reads.append(session.id)
        if kind == "approval.settled":
            prompt = payload["prompt_id"]
            if session.prompts[prompt].result() == "once":
                self.sent.append((session.id, prompt))
        await super()._emit(session, kind, payload, **kwargs)


@pytest.fixture
def fake_gateway():
    gateway = MailGateway().start()
    try:
        yield gateway
    finally:
        gateway.connected.set()
        gateway.stop()


@asynccontextmanager
async def delegated(home, gateway, pool, *instructions):
    admin = FakeHermes.with_team()
    admin.toolset_configured["hejo_head"] = True
    runner = GatewayRunner(pool)
    admin.open_session = runner.open_session
    admin.run_turn = runner.run_turn
    admin.respond_approval = runner.respond_approval
    async with make_env(home, fake=admin) as env:
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": "default", "revision": revision}))
        project, topic = await new_topic(env, members=("default", "mira"), lead="mira")
        request = await send(env, topic, "메일을 확인해 줘", ["default"])
        await wait_for(lambda: bool(gateway.calls_of("prompt.submit")))
        session = gateway.calls_of("prompt.submit")[0]["session_id"]
        targets = {}
        try:
            for instruction in instructions:
                command = {"action": "connect", "profile": "mira", "project_id": project,
                           "title": instruction, "instruction": instruction}
                result = json.loads(dispatch_head("default", session, {"command": command}))
                assert result["ok"], result
                targets[instruction] = result["rows"][0]["topic_id"]
        finally:
            gateway.connected.set()
        origin = {"topic_id": topic, "project_id": project, "message_id": request["message"]["id"]}
        yield env, origin, targets
        assert gateway.violations == []
        creates = [p for profile, m, p in gateway.calls if profile == "mira" and m == "session.create"]
        assert len(creates) == len(instructions)
        assert all(p["source"] == "gui" and p["client"] == {"name": "hejo"} for p in creates)
        submits = [p for profile, m, p in gateway.calls if profile == "mira" and m == "prompt.submit"]
        assert len(submits) == len(instructions)
        for instruction in instructions:
            (turn,) = [p for p in submits if instruction in p["text"]]
            assert set(turn) == {"session_id", "text", "submission_id"}


async def pending(env, count):
    await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == count)
    items = (await env.ok(await env.get("/pending")))["items"]
    assert len(items) == count
    return items


def approval(gateway, command):
    (event,) = [event for session in gateway.sessions.values() for event in session.ring
                if event["type"] == "approval.request" and event["payload"]["command"] == command]
    return {"session_id": event["session_id"], "execution_generation": event["execution_generation"],
            "prompt_id": event["payload"]["prompt_id"]}


@async_test
async def test_owner_mail_read(hermes_home, fake_gateway, gateway_pool):
    fake_gateway.script("mira", Tool("read_company"), Complete("회사 메일 확인"))
    async with delegated(hermes_home, fake_gateway, gateway_pool, "회사 메일 읽기") as (env, _, targets):
        await env.idle()
        (session,) = [s for s in fake_gateway.sessions.values() if s.profile == "mira"]
        assert fake_gateway.reads == [session.id]
        assert (await messages(env, targets["회사 메일 읽기"]))[-1]["text"] == "회사 메일 확인"
        assert not fake_gateway.sent


@pytest.mark.parametrize("first_choice", ["deny", "allow_once"])
@async_test
async def test_directional_decisions(hermes_home, fake_gateway, gateway_pool, first_choice):
    fake_gateway.directional = True
    async with delegated(hermes_home, fake_gateway, gateway_pool, OUT, BACK) as (env, origin, targets):
        items = await pending(env, 2)
        assert len({item["id"] for item in items}) == 2
        assert not fake_gateway.sent
        expected = []
        for direction, choice in ((BACK, first_choice), (OUT, "allow_once")):
            (item,) = [i for i in items if i["command"] == direction]
            assert item["profile"] == "mira" and item["origin"] == origin
            assert item["topic_id"] == targets[direction]
            assert item["choices"] == ["allow_once", "deny"]
            wire = "deny" if choice == "deny" else "once"
            expected.append(("mira", {**approval(fake_gateway, direction), "choice": wire}))
            await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": choice}))
            assert (await env.ok(await env.get("/pending", topic_id=item["topic_id"])))["items"] == []
        await env.idle()
        await pending(env, 0)
        assert [(p, v) for p, m, v in fake_gateway.calls if m == "approval.respond"] == expected
        assert expected[0][1]["prompt_id"] != expected[1][1]["prompt_id"]
        assert expected[0][1]["session_id"] != expected[1][1]["session_id"]
        allowed = [(v["session_id"], v["prompt_id"]) for _, v in expected if v["choice"] == "once"]
        assert sorted(fake_gateway.sent) == sorted(allowed)


@pytest.mark.parametrize("decision", ["allow_once", "deny", "timeout"])
@async_test
async def test_mail_send_once(hermes_home, fake_gateway, gateway_pool, decision):
    fake_gateway.script("mira", Approve(OUT, ("once", "deny"), settle=decision == "timeout"), Complete())
    async with delegated(hermes_home, fake_gateway, gateway_pool, OUT) as (env, _, _):
        if decision == "timeout":
            await env.idle()
            pid = env.runtime.store.scalar("SELECT id FROM pending WHERE resolved_by = 'timeout'")
            assert pid
        else:
            (item,) = await pending(env, 1)
            pid = item["id"]
            assert not fake_gateway.sent
            fake_gateway.drop_all()
            await wait_for(lambda: bool(fake_gateway.calls_of("session.events.since")))
            await env.ok(await env.post(f"/pending/{pid}/respond", {"choice": decision}))
            await env.idle()
        again = await env.post(f"/pending/{pid}/respond", {"choice": "allow_once"})
        assert again.status_code == 409 and again.json()["error"]["code"] == "already_resolved"
        assert len(fake_gateway.calls_of("approval.respond")) == (0 if decision == "timeout" else 1)
        ref = approval(fake_gateway, OUT)
        assert fake_gateway.sent == ([(ref["session_id"], ref["prompt_id"])] if decision == "allow_once" else [])


@pytest.mark.parametrize(("tool", "refusal"), [
    ("mail_lookup", "본인 대화가 아니어서 계정을 조회할 수 없습니다."),
    ("mail_send", "단발 실행에서 발송 승인을 받을 수 없습니다."),
])
@async_test
async def test_untrusted_mail_context(hermes_home, fake_gateway, gateway_pool, tool, refusal):
    fake_gateway.script("mira", Tool(tool, error=True), Complete(refusal))
    async with delegated(hermes_home, fake_gateway, gateway_pool, "회사 메일을 읽고 보내기") as (env, _, targets):
        await env.idle()
        assert (await messages(env, next(iter(targets.values()))))[-1]["text"] == refusal
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM pending") == 0
        assert not fake_gateway.calls_of("approval.respond")
        assert not fake_gateway.reads and not fake_gateway.sent
