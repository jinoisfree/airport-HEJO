"""대시보드와 별개로 불러온 플러그인 루트의 공개 도구를 호출한다."""

import asyncio
import json
import os
import secrets
import sys
from unittest.mock import Mock

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, new_topic, wait_for
from hejo_app import runtime

READ = {"op": "read", "payload": {"path": "example.txt"}}


def test_device_rejects_spoofing_before_dispatch(finance_tools, monkeypatch):
    ctx = finance_tools.context("mira")
    tool = ctx.tools["hejo_device"]
    assert tool["toolset"] == tool["schema"]["name"] == "hejo_device"
    handler = tool["handler"]
    dispatch = Mock()
    monkeypatch.setattr(runtime, "dispatch_device", dispatch)
    denied = {"ok": False, "error": "denied"}
    for bad in [dict(READ, profile="mira"), dict(READ, device="x"), dict(READ, session_id="s"),
                dict(READ, payload={"path": "/absolute.txt"}),
                dict(READ, payload={"path": "a//b"}),
                {"op": "write", "payload": {"path": "a/../out", "text": "x"}},
                dict(READ, payload={"path": "example.txt", "approved": True}),
                {"op": "command", "payload": {"name": "date && pwd"}},
                {"op": "type", "payload": {"app": "test", "text": "abc"}}]:
        assert json.loads(handler(bad, session_id="s")) == denied
    assert json.loads(handler(READ)) == denied
    ctx.profile_name = "atlas"
    assert json.loads(handler(READ, session_id="s")) == denied
    ctx.profile_name = "mira"
    finance_tools.context("atlas")
    assert json.loads(handler(READ, session_id="s")) == denied
    dispatch.assert_not_called()


def test_device_never_opens_a_runtime_or_uses_another_install(finance_tools, monkeypatch):
    handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
    unavailable = {"ok": False, "error": "unavailable"}
    dispatch = Mock()
    monkeypatch.setattr(runtime, "dispatch_device", dispatch)
    with monkeypatch.context() as patch:
        patch.setattr(os, "getpid", lambda: -1)
        assert json.loads(handler(READ, session_id="s")) == unavailable
    monkeypatch.setattr(runtime, "__file__", __file__)
    assert json.loads(handler(READ, session_id="s")) == unavailable
    monkeypatch.delitem(sys.modules, "hejo_app.runtime")
    assert json.loads(handler(READ, session_id="s")) == unavailable
    assert "hejo_app.runtime" not in sys.modules
    dispatch.assert_not_called()


@async_test
async def test_delivery_roundtrip(hermes_home, finance_tools, monkeypatch):
    async with make_env(hermes_home) as env:
        handler = finance_tools.context("mira").tools["hejo_device"]["handler"]
        dispatch = runtime.dispatch_device
        observed = []

        def trace(*args):
            observed.append((os.getpid(), runtime.get_runtime() is env.runtime, args))
            return dispatch(*args)

        monkeypatch.setattr(runtime, "dispatch_device", trace)
        _, topic = await new_topic(env)
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete(text="완료"))
        channel = secrets.token_hex(32)
        poll = {"action": "poll", "channel": channel, "profiles": ["mira"], "workspace": "auto"}
        try:
            await env.ok(await env.post("/device", poll))
            sent = await env.ok(await env.post(f"/topics/{topic}/messages", {
                "text": "읽기", "to": ["mira"], "device_channel": channel}), 201)
            await wait_for(lambda: bool(env.fake.calls_of("run_turn")))
            sid = env.fake.calls_of("run_turn")[-1]["session"]
            unavailable = {"ok": False, "error": "unavailable"}
            assert json.loads(dispatch("atlas", sid, READ)) == unavailable
            assert json.loads(dispatch("mira", sid + "-old", READ)) == unavailable
            with monkeypatch.context() as patch:
                patch.setenv("HEJO_DISABLE_DEVICE", "1")
                assert json.loads(dispatch("mira", sid, READ)) == unavailable
                patch.delenv("HEJO_DISABLE_DEVICE")
                patch.setattr(env.runtime, "owner_pid", -1)
                assert json.loads(dispatch("mira", sid, READ)) == unavailable
            task = asyncio.create_task(asyncio.to_thread(handler, READ, session_id=sid))
            async with asyncio.timeout(5):
                while not (request := (await env.ok(await env.post("/device", poll)))["request"]):
                    assert not task.done()
                    await asyncio.sleep(0.01)
            assert observed == [(os.getpid(), True, ("mira", sid, READ))]
            assert request["delivery_id"] == sent["deliveries"][0]["id"]
            assert request["profile"] == "mira" and request["topic_id"] == topic
            assert request["op"] == READ["op"] and request["payload"] == READ["payload"]
            result = {"action": "result", "channel": channel, "id": request["id"],
                      "ok": True, "output": "읽은 내용", "error": ""}
            assert (await env.ok(await env.post("/device", result)))["accepted"]
            assert json.loads(await asyncio.wait_for(task, 3)) == {"ok": True, "output": "읽은 내용"}
        finally:
            gate.open()
            await env.post("/device", {"action": "close", "channel": channel})
        await env.idle()
        assert json.loads(await asyncio.to_thread(handler, READ, session_id=sid))["ok"] is False
