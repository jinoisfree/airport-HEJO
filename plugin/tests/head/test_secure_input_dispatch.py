"""도구 등록과 웹 UI가 각각 검사하는 실패 경계. 실제 프로세스 사이는 test_secure_input_processes."""
import asyncio
import json
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env, wait_for
from hejo_app.head import browser_cdp, secure_input_tool
from hejo_app.head.secure_input import ScreenResult
from hejo_app.head.secure_screen_protocol import ScreenStale, ScreenUnavailable

from .test_acceptance_delegation import HEAD, ask_head, stage


@pytest.mark.parametrize("case", ["delayed", "recover", "changed", "missing", "revoked"])
@async_test
async def test_screen_connection_delay_keeps_one_call_bound_to_original_document(
        hermes_home, monkeypatch, caplog, case):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "인증")
        service = env.runtime.service
        store = service.secure_inputs
        now = store._clock()
        monkeypatch.setattr(store, "_clock", lambda: now)
        binding = ("A" * 32, "B" * 32)
        url = "http://127.0.0.1:9"
        tab = Mock()
        tab.capture.return_value = dict(frame_id="f", origin="https://example.com", width=1, height=1, png="image")
        first = ScreenUnavailable if case == "delayed" else ScreenStale
        changed = Mock()
        changed.capture.side_effect = ScreenStale
        second = changed if case == "changed" else ScreenStale()
        connect = Mock(side_effect=[first("private-marker"), second, tab])
        monkeypatch.setattr(browser_cdp, "DirectTab", connect)
        delivery = env.runtime.store.scalar("SELECT id FROM deliveries WHERE state='running'")
        live = True
        call = asyncio.create_task(asyncio.to_thread(
            secure_input_tool.handle, service, HEAD, session, {"mode": "screen", "label": "인증"},
            delivery_id=delivery, binding=binding, live=lambda: live, cdp_url_for=lambda _: url))
        try:
            await wait_for(lambda: store.list(topic) or call.done())
            [item] = store.list(topic)
            assert not call.done()
            connect.assert_not_called()
            assert service.secure_screens.blocks_preview(HEAD, topic)
            path = "/secure-inputs/" + item["id"]
            env.client.headers["X-Hejo-Control"] = "ab" * 32
            response = await env.get(path + "/screen")
            if case == "delayed":
                assert await env.ok(response) == {"state": "waiting"}
            else:
                assert response.status_code == 409
            assert (await env.get(path + "/screen")).status_code == 409
            assert (await env.post(path + "/screen", {"frame_id": "old", "key": "Enter"})).status_code == 409
            assert connect.call_count == 2 and not tab.apply.called and not changed.apply.called
            assert not call.done() and store.list(topic) == [item]
            if case == "revoked":
                live = False
                assert not store.list(topic)
            elif case in ("changed", "missing"):
                if case == "changed":
                    changed.close.assert_called_once()
                assert (await env.post(path, {"action": "done"})).status_code == 409
                assert not call.done() and store.list(topic) == [item]
                now += 15 if case == "changed" else 300
                assert not store.list(topic)
                assert (await env.post(path, {"action": "done"})).status_code == 404
            else:
                assert (await env.get(path + "/screen")).status_code == 200
                assert not call.done()
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                assert (await env.post(path, {"action": "done"})).status_code == 404
                tab.close.assert_called_once()
            expected = {"changed": "disconnected", "missing": "disconnected", "revoked": "failed"}
            assert json.loads(await asyncio.wait_for(call, 2)) == {"status": expected.get(case, "done")}
            assert not store.list(topic)
            assert all(c.args[:2] == (url, binding) for c in connect.call_args_list)
            assert not service.secure_screens.blocks_preview(HEAD, topic)
        finally:
            live = False
            store.list(topic)
            gate.open()
            await env.idle()
            assert "private-marker" not in caplog.text


@pytest.mark.parametrize("failure, code", [
    ("profile", "identity"), ("home", "identity"), ("no_session", "session_missing"),
    ("arguments", "arguments"), ("exception", None),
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
    assert json.loads(result) == {"status": "unconfirmed" if failure == "exception" else "failed"}
    assert relay.call_count == int(failure == "exception")
    expected = [(f"hejo_secure_input failed: {code}", None)] if code else []
    assert [(r.getMessage(), r.exc_info) for r in caplog.records] == expected


@pytest.mark.parametrize("reply", [
    '{"status":"entered","length":2,"value":"sample-private"}',
    '{"status":"entered"}', '{"status":"entered","length":13}',
    '{"status":"failed","status":"entered","length":1}', "sample-private", None,
])
def test_tool_does_not_pass_through_an_unexpected_relay_reply(finance_tools, caplog, monkeypatch, reply):
    tool = finance_tools.context(HEAD).tools["hejo_secure_input"]
    relay = Mock(return_value=reply)
    monkeypatch.setattr(finance_tools.module.hejo_app.head.secure_input_ipc, "request", relay)
    caplog.clear()
    result = tool["handler"]({"mode": "keypad", "label": "인증"}, session_id="session")
    assert relay.call_count == 1
    assert json.loads(result) == {"status": "unconfirmed"}
    assert not caplog.records


@pytest.mark.parametrize("args, reply, expected", [
    ({"mode": "wait", "label": "승인"}, '{"status":"done"}', {"status": "done"}),
    ({"mode": "wait", "label": "QR", "show": "#qr"}, '{"status":"done"}', {"status": "done"}),
    ({"mode": "wait", "label": "승인"}, '{"status":"cancelled"}', {"status": "cancelled"}),
    ({"mode": "wait", "label": "승인"}, '{"status":"disconnected"}', {"status": "unconfirmed"}),
    ({"mode": "wait", "label": "승인"}, '{"status":"entered","length":1}', {"status": "unconfirmed"}),
    ({"mode": "wait", "label": "승인"}, '{"status":"done","length":1}', {"status": "unconfirmed"}),
    ({"mode": "text", "label": "인증"}, '{"status":"done"}', {"status": "unconfirmed"}),
    ({"mode": "keypad", "label": "결제"}, '{"status":"done"}', {"status": "unconfirmed"}),
])
def test_result_without_redirection_matches_requested_mode(finance_tools, monkeypatch, args, reply, expected):
    tool = finance_tools.context(HEAD).tools["hejo_secure_input"]
    relay = Mock(return_value=reply)
    monkeypatch.setattr(finance_tools.module.hejo_app.head.secure_input_ipc, "request", relay)
    assert json.loads(tool["handler"](dict(args), session_id="session")) == expected
    assert relay.call_args.args[-1] == args


@pytest.mark.parametrize("mode", ["text", "keypad"])
@pytest.mark.parametrize("reply, expected", [
    ('{"status":"done"}', "done"),
    ('{"status":"disconnected"}', "disconnected"),
    ('{"status":"entered","length":1}', "unconfirmed"),
    ('{"status":"done","length":1}', "unconfirmed"),
])
def test_redirected_reply_uses_screen_rules(mode, reply, expected):
    relay = Mock(return_value=ScreenResult(reply))
    handler = secure_input_tool.make_handler(Mock(profile_name=HEAD), lambda: HEAD, relay)
    args = {"mode": mode, "label": "결제"}
    assert json.loads(handler(args, session_id="session")) == {"status": expected}
    relay.assert_called_once_with(HEAD, "session", args)


@pytest.mark.parametrize("args", [{"mode": "text", "label": "인증", "show": "#qr"}, {"mode": "wait", "label": "승인", "show": ""},
                                  {"mode": "picture", "label": "결제"}])
def test_registered_tool_refuses_show_outside_wait(finance_tools, monkeypatch, args):
    tool = finance_tools.context(HEAD).tools["hejo_secure_input"]
    relay = Mock(return_value='{"status":"done"}')
    monkeypatch.setattr(finance_tools.module.hejo_app.head.secure_input_ipc, "request", relay)
    assert json.loads(tool["handler"](args, session_id="session")) == {"status": "failed"}
    assert not relay.called


@pytest.mark.parametrize("failure, code", [
    ("unknown_session", "session"), ("delivery", "session"), ("no_cdp", "cdp"),
    ("no_focus", "focus"), ("focus_error", "focus"), ("screen_no_cdp", "cdp"), ("screen_no_tab", "binding"),
])
@async_test
async def test_dashboard_failure_boundary(hermes_home, monkeypatch, caplog, failure, code):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "기존 문자 카드 사용")
        try:
            delivery = env.runtime.store.scalar("SELECT id FROM deliveries WHERE state='running'")
            url = Mock(return_value=None if code == "cdp" else "http://127.0.0.1:9")
            mode = "screen" if failure.startswith("screen_") else "text"
            snapshot = AsyncMock(return_value=None)
            if failure == "focus_error":
                snapshot.side_effect = ValueError("민감한 예외 표식")
            monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
            caplog.clear()
            result = await asyncio.to_thread(
                secure_input_tool.handle, env.runtime.service, HEAD,
                session + "-other" if failure == "unknown_session" else session, {"mode": mode, "label": "인증"},
                delivery_id="other" if failure == "delivery" else delivery, live=lambda: True, cdp_url_for=url,
                binding=("", "") if code == "binding" else ("A" * 32, "B" * 32))
            assert json.loads(result) == {"status": "failed"}
            records = [record for record in caplog.records if record.name == "hejo_app"]
            assert [(r.getMessage(), r.exc_info) for r in records] == [(f"hejo_secure_input failed: {code}", None)]
            assert env.runtime.service.secure_inputs.list(topic) == []
            assert url.call_count == int(code not in ("session", "binding"))
            assert snapshot.await_count == int(code == "focus")
            if code == "focus":
                assert snapshot.await_args.kwargs["binding"] == ("A" * 32, "B" * 32)
        finally:
            gate.open()
        await env.idle()


@pytest.mark.parametrize("phase, expected", [
    ("waiting", {"status": "failed"}),
    ("busy", {"status": "unconfirmed"}),
    ("done", {"status": "entered", "length": 2}),
])
@async_test
async def test_wait_failure_closes_card_without_rewriting_finished_result(
        hermes_home, monkeypatch, caplog, phase, expected):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "기존 문자 카드 사용")
        service = env.runtime.service
        store = service.secure_inputs
        requests = []

        def interrupted(request):
            requests.append(request)
            if phase != "waiting":
                store.claim(request.id)
            if phase == "done":
                store.finish(request, "entered", 2)
            raise ConnectionError("민감한 예외 표식")

        monkeypatch.setattr(store, "wait", interrupted)
        monkeypatch.setattr(browser_cdp, "focus_snapshot", AsyncMock(return_value=Mock(origin="https://example.com")))
        try:
            delivery = env.runtime.store.scalar("SELECT id FROM deliveries WHERE state='running'")
            result = await asyncio.to_thread(
                secure_input_tool.handle, service, HEAD, session, {"mode": "text", "label": "인증"},
                delivery_id=delivery, binding=("A" * 32, "B" * 32), live=lambda: True,
                cdp_url_for=lambda _: "http://127.0.0.1:9")
            assert json.loads(result) == expected
            assert len(requests) == 1 and requests[0].result() == expected
            assert requests[0].done.is_set() and not store.list(topic)
            assert "민감한 예외 표식" not in caplog.text
        finally:
            gate.open()
        await env.idle()
