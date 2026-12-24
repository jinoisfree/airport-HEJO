"""결제 단서는 기존 허락을 차단하는 데만 쓰며, 거절 전달 결과가 불명이어도 다시 열지 않는다."""

import pytest

from fake_hermes import Approval, Complete, FakeHermes
from harness import async_test, make_env, new_topic, wait_for
from hejo_app.head.vault_payment import requires_payment_confirmation
from hejo_app.runner import HermesError
from stage6_util import ok_message


@pytest.mark.parametrize("mode", ["manual", "smart", "off"])
@pytest.mark.parametrize("permission", ["Ask", "Bypass"])
@pytest.mark.parametrize("grant", [False, True])
@pytest.mark.parametrize("notified", [False, True])
@async_test
async def test_payment_event_boundary_across_settings(hermes_home, mode, permission, grant, notified):
    """설정은 실제 HEJO API로 전달하고, 이벤트 유무는 설정과 독립적으로 주입한다."""
    from fake_hermes import ToolStart, ToolEnd

    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        store = env.runtime.store
        config = await env.ok(await env.put("/agents/mira/config", {"approvals": {"mode": mode}}))
        assert config["approvals"]["mode"] == mode
        await env.ok(await env.put(f"/topics/{tid}/agents/mira/settings", {"permission": permission}))
        if grant:
            store.run("INSERT INTO topic_grants(topic_id, pattern_key, created_at) VALUES (?, ?, ?)",
                      (tid, "mcp_elicitation", store.now_ts()))

        steps = [ToolStart("fill", "browser_vault", context="SAMPLE_ALIAS")]
        if notified:
            steps.append(Approval(request_id="card", tool_name=None, pattern_key="mcp_elicitation",
                                  command="Fill payment card SAMPLE_ALIAS", description="sample",
                                  offers=("once", "deny")))
        steps.extend([ToolEnd("fill", "browser_vault"), Complete()])
        fake.script("mira", *steps)
        await ok_message(env, tid, text="test", to=["mira"])
        if notified:
            await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM pending") == 1)
            (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
            path = f"/pending/{item['id']}/respond"
            for choice in ("allow_once", "allow_always_topic"):
                response = await env.post(path, {"choice": choice})
                assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
            assert not fake.calls_of("respond_approval")
            await env.ok(await env.post(path, {"choice": "deny"}))
        await env.idle()
        assert fake.calls_of("apply_settings")[-1]["settings"].yolo is (permission == "Bypass")
        assert len(fake.calls_of("run_turn")) == 1
        assert store.scalar("SELECT COUNT(*) FROM message_activities") > 0
        assert store.scalar("SELECT COUNT(*) FROM pending") == int(notified)
        assert store.scalar("SELECT COUNT(*) FROM events WHERE type='approval.requested'") == int(notified)
        assert store.scalar("SELECT COUNT(*) FROM topic_grants") == int(grant)
        assert not store.scalar("SELECT COUNT(*) FROM events WHERE data LIKE '%SAMPLE_ALIAS%'")
        assert [c["choice"] for c in fake.calls_of("respond_approval")] == (["deny"] if notified else [])


@pytest.mark.parametrize("ordinary_first", [False, True])
@async_test
async def test_replayed_payment_stays_restricted_per_delivery(hermes_home, monkeypatch, ordinary_first):
    import asyncio

    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    run_turn = fake.run_turn
    ready = asyncio.Event()

    async def replay(request):
        async for event in run_turn(request):
            if event["type"] == "approval":
                if ordinary_first:
                    yield dict(event, tool_name="terminal", pattern_key="new", command="ordinary")
                    yield dict(event, tool_name="terminal", pattern_key="new", command="ordinary")
                yield event
                yield dict(event, command="Fill payment card SAMPLE_CHANGED", amountMinor="50000")
                yield dict(event, tool_name="terminal", pattern_key="shared", command="ordinary")
                ready.set()
            else:
                if event["type"] == "completed":
                    yield {"type": "approval", "request_id": "card", "surface": "vault-payment"}
                yield event

    monkeypatch.setattr(fake, "run_turn", replay)
    async with make_env(hermes_home, fake=fake) as env:
        store = env.runtime.store
        for profile in ("atlas", "mira"):
            ready.clear()
            _, tid = await new_topic(env, members=(profile,), lead=profile)
            store.run("INSERT INTO topic_grants(topic_id, pattern_key, created_at) VALUES (?, ?, ?)",
                      (tid, "shared", store.now_ts()))
            fake.script(profile, Approval(request_id="card", tool_name="browser_vault",
                                          description="sample", command="Fill payment card"), Complete())
            await ok_message(env, tid, text="test", to=[profile])
            await asyncio.wait_for(ready.wait(), 3)
            assert not [c for c in fake.calls_of("respond_approval") if c["profile"] == profile]
            (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
            path = f"/pending/{item['id']}/respond"
            assert (await env.post(path, {"choice": "allow_once"})).status_code == 400
            replies = await asyncio.gather(*(env.post(path, {"choice": "deny"}) for _ in range(2)))
            assert sorted(r.status_code for r in replies) == [200, 409]
            await env.idle()
            assert store.scalar("SELECT COUNT(*) FROM pending WHERE topic_id=?", (tid,)) == 1
            (call,) = [c for c in fake.calls_of("respond_approval") if c["profile"] == profile]
            assert (call["request_id"], call["choice"]) == ("card", "deny")
            assert call["session"] == fake.calls_of("run_turn")[-1]["session"]
        assert not store.scalar("SELECT COUNT(*) FROM events WHERE data LIKE '%SAMPLE_CHANGED%'")


@pytest.mark.parametrize("payload", [
    {"surface": "vault-payment"},
    {"command": "Fill payment card on https://example.com"},
    {"description": "The agent wants to enter your saved card details into this checkout page. SAMPLE_ALIAS"},
    {"description": "Fill a credit card"},
    {"description": "결제 수단을 확인해 주세요"},
    {"tool_name": "browser_vault"},
    {"tool_name": "ＢＲＯＷＳＥＲ_VAULT"},
    {"pattern_key": "vault-payment"},
    {"action": "payment.use"},
])
def test_one_payment_hint_is_enough_to_block_unsigned_approval(payload):
    assert requires_payment_confirmation(payload)


@pytest.mark.parametrize("command", ["git diff payment.py", "git checkout README.md", "git diff browser_vault.py"])
def test_ordinary_approval_with_related_file_name_is_preserved(command):
    assert not requires_payment_confirmation({
        "tool_name": "terminal", "command": command, "description": "결제 문서 편집", "pattern_key": "결제 문서 편집",
    })


# Hermes `tools/browser_vault_tool.py`의 `_confirm_payment_fill`이 보내는 문구. 카드 이름과 주소만 예시 값이다.
CARD_COMMAND = "Fill payment card 'SAMPLE_ALIAS' on https://example.com"
CARD_DESCRIPTION = ("The agent wants to enter your saved card details into this checkout page. The card number and "
                    "CVC never enter the conversation. Approve only if you intend to pay here.")
# Hermes `tools/mcp/policy.py`의 연결 도구 승인 문구.
MCP_DESCRIPTION = ("Server 'notion' is configured 'trust: untrusted'. Approve to run 'update-page' "
                   "once, for this session, or always, or deny to block it.")
MCP_COMMAND = ("MCP tool 'update-page' on UNTRUSTED server 'notion' wants to run. This tool is write-capable "
               "(no readOnlyHint=true annotation) and may modify external state.\n\nArguments:\n")
PAYMENT_WORDS = ["결제 확인", "카드 입력", "confirm payment", "Fill payment card 'x' on https://example.com",
                 "enter your saved card details into this checkout page"]


@pytest.mark.parametrize("words", PAYMENT_WORDS)
@pytest.mark.parametrize("payload", [
    {"tool_name": "terminal", "command": "git commit -m \"{}\"", "description": "git commit"},
    {"tool_name": "execute_code", "command": "# 정리\nprint(\"\"\"\n{}\n\"\"\")", "description": "script execution"},
    {"tool_name": "mcp_notion_update_page", "command": MCP_COMMAND + '{{"title": "{}"}}', "description": MCP_DESCRIPTION,
     "pattern_key": MCP_DESCRIPTION},
])
def test_payment_words_inside_a_command_are_not_a_payment(payload, words):
    assert not requires_payment_confirmation(dict(payload, command=payload["command"].format(words)))


@pytest.mark.parametrize("signal", [
    {"surface": "vault-payment"}, {"tool_name": "browser_vault"},
    {"command": CARD_COMMAND}, {"description": CARD_DESCRIPTION}, {"pattern_key": CARD_DESCRIPTION},
])
def test_each_hermes_card_signal_alone_still_blocks(signal):
    ordinary = {"surface": "gateway", "tool_name": "terminal", "command": "ls", "description": "ordinary",
                "pattern_key": "mcp_elicitation"}
    assert not requires_payment_confirmation(ordinary)
    assert requires_payment_confirmation(ordinary | signal)


@pytest.mark.parametrize("command", [
    CARD_COMMAND.upper(), CARD_COMMAND.lower(), f"  \t\r\n{CARD_COMMAND}", f"\u3000\u00a0{CARD_COMMAND}",
    f"\ufeff{CARD_COMMAND}", f"\u200b \u2060{CARD_COMMAND}", f"\x00{CARD_COMMAND}",
    "Ｆｉｌｌ　ｐａｙｍｅｎｔ　ｃａｒｄ", "Fill  a\npayment\tcard", "Fill a credit card", "fill debit card: SAMPLE_ALIAS",
])
def test_card_command_variants_still_block(command):
    assert requires_payment_confirmation({"command": command})


@pytest.mark.parametrize("field", ["surface", "tool_name", "description", "pattern_key", "action"])
@pytest.mark.parametrize("value", [
    *(f"앞말 {words} 뒷말" for words in PAYMENT_WORDS), "browser vault", "vault_payment", "payment", " Payment.Fill ",
])
def test_other_fields_block_wherever_the_words_are_even_for_connected_tools(field, value):
    ordinary = {"command": MCP_COMMAND, "description": MCP_DESCRIPTION}
    assert requires_payment_confirmation({field: value})
    assert requires_payment_confirmation(ordinary | {field: value})


def test_connected_tool_description_does_not_excuse_a_card_command():
    assert requires_payment_confirmation({"command": CARD_COMMAND, "description": MCP_DESCRIPTION})


@pytest.mark.parametrize(("tool", "command", "description"), [
    ("mcp_notion_update_page", MCP_COMMAND + '{"title": "결제 확인"}', MCP_DESCRIPTION),
    ("terminal", "echo '카드 입력'", "ordinary"),
])
@async_test
async def test_ordinary_request_with_payment_words_can_be_allowed(hermes_home, tool, command, description):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        fake.script("mira", Approval(tool_name=tool, command=command, description=description,
                                     pattern_key=description), Complete())
        await ok_message(env, tid, text="test", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        assert (item["command"], item["choices"]) == (command, ["allow_once", "allow_always_topic", "deny"])
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"}))
        await env.idle()
        assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["once"]


@pytest.mark.parametrize("payment", [
    {"tool_name": "browser_vault", "command": CARD_COMMAND, "description": CARD_DESCRIPTION, "pattern_key": CARD_DESCRIPTION},
    {"tool_name": "browser_vault"}, {"tool_name": "browser_vault", "pattern_key": "vault-payment"},
    {"pattern_key": CARD_DESCRIPTION},
], ids=["card", "tool", "consent", "pattern"])
@async_test
async def test_agent_wide_grant_never_covers_a_payment(hermes_home, payment):
    """'이 직원은 항상'으로 허용한 연결 도구의 문구를 그대로 달고 와도 결제 단서가 있으면 사람에게 묻고 그 버튼도 주지 않는다."""
    from hejo_app import agent_grants
    from hejo_app.approval_text import McpRequest

    ordinary = {"tool_name": "mcp_notion_update_page", "command": MCP_COMMAND + "{}", "description": MCP_DESCRIPTION,
                "pattern_key": None}
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        store = env.runtime.store
        agent_grants.add(store, "mira", McpRequest("notion", "update-page"))
        # 앞의 일반 요청은 이 허용으로 자동 응답된다. 그래서 뒤의 결제가 멈추는 까닭은 결제 단서뿐이다.
        fake.script("mira", Approval(request_id="ordinary", **ordinary),
                    Approval(request_id="card", **(ordinary | payment)), Complete())
        await ok_message(env, tid, text="test", to=["mira"])
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM pending WHERE hermes_request_id='card'") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        assert item["choices"] == ["allow_once", "deny"] and "agent_grant" not in item

        path = f"/pending/{item['id']}/respond"
        response = await env.post(path, {"choice": "allow_always_topic", "scope": "agent"})
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert store.scalar("SELECT state FROM pending WHERE hermes_request_id='card'") == "pending"
        assert store.scalar("SELECT COUNT(*) FROM agent_grants") == 1
        assert store.scalar("SELECT COUNT(*) FROM topic_grants") == 0
        await env.ok(await env.post(path, {"choice": "deny"}))
        await env.idle()
        assert [(call["request_id"], call["choice"]) for call in fake.calls_of("respond_approval")] == [
            ("ordinary", "once"), ("card", "deny")]


@pytest.mark.parametrize("existing_grant", [False, True])
@async_test
async def test_payment_refuses_unsigned_choices_and_still_accepts_deny(hermes_home, existing_grant):
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("atlas",), lead="atlas")
        store = env.runtime.store
        if existing_grant:
            store.run("INSERT INTO topic_grants(topic_id, pattern_key, created_at) VALUES (?, ?, ?)",
                      (tid, "shared", store.now_ts()))
        fake.script("atlas", Approval(request_id="card", tool_name=None, pattern_key="shared",
                                      command="Fill payment card SAMPLE_ALIAS", description="SAMPLE_ALIAS"), Complete())
        await ok_message(env, tid, text="입력 요청", to=["atlas"])
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM pending") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        assert item["choices"] == ["allow_once", "deny"]
        assert "SAMPLE_ALIAS" not in store.scalar("SELECT payload FROM pending")
        event = store.scalar("SELECT data FROM events WHERE type='approval.requested'")
        assert event and "SAMPLE_ALIAS" not in event

        path = f"/pending/{item['id']}/respond"
        for choice in ("allow_once", "allow_always_topic"):
            response = await env.post(path, {"choice": choice})
            assert response.status_code == 400
            error = response.json()["error"]
            assert error["code"] == "invalid_request"
            assert error["message"] == "결제 승인은 HEJO를 업데이트한 뒤 헤드 대화창에서 진행해 주세요."
            assert store.scalar("SELECT state FROM pending") == "pending"
            assert store.scalar("SELECT COUNT(*) FROM topic_grants") == int(existing_grant)
            assert fake.calls_of("respond_approval") == []

        await env.ok(await env.post(path, {"choice": "deny"}))
        await env.idle()
        repeat = await env.post(path, {"choice": "allow_once"})
        assert repeat.status_code == 409 and repeat.json()["error"]["code"] == "already_resolved"
        assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["deny"]


@pytest.mark.parametrize("choice", ["allow_once", "allow_always_topic"])
@async_test
async def test_payment_reclassification_before_claim_blocks_stale_choice(hermes_home, monkeypatch, choice):
    import json

    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        fake.script("mira", Approval(), Complete())
        await ok_message(env, tid, text="test", to=["mira"])
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM pending") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        assert choice in item["choices"]
        path = f"/pending/{item['id']}/respond"
        run = store.run

        def restrict_before_claim(sql, params=()):
            if sql.startswith("UPDATE pending SET state = 'resolved'"):
                restricted = dict(tool_name="browser_vault", pattern_key="vault-payment",
                                  command="", description="", offers=["once", "deny"])
                run("UPDATE pending SET payload=? WHERE id=?", (json.dumps(restricted), item["id"]))
            return run(sql, params)

        with monkeypatch.context() as patch:
            patch.setattr(store, "run", restrict_before_claim)
            response = await env.post(path, {"choice": choice})
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_request"
        assert store.scalar("SELECT state FROM pending") == "pending"
        assert not store.scalar("SELECT COUNT(*) FROM topic_grants")
        assert not fake.calls_of("respond_approval")
        await env.ok(await env.post(path, {"choice": "deny"}))
        await env.idle()
        assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["deny"]


@async_test
async def test_late_payment_hint_during_failed_deny_prevents_reopening(hermes_home, monkeypatch):
    import asyncio
    from threading import Event

    fake = FakeHermes.with_team()
    run_turn, deliver = fake.run_turn, fake.respond_approval
    sending, restricted = Event(), Event()

    async def replay(request):
        async for event in run_turn(request):
            yield event
            if event["type"] == "approval":
                assert await asyncio.to_thread(sending.wait, 3)
                yield dict(event, surface="vault-payment")
                restricted.set()

    def lose_response(*args):
        sending.set()
        assert restricted.wait(5)
        deliver(*args)
        raise HermesError("응답 손실")

    monkeypatch.setattr(fake, "run_turn", replay)
    monkeypatch.setattr(fake, "respond_approval", lose_response)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        fake.script("mira", Approval(), Complete())
        await ok_message(env, tid, text="test", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        path = f"/pending/{item['id']}/respond"
        assert (await env.post(path, {"choice": "deny"})).status_code == 502
        assert (await env.post(path, {"choice": "allow_once"})).status_code == 409
        await env.idle()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM pending") == 1
        assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["deny"]


@async_test
async def test_lost_deny_response_never_reopens_payment(hermes_home, monkeypatch):
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    deliver = fake.respond_approval

    def lose_response(*args):
        deliver(*args)
        raise HermesError("응답 손실")

    monkeypatch.setattr(fake, "respond_approval", lose_response)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("atlas",), lead="atlas")
        fake.script("atlas", Approval(tool_name="browser_vault"), Complete())
        await ok_message(env, tid, text="카드 입력 요청", to=["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending") == 1)
        (item,) = (await env.ok(await env.get("/pending", topic_id=tid)))["items"]
        path = f"/pending/{item['id']}/respond"
        assert (await env.post(path, {"choice": "deny"})).status_code == 502
        await env.idle()
        assert (await env.post(path, {"choice": "deny"})).status_code == 409
        assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["deny"]


@pytest.mark.parametrize("hint", [{"action": "payment.use"}, {"surface": "ＶＡＵＬＴ-PAYMENT"}])
@async_test
async def test_raw_gateway_restriction_survives_translation(fake_gateway, gateway_pool, monkeypatch, hint):
    import asyncio
    from fake_gateway import Approve, Complete as End
    from hejo_app.adapter import GatewayRunner
    from hejo_app.runner import TurnRequest
    from test_hermes_gateway import _open, _collect

    original = fake_gateway._emit

    async def emit(session, kind, payload, **options):
        if kind == "approval.request":
            payload = payload | hint
        await original(session, kind, payload, **options)

    monkeypatch.setattr(fake_gateway, "_emit", emit)
    runner = GatewayRunner(gateway_pool)
    ref = await asyncio.to_thread(_open, runner)
    fake_gateway.script("mira", Approve("sample"), End())

    async def reject(event):
        if event["type"] == "approval":
            assert requires_payment_confirmation(event)
            await asyncio.to_thread(runner.respond_approval, ref, event["request_id"], "deny")

    events = await _collect(runner, TurnRequest(ref, "dlv_1", "test"), reject)
    assert sum(event["type"] == "approval" for event in events) == 1
    assert [call["choice"] for call in fake_gateway.calls_of("approval.respond")] == ["deny"]


@pytest.mark.parametrize("name", ["browser_vault", "ＢＲＯＷＳＥＲ＿ＶＡＵＬＴ", "vault-payment"])
@async_test
async def test_browser_vault_context_is_never_persisted(hermes_home, name):
    from fake_hermes import ToolStart, ToolEnd
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("mira",), lead="mira")
        fake.script("mira", ToolStart("call", name, context="SAMPLE_ALIAS"),
                    ToolEnd("call", name), Complete())
        await ok_message(env, tid, text="test", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities") > 0)
        assert not env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities WHERE context IS NOT NULL")
        assert not env.runtime.store.scalar("SELECT COUNT(*) FROM events WHERE data LIKE '%SAMPLE_ALIAS%'")
