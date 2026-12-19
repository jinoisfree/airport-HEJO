"""등록된 보안 입력 도구부터 카드까지. 실패 원인은 대역의 호출 경계로만 구분한다."""

import asyncio
import json
import sys
from unittest.mock import AsyncMock, Mock

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, new_topic, send, wait_for
from hejo_app import runtime
from hejo_app.head import browser_cdp

from .test_acceptance_delegation import HEAD, ask_head, stage, turns


@pytest.mark.parametrize("failure, code", [
    ("profile", "identity"), ("home", "identity"), ("no_session", "session_missing"),
    ("unknown_session", "session"), ("no_module", "runtime_module"), ("wrong_install", "runtime_install"),
    ("no_runtime", "runtime_missing"), ("foreign_pid", "runtime_owner"), ("no_cdp", "cdp"),
    ("no_focus", "focus"), ("focus_error", "focus"),
])
@async_test
async def test_registered_tool_failure_boundary(hermes_home, finance_tools, monkeypatch, caplog, failure, code):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "인증 준비")
        try:
            ctx = finance_tools.context(HEAD)
            handler = ctx.tools["hejo_secure_input"]["handler"]
            url = Mock(return_value=None if failure == "no_cdp" else "http://127.0.0.1:9")
            snapshot = AsyncMock(return_value=None)
            if failure == "focus_error":
                snapshot.side_effect = ValueError("민감한 예외 표식")
            monkeypatch.setattr(browser_cdp, "cdp_url_for", url)
            monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
            with monkeypatch.context() as patch:
                if failure == "profile":
                    patch.setattr(ctx, "profile_name", "atlas")
                elif failure == "home":
                    finance_tools.context("atlas")
                elif failure == "no_session":
                    session = None
                elif failure == "unknown_session":
                    session += "-other"
                elif failure == "no_module":
                    patch.delitem(sys.modules, "hejo_app.runtime")
                elif failure == "wrong_install":
                    patch.setattr(runtime, "__file__", __file__)
                elif failure == "no_runtime":
                    patch.setattr(runtime, "_current", None)
                elif failure == "foreign_pid":
                    patch.setattr(env.runtime, "owner_pid", -1)
                caplog.clear()
                result = await asyncio.to_thread(handler, {"mode": "text", "label": "인증 표식"}, session_id=session)
            assert json.loads(result) == {"status": "failed"}
            records = [record for record in caplog.records if record.name == "hejo_app"]
            assert [(r.levelname, r.getMessage(), r.exc_info) for r in records] == [
                ("WARNING", f"hejo_secure_input failed: {code}", None)]
            assert env.runtime.service.secure_inputs.list(topic) == []
            if failure in ("no_cdp", "no_focus", "focus_error"):
                url.assert_called_once_with(HEAD)
            else:
                url.assert_not_called()
            if failure in ("no_focus", "focus_error"):
                snapshot.assert_awaited_once()
                assert snapshot.await_args.kwargs["element"] is True
            else:
                snapshot.assert_not_called()
        finally:
            gate.open()
        await env.idle()


@pytest.mark.parametrize("mode, node", [("text", 42), ("keypad", None)])
@async_test
async def test_registered_tool_card_and_cancel(hermes_home, finance_tools, monkeypatch, caplog, mode, node):
    async with make_env(hermes_home) as env:
        # 공유 게이트웨이의 프로세스 홈은 루트, 요청 범위 홈은 별도 헤드 프로필이다.
        monkeypatch.setattr(sys.modules["hermes_constants"], "get_process_hermes_home", lambda: finance_tools.root)
        env.fake.toolset_configured.update(hejo_head=True, hejo_secure_input=True)
        await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0}))
        _, topic = await new_topic(env, members=("atlas", "mira"), lead="mira")
        gate = Gate()
        env.fake.script("atlas", Wait(gate), Complete(text="중지"))
        store = env.runtime.service.secure_inputs
        try:
            await send(env, topic, "인증 준비", ["atlas"])
            await wait_for(lambda: turns(env, "atlas"))
            session = turns(env, "atlas")[-1]["session"]
            tool = finance_tools.context("atlas").tools["hejo_secure_input"]
            assert tool["toolset"] == tool["schema"]["name"] == "hejo_secure_input"
            url = "http://127.0.0.1:9"
            focus = browser_cdp.Focus(url, "tab", "ws://127.0.0.1:9/tab", "https://example.com", node)
            snapshot = AsyncMock(return_value=focus)
            monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: url)
            monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
            args = {"mode": mode, "label": "인증"}
            caplog.clear()
            task = asyncio.create_task(asyncio.to_thread(tool["handler"], args, session_id=session))
            await wait_for(lambda: task.done() or store.list(topic))
            [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
            assert item["mode"] == mode and item["origin"] == "https://example.com"
            snapshot.assert_awaited_once()
            assert snapshot.await_args.kwargs["element"] is (mode == "text")
            await env.ok(await env.post(f"/secure-inputs/{item['id']}/cancel", {}))
            assert json.loads(await asyncio.wait_for(task, 2)) == {"status": "cancelled"}
            assert not any("hejo_secure_input" in r.getMessage() for r in caplog.records)
            assert store.list(topic) == []
        finally:
            for item in store.list(topic):
                store.cancel(item["id"])
            gate.open()
        await env.idle()
