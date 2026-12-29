"""직원 단위 허용(계약 6절 **직원 단위 허용**): 연결 도구 하나를 한 직원에게 계속 허용하고, 목록에서 취소한다.

- 허용은 `agent_grants`에만 남고 Hermes에는 `once`만 간다. 그래서 취소하면 버튼을 눌렀던 주제에서도 다시 묻는다.
- 단위는 (직원, 서버, 도구)다. 터미널·한 번만 허락·결제·고객 채널의 요청에는 줄 수도, 쓰일 수도 없다.
"""

from __future__ import annotations

import asyncio
import json
import threading

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Question
from harness import async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import agent_grants
from hejo_app.approval_text import McpRequest
from hejo_app.runner import HermesUnavailable
from stage6_util import stored_events
from test_stage10_resume import _customer_topic

GRANT = {"choice": "allow_always_topic", "scope": "agent"}
ONE_SHOT = ("once", "deny")


def mcp_text(server="notes", tool="delete_page", scope="once, for this session, or always"):
    """Hermes `tools/mcp/policy.py`의 신뢰 검사 문구."""
    return {
        "description": f"Server '{server}' is configured 'trust: untrusted'. Approve to run '{tool}' {scope}, or deny to block it.",
        "command": f"MCP tool '{tool}' on UNTRUSTED server '{server}' wants to run. This tool is write-capable "
                   "(no readOnlyHint=true annotation) and may modify external state.\n\nArguments:\n{\"page_id\": \"p1\"}",
    }


def mcp(request_id, server="notes", tool="delete_page", **over):
    # 실제 연결처럼 패턴 키가 따로 오지 않는다(변환이 설명 문구를 대신 쓴다)
    return Approval(**{"request_id": request_id, "tool_name": f"mcp_{server}_{tool}", "pattern_key": None,
                       **mcp_text(server, tool), **over})


async def ask(env, tid, approval, who="mira"):
    """그 직원의 다음 턴이 이 요청을 내게 하고, 요청이 기록될 때까지 기다려 그 행을 돌려준다."""
    env.fake.script(who, approval, Delta("끝"), Complete())
    await send(env, tid, "해줘", [who])
    query = "SELECT * FROM pending WHERE hermes_request_id = ?"
    await wait_for(lambda: env.runtime.store.one(query, (approval.request_id,)) is not None)
    return env.runtime.store.one(query, (approval.request_id,))


async def card(env, pending_id):
    items = (await env.ok(await env.get("/pending")))["items"]
    return next(i for i in items if i["id"] == pending_id)


async def respond(env, row, body, status=200):
    return await env.ok(await env.post(f"/pending/{row['id']}/respond", body), status)


async def grants(env, who="mira"):
    return (await env.ok(await env.get(f"/agents/{who}/grants")))["items"]


def sent_choices(env):
    return {c["request_id"]: c["choice"] for c in env.fake.calls_of("respond_approval")}


def topic_grants(env):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM topic_grants")


async def second_topic(env, pid):
    return (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "다른 주제"}), 201))["id"]


# -- 주기와 쓰기 -----------------------------------------------------------------------------------------------------
@async_test
async def test_button_allows_the_same_tool_in_every_topic_and_sends_only_once(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, ("mira",))
        first = await ask(env, tid, mcp("r1"))
        shown = await card(env, first["id"])
        assert shown["agent_grant"] == {"server": "notes", "tool": "delete_page"}
        assert shown["choices"] == ["allow_once", "allow_always_topic", "deny"]
        event, = [e["data"]["pending"] for e in stored_events(env, "approval.requested")]
        assert event == shown

        answer = await respond(env, first, GRANT)
        assert answer == {"id": first["id"], "kind": "approval", "state": "resolved", "choice": "allow_always_topic",
                          "scope": "agent", "resolved_by": "user", "resolved_at": answer["resolved_at"]}
        await env.idle()
        resolved, = [e["data"] for e in stored_events(env, "approval.resolved")]
        assert resolved["choice"] == "allow_always_topic" and "scope" not in resolved
        assert (await messages(env, tid))[-1]["cleared"] is True
        assert topic_grants(env) == 0
        granted, = await grants(env)
        assert (granted["server"], granted["tool"]) == ("notes", "delete_page") and granted["id"].startswith("agr_")
        assert set(granted) == {"id", "server", "tool", "created_at"}

        other = await second_topic(env, pid)
        for n, topic in enumerate((tid, other)):
            row = await ask(env, topic, mcp(f"auto{n}"))
            await env.idle()
            assert (row["state"], row["resolved_by"]) == ("resolved", "auto")
        events = stored_events(env, "approval.requested", "approval.resolved")[2:]
        assert [e["type"] for e in events] == ["approval.requested", "approval.resolved"] * 2
        assert [(e["data"]["choice"], e["data"]["resolved_by"]) for e in events[1::2]] == [("allow_once", "auto")] * 2
        assert sent_choices(env) == {"r1": "once", "auto0": "once", "auto1": "once"}
        assert topic_grants(env) == 0 and len(await grants(env)) == 1


@pytest.mark.parametrize("who,server,tool", [
    ("atlas", "notes", "delete_page"), ("mira", "notes", "update_page"), ("mira", "wiki", "delete_page"),
], ids=["agent", "tool", "server"])
@async_test
async def test_other_agent_tool_or_server_is_still_asked(hermes_home, who, server, tool):
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        await respond(env, await ask(env, tid, mcp("r1")), GRANT)
        await env.idle()
        row = await ask(env, tid, mcp("r2", server, tool), who)
        assert row["state"] == "pending" and "r2" not in sent_choices(env)
        assert (await card(env, row["id"]))["agent_grant"] == {"server": server, "tool": tool}
        await respond(env, row, {"choice": "deny"})
        await env.idle()


@async_test
async def test_card_already_open_stays_open(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, ("mira",))
        first = await ask(env, tid, mcp("r1"))
        second = await ask(env, await second_topic(env, pid), mcp("r2"))
        await respond(env, first, GRANT)
        assert (await card(env, second["id"]))["state"] == "pending" and "r2" not in sent_choices(env)
        await respond(env, second, GRANT)
        await env.idle()
        assert len(await grants(env)) == 1  # 같은 허용은 한 행이다


# -- 줄 수 없는 요청 --------------------------------------------------------------------------------------------------
NOT_OFFERED = {
    "terminal": Approval(request_id="r1"),
    "script": Approval(request_id="r1", tool_name="execute_code", command=mcp_text()["command"], description="script execution"),
    "over-limit": mcp("r1", **mcp_text(scope="once"), offers=ONE_SHOT),
    "elicitation": mcp("r1", offers=ONE_SHOT),  # 서버가 보낸 입력 요청이 신뢰 문구를 흉내 냈다. 선택지에 session이 없다
    "no-choices": mcp("r1", offers=()),
    "payment": mcp("r1", tool_name="browser_vault"),
}


@async_test
async def test_payment_request_is_refused_by_the_rule_itself(hermes_home):
    """결제 요청은 저장 전에 다른 내용으로 바뀌지만, 그 단계가 빠져도 판정이 스스로 거절한다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        asked = {**mcp_text(), "offers": ["once", "session", "deny"]}
        assert agent_grants.offer(env.runtime.store, {**asked, "tool_name": "mcp_notes_delete_page"}, tid) == ("notes", "delete_page")
        assert agent_grants.offer(env.runtime.store, {**asked, "tool_name": "browser_vault"}, tid) is None


async def refused(env, row):
    """버튼이 없고, 직접 `scope: agent`를 보내도 400이며 아무것도 바뀌지 않는다."""
    assert row["state"] == "pending" and row["hermes_request_id"] not in sent_choices(env)
    assert "agent_grant" not in await card(env, row["id"])
    before = await grants(env)
    error = (await respond(env, row, GRANT, 400))["error"]
    assert error["code"] == "invalid_request" and error["details"] == {"field": "scope"}
    assert env.runtime.store.scalar("SELECT state FROM pending WHERE id = ?", (row["id"],)) == "pending"
    assert await grants(env) == before and topic_grants(env) == 0 and env.fake.calls_of("respond_approval") == []
    await respond(env, row, {"choice": "deny"})
    await env.idle()


@pytest.mark.parametrize("has_grant", [False, True], ids=["none", "granted"])
@pytest.mark.parametrize("name", NOT_OFFERED)
@async_test
async def test_requests_outside_the_rule_have_no_button_and_ignore_a_grant(hermes_home, name, has_grant):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        if has_grant:
            agent_grants.add(env.runtime.store, "mira", McpRequest("notes", "delete_page"))
        await refused(env, await ask(env, tid, NOT_OFFERED[name]))


@async_test
async def test_customer_topic_never_offers_or_uses_a_grant(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await _customer_topic(env)
        agent_grants.add(env.runtime.store, "mira", McpRequest("notes", "delete_page"))
        await refused(env, await ask(env, tid, mcp("r1")))


@async_test
async def test_old_row_without_choices_is_not_offered(hermes_home):
    """옛 판이 남긴 대기에는 Hermes 선택지가 없다. 주제 허용은 그대로지만 직원 단위로는 열지 않는다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        assert agent_grants.offer(env.runtime.store, mcp_text(), tid) is None
        assert agent_grants.offer(env.runtime.store, {**mcp_text(), "offers": ["once", "session"]}, tid) == ("notes", "delete_page")


@pytest.mark.parametrize("body", [
    {"choice": "allow_once", "scope": "agent"}, {"choice": "deny", "scope": "agent"}, {"scope": "agent"},
    {"choice": "allow_always_topic", "scope": "topic"}, {"choice": "allow_always_topic", "scope": None},
    {"choice": "allow_always_topic", "scope": ["agent"]},
])
@async_test
async def test_wrong_scope_changes_nothing(hermes_home, body):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        row = await ask(env, tid, mcp("r1"))
        error = (await respond(env, row, body, 400))["error"]
        assert error["code"] == "invalid_request" and error["details"] == {"field": "scope"}
        assert (await card(env, row["id"]))["state"] == "pending"
        assert await grants(env) == [] and topic_grants(env) == 0 and env.fake.calls_of("respond_approval") == []
        await respond(env, row, {"choice": "deny"})
        await env.idle()


@async_test
async def test_question_does_not_take_a_scope(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        row = await ask(env, tid, Question(request_id="q"))
        error = (await respond(env, row, {"answers": {"q1": "월별"}, "scope": "agent"}, 400))["error"]
        assert error["details"] == {"field": "scope"}
        await respond(env, row, {"answers": {"q1": "월별"}})
        await env.idle()


# -- 목록과 취소 -----------------------------------------------------------------------------------------------------
@async_test
async def test_revoked_tool_is_asked_again_in_the_same_topic_and_in_others(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, ("mira",))
        other = await second_topic(env, pid)
        await respond(env, await ask(env, tid, mcp("r1")), GRANT)
        await env.idle()
        granted, = await grants(env)
        assert await env.ok(await env.delete(f"/agents/mira/grants/{granted['id']}")) == {"items": []}
        for n, topic in enumerate((tid, other)):
            row = await ask(env, topic, mcp(f"again{n}"))
            assert row["state"] == "pending" and "agent_grant" in await card(env, row["id"])
            await respond(env, row, {"choice": "deny"})
            await env.idle()
        assert sent_choices(env) == {"r1": "once", "again0": "deny", "again1": "deny"}


@async_test
async def test_topic_grant_given_separately_survives_a_revocation(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, ("mira",))
        await respond(env, await ask(env, tid, mcp("r1")), {"choice": "allow_always_topic"})
        await env.idle()
        assert topic_grants(env) == 1 and await grants(env) == []
        other = await second_topic(env, pid)
        await respond(env, await ask(env, other, mcp("r2")), GRANT)
        await env.idle()
        granted, = await grants(env)
        await env.ok(await env.delete(f"/agents/mira/grants/{granted['id']}"))
        assert (await ask(env, tid, mcp("r3")))["resolved_by"] == "auto"
        row = await ask(env, other, mcp("r4"))
        assert row["state"] == "pending"
        await respond(env, row, {"choice": "deny"})
        await env.idle()


@async_test
async def test_list_is_recent_first_and_delete_touches_only_that_agent(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        for tool in ("a", "b", "c"):  # 뒤의 둘은 같은 초에 생겼다
            if tool == "b":
                env.clock.advance(1)
            agent_grants.add(store, "mira", McpRequest("notes", tool))
        agent_grants.add(store, "nova", McpRequest("notes", "a"))
        listed = await grants(env)
        assert [g["tool"] for g in listed] == ["c", "b", "a"]
        theirs, = await grants(env, "nova")
        for absent in (theirs["id"], "agr_none"):  # 남의 것이나 이미 없는 id
            assert await env.ok(await env.delete(f"/agents/mira/grants/{absent}")) == {"items": listed}
        assert await grants(env, "nova") == [theirs]
        assert await env.ok(await env.delete(f"/agents/mira/grants/{listed[1]['id']}")) == {"items": [listed[0], listed[2]]}
        for response in (await env.get("/agents/ghost/grants"), await env.delete(f"/agents/ghost/grants/{theirs['id']}")):
            assert response.status_code == 404 and response.json()["error"]["code"] == "profile_not_found"


@async_test
async def test_grant_outlives_its_topic_and_project_but_not_a_new_hire(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        pid, tid = await new_topic(env, ("mira",))
        await respond(env, await ask(env, tid, mcp("r1")), GRANT)
        await env.idle()
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        await env.ok(await env.delete(f"/topics/{tid}"))
        await env.ok(await env.delete(f"/projects/{pid}"))
        kept = await grants(env)
        assert len(kept) == 1

        agent_grants.add(store, "scout", McpRequest("notes", "delete_page"))  # HEJO 밖에서 지운 옛 직원의 허용
        template = next(iter(env.runtime.service.templates))
        taken = await env.post("/hire", {"template": template, "name": "mira"})
        assert taken.status_code == 409 and await grants(env) == kept
        await env.ok(await env.post("/hire", {"template": template, "name": "scout"}), 201)
        assert await grants(env, "scout") == [] and await grants(env) == kept


@pytest.mark.parametrize("step", ["create_profile", "list_skills"])
@async_test
async def test_hire_that_fails_halfway_still_drops_the_old_grant(hermes_home, monkeypatch, step):
    """직원은 이미 만들어졌고 다시 고용할 수 없다(409). 이때 이전 직원의 허용이 남으면 새 직원이 물려받는다.
    `create_profile`은 프로필을 만든 뒤의 확인에서도 실패할 수 있다."""
    async with make_env(hermes_home) as env:
        agent_grants.add(env.runtime.store, "scout", McpRequest("notes", "delete_page"))
        env.fake.add_profile("hejo-hire", "hejo-hire")  # 고용 원본은 준비돼 있고 새 직원을 만드는 단계에서 실패한다
        real = getattr(env.fake, step)

        def done_then_down(*args, **kwargs):
            real(*args, **kwargs)
            raise HermesUnavailable("연결 끊김")

        monkeypatch.setattr(env.fake, step, done_then_down)
        body = {"template": next(iter(env.runtime.service.templates)), "name": "scout"}
        assert (await env.post("/hire", body)).status_code == 503
        assert (await env.post("/hire", body)).status_code == 409
        assert await grants(env, "scout") == []


# -- Hermes가 응답을 받지 못함 ------------------------------------------------------------------------------------------
@async_test
async def test_failed_delivery_reopens_the_card_and_keeps_one_grant(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env, ("mira",))
        other = await second_topic(env, pid)
        row = await ask(env, tid, mcp("r1"))
        shown = await card(env, row["id"])
        env.fake.unavailable = True
        error = (await respond(env, row, GRANT, 503))["error"]
        assert error["code"] == "hermes_unavailable"
        env.fake.unavailable = False
        assert await card(env, row["id"]) == shown  # 같은 카드가 다시 대기다
        granted, = await grants(env)
        assert topic_grants(env) == 0

        assert (await ask(env, other, mcp("r2")))["resolved_by"] == "auto"
        await wait_for(lambda: "r2" in sent_choices(env))
        await respond(env, row, GRANT)
        await env.idle()
        assert await grants(env) == [granted]
        await env.ok(await env.delete(f"/agents/mira/grants/{granted['id']}"))
        again = await ask(env, other, mcp("r3"))
        assert again["state"] == "pending"
        await respond(env, again, {"choice": "deny"})
        await env.idle()
        assert sent_choices(env) == {"r1": "once", "r2": "once", "r3": "deny"}


@pytest.mark.parametrize("seconds", [0, 1], ids=["same-second", "later"])
@async_test
async def test_late_restore_does_not_undo_an_answer_that_arrived(hermes_home, seconds):
    """전하지 못한 첫 응답 뒤에 다시 거절해 전해졌으면, 첫 응답의 늦은 복구는 요청 내용이 같아도 그 거절을 바꾸지 않는다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        row = await ask(env, tid, mcp("r1"))
        env.fake.unavailable = True
        await respond(env, row, {"choice": "allow_once"}, 503)
        env.fake.unavailable = False
        first, = [e["data"]["resolved_at"] for e in stored_events(env, "approval.resolved")]
        env.clock.advance(seconds)
        await respond(env, row, {"choice": "deny"})
        await env.idle()
        query = "SELECT * FROM pending WHERE id = ?"
        settled = dict(env.runtime.store.one(query, (row["id"],)))
        assert (settled["resolved_by"], json.loads(settled["resolution"])) == ("user", {"choice": "deny"})
        late = {"resolution": json.dumps({"choice": "allow_once"}), "resolved_at": first, "payload": row["payload"]}
        assert env.runtime.engine.reopen_pending(row["id"], **late) is None
        assert dict(env.runtime.store.one(query, (row["id"],))) == settled


@pytest.mark.parametrize("by", ["agent", "topic"])
@async_test
async def test_automatic_answer_that_never_arrives_is_asked_on_the_card(hermes_home, monkeypatch, by):
    """자동 허락을 전하지 못했다. 직원은 계속 기다리므로 차례를 닫지 않고, 되돌아온 카드에 사용자가 답한다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        await respond(env, await ask(env, tid, mcp("r1")), GRANT if by == "agent" else {"choice": "allow_always_topic"})
        await env.idle()

        def down(*_args, **_kwargs):
            raise HermesUnavailable("연결 끊김")

        with monkeypatch.context() as patch:
            patch.setattr(env.fake, "respond_approval", down)
            row = await ask(env, tid, mcp("r2"))
            await wait_for(lambda: env.runtime.store.scalar("SELECT state FROM pending WHERE id = ?", (row["id"],)) == "pending")
        assert [item["id"] for item in (await env.ok(await env.get("/pending")))["items"]] == [row["id"]]
        await respond(env, row, {"choice": "allow_once"})
        await env.idle()
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (row["delivery_id"],)) == "done"
        events = [e for e in stored_events(env, "approval.requested", "approval.resolved")
                  if row["id"] in (e["data"].get("pending_id"), e["data"].get("pending", {}).get("id"))]
        assert [e["type"] for e in events] == ["approval.requested", "approval.resolved"]
        assert (events[1]["data"]["choice"], events[1]["data"]["resolved_by"]) == ("allow_once", "user")


# -- 응답을 보내는 사이 작업을 멈춤 -------------------------------------------------------------------------------------
def hold_answers(env, monkeypatch, method="respond_approval", *, error=HermesUnavailable):
    """Hermes로 가는 응답을 붙잡아 두었다가 `error`로(`None`이면 성공으로) 끝낸다. `(붙잡혔는지, 놓아주기)`를 돌려준다."""
    held, release = threading.Event(), threading.Event()
    real = getattr(env.fake, method)

    def stuck(*args, **kwargs):
        held.set()
        release.wait(10)
        if error is None:
            return real(*args, **kwargs)
        raise error("연결 끊김")

    monkeypatch.setattr(env.fake, method, stuck)
    return held, release


async def stop_while_held(env, tid, held, release):
    """응답이 붙잡힌 동안 그 주제를 멈추고, 멈춘 뒤에 응답을 실패로 끝낸다."""
    await wait_for(held.is_set)
    await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
    release.set()
    await env.idle()


def kinds_of(env, pending_id, *types):
    return [e["type"] for e in stored_events(env, *types)
            if pending_id in (e["data"].get("pending_id"), e["data"].get("pending", {}).get("id"))]


@pytest.mark.parametrize("by", ["agent", "topic"])
@async_test
async def test_stop_during_an_automatic_answer_that_fails_leaves_no_card(hermes_home, monkeypatch, by):
    """자동 허락을 보내는 사이 사용자가 멈추고 그 응답이 실패해도, 끝난 일의 카드가 대기로 되살아나지 않는다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        await respond(env, await ask(env, tid, mcp("r1")), GRANT if by == "agent" else {"choice": "allow_always_topic"})
        await env.idle()

        held, release = hold_answers(env, monkeypatch)
        row = await ask(env, tid, mcp("r2"))
        await stop_while_held(env, tid, held, release)
        delivery = env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (row["delivery_id"],))
        assert (delivery["state"], delivery["error_code"]) == ("failed", "interrupted")
        closed = env.runtime.store.one("SELECT * FROM pending WHERE id = ?", (row["id"],))
        assert (closed["state"], closed["resolved_by"]) == ("resolved", "timeout")
        assert (await env.ok(await env.get("/pending")))["items"] == []
        assert kinds_of(env, row["id"], "approval.requested", "approval.resolved") == ["approval.requested", "approval.resolved"]


@pytest.mark.parametrize("body", [GRANT, {"choice": "allow_once"}, {"choice": "deny"}], ids=["agent", "once", "deny"])
@async_test
async def test_stop_during_my_answer_that_fails_does_not_reopen_the_card(hermes_home, monkeypatch, body):
    """내 응답을 보내는 사이 멈추고 그 응답이 실패하면, 닫힌 카드를 다시 띄우지 않고 끝난 턴의 대기처럼 닫는다."""
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        row = await ask(env, tid, mcp("r1"))
        held, release = hold_answers(env, monkeypatch)
        answer = asyncio.ensure_future(env.post(f"/pending/{row['id']}/respond", body))
        await stop_while_held(env, tid, held, release)
        error = (await env.ok(await answer, 503))["error"]
        assert error["code"] == "hermes_unavailable"
        closed = env.runtime.store.one("SELECT * FROM pending WHERE id = ?", (row["id"],))
        assert (closed["state"], closed["resolved_by"]) == ("resolved", "timeout")
        assert (await env.ok(await env.get("/pending")))["items"] == []
        # 처음 닫은 이벤트(내 응답) 뒤에 다시 여는 이벤트가 없고, 전하지 못한 응답은 `timeout`으로 바로잡힌다
        assert kinds_of(env, row["id"], "approval.requested", "approval.resolved") == [
            "approval.requested", "approval.resolved", "approval.resolved"]
        last = [e for e in stored_events(env, "approval.resolved") if e["data"]["pending_id"] == row["id"]][-1]["data"]
        assert (last["choice"], last["resolved_by"]) == ("deny", "timeout")
        assert len(await grants(env)) == (1 if body == GRANT else 0)  # 허용은 남는다(계약 6절 **직원 단위 허용**)


@async_test
async def test_stop_during_my_question_answer_that_fails_does_not_reopen_it(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("mira",))
        row = await ask(env, tid, Question(request_id="q"))
        held, release = hold_answers(env, monkeypatch, "answer_question")
        answer = asyncio.ensure_future(env.post(f"/pending/{row['id']}/respond", {"answers": {"q1": "월별"}}))
        await stop_while_held(env, tid, held, release)
        await env.ok(await answer, 503)
        closed = env.runtime.store.one("SELECT * FROM pending WHERE id = ?", (row["id"],))
        assert (closed["state"], closed["resolved_by"]) == ("resolved", "timeout")
        assert (await env.ok(await env.get("/pending")))["items"] == []
        assert kinds_of(env, row["id"], "question.requested", "question.resolved") == [
            "question.requested", "question.resolved", "question.resolved"]
