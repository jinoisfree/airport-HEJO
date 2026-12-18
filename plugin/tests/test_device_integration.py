"""Delivery ownership and cancellation through the same API the client uses."""

import asyncio
import json
import secrets

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, new_topic, wait_for
from hejo_app.gateway_frames import FrameTranslator


def test_device_context_does_not_enter_activity_events():
    event = {"method": "event", "params": {"type": "tool.start", "payload": {
        "name": "hejo_device", "context": "private-context", "args": {"text": "private-content"}}}}
    result = FrameTranslator().translate(event)
    assert result[0]["name"] == "hejo_device"
    assert "private" not in json.dumps(result)


@async_test
async def test_device_binding_must_be_complete_and_versioned(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        channel = secrets.token_hex(32)
        for fields in [
            dict(device_workspace="auto", device_version=2),
            dict(device_channel=channel, device_workspace="desktop"),
            dict(device_channel=channel, device_version=2),
            dict(device_channel=channel, device_version=2.0, device_workspace="auto"),
            dict(device_channel=channel, device_version=2, device_workspace="unsupported"),
        ]:
            response = await env.post(f"/topics/{topic}/messages", dict(text="test", to=["mira"], **fields))
            assert response.status_code == 400
            assert channel not in response.text
        assert not env.fake.calls_of("run_turn")


@async_test
async def test_retired_window_exchange_rejects_old_actions(hermes_home):
    async with make_env(hermes_home) as env:
        channel = secrets.token_hex(32)
        for action in ("approve", "deny", "stop", "frame", "unsubscribe"):
            body = dict(channel=channel, action=action, id="old-request")
            if action in ("frame", "unsubscribe"):
                body["subscription"] = 1
            response = await env.post("/device", body)
            assert response.status_code == 400
            assert channel not in response.text
            assert "old-request" not in response.text
        for mode in ("auto", "isolated", "desktop"):
            poll = dict(channel=channel, action="poll", profiles=["mira"], workspace=mode)
            assert await env.ok(await env.post("/device", poll)) == {
                "device_version": 2, "active_ids": [], "request": None,
            }


@async_test
async def test_old_isolated_message_never_reaches_desktop(hermes_home, finance_tools):
    async with make_env(hermes_home) as env:
        handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
        _, topic = await new_topic(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete(text="done"))
        channel = secrets.token_hex(32)
        try:
            body = dict(text="test", to=["mira"], device_channel=channel,
                        device_version=2, device_workspace="isolated")
            await env.ok(await env.post(f"/topics/{topic}/messages", body), 201)
            await wait_for(lambda: bool(env.fake.calls_of("run_turn")))
            sid = env.fake.calls_of("run_turn")[-1]["session"]
            call = asyncio.create_task(asyncio.to_thread(
                handler, {"op": "observe", "payload": {"app": "sample"}}, session_id=sid))
            async with asyncio.timeout(5):
                while not call.done():
                    poll = dict(channel=channel, action="poll", profiles=["mira"], workspace="desktop")
                    reply = await env.ok(await env.post("/device", poll))
                    assert reply["request"] is None
                    await asyncio.sleep(0.01)
                assert json.loads(await call)["ok"] is False
        finally:
            gate.open()
            await env.post("/device", dict(channel=channel, action="close"))
        await env.idle()


@async_test
async def test_replay_cannot_rebind_and_interrupt_rejects_late_result(hermes_home, finance_tools):
    async with make_env(hermes_home) as env:
        handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
        _, topic = await new_topic(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete(text="완료"))
        source, other = secrets.token_hex(32), secrets.token_hex(32)
        route = f"/topics/{topic}/messages"
        body = {"text": "시각", "to": ["mira"], "client_message_id": "unique", "device_channel": source}
        poll = {"action": "poll", "profiles": ["mira"], "channel": source, "workspace": "auto"}
        try:
            sent = await env.ok(await env.post(route, body), 201)
            assert await env.ok(await env.post(route, dict(body, device_channel=other)), 201) == sent
            assert source not in json.dumps(sent)
            await wait_for(lambda: bool(env.fake.calls_of("run_turn")))
            sid = env.fake.calls_of("run_turn")[-1]["session"]
            call = asyncio.create_task(asyncio.to_thread(
                handler, {"op": "command", "payload": {"name": "date"}}, session_id=sid))
            async with asyncio.timeout(5):
                while True:
                    assert (await env.ok(await env.post("/device", dict(poll, channel=other))))["request"] is None
                    request = (await env.ok(await env.post("/device", poll)))["request"]
                    if request:
                        break
                    await asyncio.sleep(0.01)
            await env.ok(await env.post(f"/topics/{topic}/interrupt", {}))
            assert json.loads(await asyncio.wait_for(call, 2)) == {"ok": False, "error": "cancelled"}
            result = {"action": "result", "id": request["id"], "ok": True, "output": "late",
                      "error": "", "channel": source}
            assert (await env.ok(await env.post("/device", result))) == {"accepted": False}
        finally:
            gate.open()
            await env.post("/device", {"action": "close", "channel": source})
        await env.idle()
