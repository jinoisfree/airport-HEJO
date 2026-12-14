"""공개 금융 API에서 미리보기와 외부 전송 경계를 함께 검사한다."""

import json
from unittest.mock import MagicMock

import pytest

from harness import async_test, make_env
from hejo_app import finance_ai, finance_ai_provider
from hejo_app.runner import ModelRef
from test_finance_chat_integration import invalid
from test_finance_integration import command, select


PREVIEW = dict(action="chat_preview", revision="1", month="2026-01", request_id="preview-1",
               text="내 예산 잔액을 알려줘")


@pytest.fixture
def calls(monkeypatch):
    sent = []

    async def capture(provider, model, payload, *, before_send):
        assert await before_send()
        sent.append((provider, model, payload))
        return "모의 분석입니다."

    monkeypatch.setattr(finance_ai_provider, "readiness", lambda provider, model: "ready")
    monkeypatch.setattr(finance_ai_provider, "analyze", capture)
    return sent


async def setup(env):
    env.fake.main_models["nova"] = ModelRef("example-provider", "example-model")
    await command(env, "chat_assign", revision="0", profile="nova")
    await command(env, "budget", month="2026-01", amount="75300")


def confirm(preview):
    return dict(PREVIEW, action="chat_analyze", digest=preview["digest"], consent="true")


@pytest.mark.parametrize("changed", [False, True])
@async_test
async def test_serialized_request_rechecks_after_connect(hermes_home, monkeypatch, changed):
    import asyncio
    loop = asyncio.get_running_loop()
    connection = MagicMock()
    monkeypatch.setattr(finance_ai_provider.http.client, "HTTPSConnection", connection)
    monkeypatch.setenv("HEJO_FINANCE_OPENAI_API_KEY", "example")
    async with make_env(hermes_home) as env:
        await setup(env)
        env.fake.main_models["nova"] = ModelRef("openai", "gpt-4o-mini")
        preview, = await command(env, **PREVIEW)
        conn = connection.return_value
        if changed:
            def update_budget():
                update = command(env, "budget", month="2026-01", amount="85300")
                asyncio.run_coroutine_threadsafe(update, loop).result(timeout=5)
            conn.connect.side_effect = update_budget
            await invalid(env, **confirm(preview))
            conn.connect.assert_called_once()
            conn.request.assert_not_called()
            assert not select(await command(env, "chat_state"), "chat_message")
            return
        reply = conn.getresponse.return_value.__enter__.return_value
        reply.status = 200
        reply.read.return_value = json.dumps(dict(choices=[dict(
            finish_reason="stop", message=dict(role="assistant", content="분석 결과"))])).encode()
        result, = await command(env, **confirm(preview))
        assert result["engine"] == "external"
        conn.request.assert_called_once()
        outgoing = json.loads(conn.request.call_args.args[2])
        assert outgoing["messages"][1:] == [dict(role="user", content=preview["payload"])]
        assert "tools" not in outgoing and not env.fake.sessions


@async_test
async def test_only_previewed_data_sent_once(hermes_home, calls, caplog):
    async with make_env(hermes_home) as env:
        await setup(env)
        before = await command(env, "snapshot", month="2026-01")
        caps, = await command(env, "chat_capabilities", revision="1")
        assert caps["model"] == "example-model" and caps["ready"] == "true"
        preview, = await command(env, **PREVIEW)
        request = confirm(preview)
        assert not calls
        await invalid(env, **dict(request, consent="false"))
        assert not calls
        result, = await command(env, **request)
        assert result == dict(type="chat_result", engine="external", reason="ok")
        duplicate, = await command(env, **request)
        assert duplicate["reason"] == "duplicate"
        assert calls == [("example-provider", "example-model", preview["payload"])]
        assert json.loads(preview["payload"])["months"][0]["budget"] == "75300"
        for secret in (PREVIEW["text"], "nova", "preview-1", request["digest"]):
            assert secret not in preview["payload"]
        assert PREVIEW["text"] not in caplog.text and preview["payload"] not in caplog.text
        rows = select(await command(env, "chat_state"), "chat_message")
        assert len(rows) == 2 and "모의 분석입니다." in rows[-1]["text"]
        assert not env.fake.sessions
        assert before == await command(env, "snapshot", month="2026-01")


@pytest.mark.parametrize("change", ["data", "model", "month", "id", "question", "expired", "restart", "revoke"])
@async_test
async def test_reject_changed_preview(hermes_home, calls, change, monkeypatch):
    async with make_env(hermes_home) as env:
        await setup(env)
        preview, = await command(env, **PREVIEW)
        request = confirm(preview)
        if change == "data":
            await command(env, "budget", month="2026-01", amount="85300")
        elif change == "model":
            env.fake.main_models["nova"] = ModelRef("example-provider", "different")
        elif change == "month":
            request["month"] = "2026-02"
        elif change == "id":
            request["request_id"] = "other"
        elif change == "question":
            request["text"] = "예산 잔액은?"
        elif change == "expired":
            monkeypatch.setattr(finance_ai, "_TTL", 0)
        elif change == "restart":
            monkeypatch.setattr(finance_ai, "_PREVIEW_KEY", bytes(32))
        else:
            await command(env, "chat_consent", revision="1", consent="false")
        await invalid(env, **request)
        assert not calls and not select(await command(env, "chat_state"), "chat_message")
