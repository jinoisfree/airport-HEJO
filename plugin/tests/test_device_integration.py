"""Delivery ownership and cancellation through the same API the client uses."""

import asyncio
import json
import secrets
from threading import Event

import pytest

from fake_hermes import Complete, Delta, Gate, Wait
from harness import async_test, make_env, new_topic, wait_for
from hejo_app import runtime
from hejo_app.gateway_frames import FrameTranslator
from stage6_util import delivery_state, ok_message, wait_running


@pytest.mark.parametrize("mode,running,recipients,bound", [
    ("steer", False, ["mira"], ["mira"]),
    ("steer", True, ["mira"], []),
    ("steer", True, ["mira", "atlas"], ["atlas"]),
    ("queue", True, ["mira", "atlas"], ["mira", "atlas"]),
])
@async_test
async def test_channel_follows_new_deliveries(hermes_home, monkeypatch, mode, running, recipients, bound):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        gate = Gate()
        try:
            if running:
                env.fake.script("mira", Delta("앞"), Wait(gate), Complete())
                first = await ok_message(env, topic, text="먼저", to=["mira"])
                await wait_running(env, first["deliveries"][0]["id"])
            calls = []
            monkeypatch.setattr(env.runtime.engine.devices, "bind", lambda *args: calls.append(args))
            channel = secrets.token_hex(32)
            body = dict(text="다음", to=recipients, mode=mode, client_message_id="one-send",
                        device_channel=channel, device_version=2, device_workspace="auto")
            sent = await ok_message(env, topic, **body)
            expected = [(row["id"], topic, row["recipient_profile"], channel, "auto")
                        for row in sent["deliveries"] if row["recipient_profile"] in bound]
            assert len(expected) == len(bound)
            assert calls == expected
            body["device_channel"] = secrets.token_hex(32)
            assert await ok_message(env, topic, **body) == sent
            assert calls == expected
        finally:
            gate.open()
        await env.idle()


def channel_options(channel, workspace="auto"):
    return dict(device_channel=channel, device_version=2, device_workspace=workspace)


@pytest.mark.parametrize("writer", ["system", "head", None])
@async_test
async def test_channel_requires_a_direct_sender(hermes_home, writer):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        result = env.runtime.service.send_message(
            topic, dict(text="자동 글", to=["mira"]), device_channel=secrets.token_hex(32),
            device_workspace="auto", written_by=writer)
        assert result["deliveries"][0]["id"] not in env.runtime.engine.devices._bindings
        await env.idle()


@pytest.mark.parametrize("origin", ["schedule", "notification", "head", None, "head_relay", "head_wake", "follow_up_of"])
@async_test
async def test_direct_steer_connects_mac_even_on_automatic_turn(hermes_home, origin, finance_tools, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        store, broker = env.runtime.store, env.runtime.engine.devices
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete())
        first = await ok_message(env, topic, text="먼저", to=["mira"])
        primary = first["deliveries"][0]["id"]
        await wait_running(env, primary)
        # 깨우기, 보고와 후속 답은 원래 사용자의 메시지 번호를 가리킬 수도 있다.
        special = origin in ("head_relay", "head_wake", "follow_up_of")
        try:
            if special:
                store.run(f"UPDATE deliveries SET {origin}=? WHERE id=?", ("auto", primary))
            else:
                writer = "system" if origin in ("schedule", "notification") else origin
                store.run("UPDATE messages SET written_by=? WHERE id=?", (writer, first["message"]["id"]))
            opts = channel_options(secrets.token_hex(32))
            handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
            sid = env.fake.calls_of("run_turn")[-1]["session"]
            if origin == "head_wake":
                monkeypatch.setattr("hejo_app.runtime._wake_status", lambda *_: True)
                assert runtime.tool_guard("mira", sid, "hejo_device")["action"] == "block"
            args = {"op": "command", "payload": {"name": "date"}}
            assert not json.loads(await asyncio.to_thread(handler, args, session_id=sid))["ok"]
            sent = await ok_message(env, topic, text="내 맥", to=["mira"], mode="steer", **opts)
            row = sent["deliveries"][0]
            assert row["state"] == "running"
            await wait_for(lambda: primary in broker._bindings)
            assert broker._bindings[primary].channel == opts["device_channel"]
            plain = await ok_message(env, topic, text="채널 없음", to=["mira"], mode="steer")
            assert plain["deliveries"][0]["state"] == "running"
            await wait_for(lambda: len(env.fake.calls_of("steer")) == 2)
            assert broker._bindings[primary].channel == opts["device_channel"]
            channel = opts["device_channel"]
            assert runtime.tool_guard("mira", sid, "hejo_device") is None
            if origin == "head_wake":
                assert runtime.tool_guard("mira", sid, "hejo_vault_request")["action"] == "block"
            poll = dict(action="poll", profiles=["mira"], channel=channel, workspace="auto")
            call = asyncio.create_task(asyncio.to_thread(handler, args, session_id=sid))
            async with asyncio.timeout(5):
                while not (request := (await env.ok(await env.post("/device", poll)))["request"]):
                    assert not call.done(), call.result()
                    await asyncio.sleep(0.01)
            assert request["delivery_id"] == primary
            await env.ok(await env.post("/device", dict(action="result", channel=channel,
                                                       id=request["id"], ok=True, output="mock", error="")))
            assert json.loads(await call)["ok"]
            await env.ok(await env.post("/device", dict(poll, profiles=[])))
            assert not json.loads(await asyncio.to_thread(handler, args, session_id=sid))["ok"]
            if origin == "head_wake":
                assert runtime.tool_guard("mira", sid, "hejo_device")["action"] == "block"
        finally:
            if special:
                store.run(f"UPDATE deliveries SET {origin}=NULL WHERE id=?", (primary,))
            gate.open()
        await env.idle()


@pytest.mark.parametrize("change", ["same", "other", "reconnected", "revoked"])
@async_test
async def test_direct_steer_uses_current_mac_even_after_reconnection(hermes_home, change):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        broker = env.runtime.engine.devices
        old, new = secrets.token_hex(32), secrets.token_hex(32)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete())
        first = await ok_message(env, topic, text="먼저", to=["mira"], **channel_options(old))
        primary = first["deliveries"][0]["id"]
        await wait_running(env, primary)
        try:
            if change == "reconnected":
                await env.ok(await env.post("/device", dict(action="close", channel=old)))
            if change == "revoked":
                await env.ok(await env.post("/device", dict(action="poll", channel=old, profiles=[], workspace="auto")))
            channel = old if change == "same" else new
            sent = await ok_message(env, topic, text="다음", to=["mira"], mode="steer", **channel_options(channel))
            row = sent["deliveries"][0]
            assert row["state"] == "running"
            await wait_for(lambda: row["id"] in env.runtime.engine._steer_accepted)
            assert broker._bindings[primary].channel == channel
            assert row["id"] not in broker._bindings
        finally:
            gate.open()
        await env.idle()


@async_test
async def test_device_steer_is_per_recipient_and_replay_does_not_change_owner(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        broker = env.runtime.engine.devices
        old, new = secrets.token_hex(32), secrets.token_hex(32)
        gate = Gate()
        try:
            primary = {}
            for profile, options in [("mira", {}), ("atlas", channel_options(old))]:
                env.fake.script(profile, Wait(gate), Complete())
                first = await ok_message(env, topic, text="먼저", to=[profile], **options)
                primary[profile] = first["deliveries"][0]["id"]
                await wait_running(env, primary[profile])
            body = dict(text="내 맥", to=["mira", "atlas"], mode="steer", client_message_id="one")
            sent = await ok_message(env, topic, **body, **channel_options(new))
            rows = {d["recipient_profile"]: d for d in sent["deliveries"]}
            assert rows["mira"]["state"] == "running" and rows["atlas"]["state"] == "running"
            await wait_for(lambda: all(d["id"] in env.runtime.engine._steer_accepted for d in rows.values()))
            assert await ok_message(env, topic, **body, **channel_options(old)) == sent
            assert broker._bindings[primary["mira"]].channel == new
            assert broker._bindings[primary["atlas"]].channel == new
        finally:
            gate.open()
        await env.idle()
        assert not broker._bindings


@pytest.mark.parametrize("reverse", [False, True])
@async_test
async def test_latest_sent_mac_wins_even_if_receipts_reversed(hermes_home, monkeypatch, reverse):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        engine = env.runtime.engine
        broker = engine.devices
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete())
        first = await ok_message(env, topic, text="처음", to=["mira"])
        primary = first["deliveries"][0]["id"]
        await wait_running(env, primary)
        entered, release = [Event(), Event()], [Event(), Event()]
        channels = [secrets.token_hex(32), secrets.token_hex(32)]

        def controlled(session, text, files, sending):
            sending()
            index = int(text)
            entered[index].set()
            assert release[index].wait(10)

        monkeypatch.setattr(env.fake, "steer", controlled)
        try:
            sent = []
            for index, channel in enumerate(channels):
                result = await ok_message(env, topic, text=str(index), to=["mira"], mode="steer",
                                          client_message_id=f"seq-{index}", **channel_options(channel))
                assert result["deliveries"][0]["state"] == "running"
                sent.append(result)
                await wait_for(entered[index].is_set)
            assert primary not in broker._bindings
            for index in ([1, 0] if reverse else [0, 1]):
                release[index].set()
                delivery = sent[index]["deliveries"][0]["id"]
                await wait_for(lambda: delivery in engine._steer_accepted)
                assert broker._bindings[primary].channel == channels[1 if reverse else index]
            replay = await ok_message(env, topic, text="0", to=["mira"], mode="steer",
                                      client_message_id="seq-0", **channel_options(channels[0]))
            assert replay == sent[0]
            assert broker._bindings[primary].channel == channels[1]
        finally:
            for event in release:
                event.set()
            gate.open()
        await env.idle()


@pytest.mark.parametrize("writer", [None, "system", "head"])
@async_test
async def test_indirect_steer_cannot_change_mac(hermes_home, writer):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        gate = Gate()
        first_channel = secrets.token_hex(32)
        env.fake.script("mira", Wait(gate), Complete())
        first = await ok_message(env, topic, text="처음", to=["mira"], **channel_options(first_channel))
        primary = first["deliveries"][0]["id"]
        await wait_running(env, primary)
        try:
            sent = env.runtime.service.send_message(
                topic, dict(text="자동 글", to=["mira"], mode="steer"), written_by=writer,
                device_channel=secrets.token_hex(32), device_workspace="desktop")
            child = sent["deliveries"][0]["id"]
            await wait_for(lambda: child in env.runtime.engine._steer_accepted)
            assert env.runtime.engine.devices._bindings[primary].channel == first_channel
            assert child not in env.runtime.engine.devices._bindings
        finally:
            gate.open()
        await env.idle()


@pytest.mark.parametrize("outcome", ["rollback", "refused", "unknown"])
@async_test
async def test_device_steer_only_binds_after_acceptance(hermes_home, monkeypatch, outcome):
    from hejo_app.runner import HermesError, HermesUnavailable
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        broker, service = env.runtime.engine.devices, env.runtime.service
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete())
        first = await ok_message(env, topic, text="먼저", to=["mira"])
        primary = first["deliveries"][0]["id"]
        await wait_running(env, primary)
        channel = secrets.token_hex(32)
        body = dict(text="추가", to=["mira"], mode="steer")
        try:
            if outcome == "rollback":
                def abort(*args):
                    raise ValueError("rollback")
                monkeypatch.setattr(service, "_message_response", abort)
                with pytest.raises(ValueError, match="rollback"):
                    service.send_message(topic, body, device_channel=channel, device_workspace="auto", written_by="user")
                assert not broker._bindings
                assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE topic_id=?", (topic,)) == 1
            else:
                env.fake.steer_error = HermesError("거절") if outcome == "refused" else HermesUnavailable("미확인")
                sent = await ok_message(env, topic, **body, **channel_options(channel))
                child = sent["deliveries"][0]["id"]
                state = "queued" if outcome == "refused" else "failed"
                await wait_for(lambda: delivery_state(env, child) == state)
                assert primary not in broker._bindings
                if state == "queued":
                    assert broker._bindings[child].channel == channel
                else:
                    assert child not in broker._bindings
        finally:
            gate.open()
        await env.idle()


def test_device_context_does_not_enter_activity_events():
    event = {"method": "event", "params": {"type": "tool.start", "payload": {
        "name": "hejo_device", "context": "private-context", "args": {"text": "private-content"}}}}
    result = FrameTranslator().translate(event)
    assert result[0]["name"] == "hejo_device"
    assert "private" not in json.dumps(result)


@async_test
async def test_wake_followup_lookup_failure_blocks_even_accepted_mac(hermes_home, monkeypatch):
    import sqlite3

    from head.test_acceptance_proactive import HEAD, remember, stage, wake_turns, wakes
    from test_follow_up import follow_rows, row_made

    def busy(*args):
        raise sqlite3.OperationalError("busy")

    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        rt = env.runtime
        runtime.mark_guard(HEAD)
        remember(rt, project, topic, "확인")
        wake, follow, ordinary = Gate(), Gate(), Gate()
        env.fake.script(HEAD, Wait(wake), Complete(text="답"))
        rt.head.reminders.tick()
        try:
            await wait_for(lambda: bool(wake_turns(env)))
            sid = wake_turns(env)[0]["session"]
            topic = wakes(rt)[0]["topic_id"]
            wake.open()
            await env.idle()
            env.fake.auto_turn(sid, Delta("후속"), Wait(follow), Complete(text="완료"))
            row = await row_made(env)
            await wait_for(lambda: follow_rows(env)[0]["reply_message_id"] is not None)
            await ok_message(env, topic, to=[HEAD], text="맥", mode="steer", **channel_options(secrets.token_hex(32)))
            await wait_for(lambda: rt.engine.devices.has_accepted_channel(row["id"]))
            assert runtime.tool_guard(HEAD, sid, "hejo_device") is None
            monkeypatch.setattr(rt.head.mem, "wake_turn", busy)
            for tool in ("terminal", "hejo_device"):
                assert runtime.tool_guard(HEAD, sid, tool)["action"] == "block"
            args = {"op": "command", "payload": {"name": "date"}}
            with monkeypatch.context() as patch:
                patch.setattr(rt.engine.devices, "dispatch", lambda *_: pytest.fail("기기 요청이 나갔다"))
                assert not json.loads(runtime.dispatch_device(HEAD, sid, args))["ok"]
                patch.setattr(rt.store, "executing_turn_of", busy)
                assert runtime.tool_guard(HEAD, sid, "terminal")["action"] == "block"
                assert not json.loads(runtime.dispatch_device(HEAD, sid, args))["ok"]
            follow.open()
            await env.idle()
            env.fake.script(HEAD, Wait(ordinary), Complete(text="일반"))
            sent = await ok_message(env, topic, to=[HEAD], text="직접 쓴 글")
            await wait_running(env, sent["deliveries"][0]["id"])
            assert env.fake.calls_of("run_turn")[-1]["session"] == sid
            assert runtime.tool_guard(HEAD, sid, "terminal") is None
            monkeypatch.undo()
            assert runtime.tool_guard(HEAD, sid, "terminal") is None
        finally:
            wake.open()
            follow.open()
            ordinary.open()
        await env.idle()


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
