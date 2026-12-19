"""도구 등록과 웹 UI가 각각 검사하는 실패 경계. 실제 프로세스 사이는 test_secure_input_processes."""
import asyncio
import json
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp, secure_input_tool

from .test_acceptance_delegation import HEAD, ask_head, stage


@pytest.mark.parametrize("failure, code", [
    ("profile", "identity"), ("home", "identity"), ("no_session", "session_missing"),
    ("arguments", "arguments"), ("exception", "relay"),
])
def test_registered_tool_checks_identity_before_local_request(finance_tools, caplog, monkeypatch, failure, code):
    ctx = finance_tools.context(HEAD)
    tool = ctx.tools["hejo_secure_input"]
    assert tool["toolset"] == tool["schema"]["name"] == "hejo_secure_input"
    relay = Mock(side_effect=ValueError("민감한 예외 표식"))
    monkeypatch.setattr(finance_tools.module.hejo_app.head.secure_input_ipc, "request", relay)
    if failure == "profile":
        ctx.profile_name = "atlas"
    if failure == "home":
        finance_tools.context("atlas")
    args = {"mode": "text", "label": "인증 표식"}
    if failure == "arguments":
        args["value"] = "민감한 예외 표식"
    caplog.clear()
    result = tool["handler"](args, session_id=None if failure == "no_session" else "session")
    assert json.loads(result) == {"status": "failed"}
    assert relay.call_count == int(failure == "exception")
    assert [(r.getMessage(), r.exc_info) for r in caplog.records] == [(f"hejo_secure_input failed: {code}", None)]


@pytest.mark.parametrize("failure, code", [
    ("unknown_session", "session"), ("delivery", "session"), ("no_cdp", "cdp"),
    ("no_focus", "focus"), ("focus_error", "focus"),
])
@async_test
async def test_dashboard_failure_boundary(hermes_home, monkeypatch, caplog, failure, code):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "인증 준비")
        try:
            delivery = env.runtime.store.scalar("SELECT id FROM deliveries WHERE state='running'")
            url = Mock(return_value=None if failure == "no_cdp" else "http://127.0.0.1:9")
            snapshot = AsyncMock(return_value=None)
            if failure == "focus_error":
                snapshot.side_effect = ValueError("민감한 예외 표식")
            monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
            caplog.clear()
            result = await asyncio.to_thread(
                secure_input_tool.handle, env.runtime.service, HEAD,
                session + "-other" if failure == "unknown_session" else session, {"mode": "text", "label": "인증"},
                delivery_id="other" if failure == "delivery" else delivery, live=lambda: True, cdp_url_for=url)
            assert json.loads(result) == {"status": "failed"}
            records = [record for record in caplog.records if record.name == "hejo_app"]
            assert [(r.getMessage(), r.exc_info) for r in records] == [(f"hejo_secure_input failed: {code}", None)]
            assert env.runtime.service.secure_inputs.list(topic) == []
            assert url.call_count == int(code != "session")
            assert snapshot.await_count == int(code == "focus")
        finally:
            gate.open()
        await env.idle()
