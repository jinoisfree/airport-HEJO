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
