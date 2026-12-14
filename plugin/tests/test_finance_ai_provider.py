"""금융 모델의 실제 직렬화 경계에서만 HTTPS 연결을 교체한다."""

import asyncio
import json
from unittest.mock import MagicMock

import pytest

from hejo_app import finance_ai_provider as provider


PAYLOAD = '{"months":[{"budget":"5000"}]}'
OPENAI = "HEJO_FINANCE_OPENAI_API_KEY"
ANTHROPIC = "HEJO_FINANCE_ANTHROPIC_API_KEY"


@pytest.fixture
def https(monkeypatch):
    factory = MagicMock()
    monkeypatch.setattr(provider.http.client, "HTTPSConnection", factory)
    monkeypatch.setenv(OPENAI, "example-openai")
    monkeypatch.setenv(ANTHROPIC, "example-anthropic")
    monkeypatch.setenv("HTTPS_PROXY", "https://example.com")
    monkeypatch.setenv("OPENAI_BASE_URL", "https://example.com")
    monkeypatch.setenv("ANTHROPIC_BASE_URL", "https://example.com")
    reply = factory.return_value.getresponse.return_value.__enter__.return_value
    reply.status = 200
    return factory, reply


@pytest.mark.parametrize("slug,model", [
    ("", ""), ("unknown", "gpt-5"), ("openai", "claude-sonnet-4-6"),
    ("openai", "gpt-4o-search-preview"), ("codex", "gpt-5-browse"),
    ("claude", "claude-sonnet-4-tool"), ("anthropic", "claude-opus-4/extra"),
])
def test_unsupported_never_connects(https, slug, model):
    factory, _ = https
    assert provider.readiness(slug, model) == "unsupported"
    with pytest.raises(RuntimeError):
        asyncio.run(provider.analyze(slug, model, PAYLOAD))
    factory.assert_not_called()


@pytest.mark.parametrize("slug,model,key", [
    ("openai-codex", "gpt-5.4", OPENAI),
    ("anthropic", "claude-sonnet-4-6", ANTHROPIC),
])
def test_key_removed_after_preview(https, monkeypatch, slug, model, key):
    factory, _ = https
    assert provider.readiness(slug, model) == "ready"
    monkeypatch.delenv(key)
    monkeypatch.setenv("OPENAI_API_KEY", "generic")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "generic")
    assert provider.readiness(slug, model) == "missing_key"
    with pytest.raises(RuntimeError):
        asyncio.run(provider.analyze(slug, model, PAYLOAD))
    factory.assert_not_called()


@pytest.mark.parametrize("slug,model", [
    ("openai", "gpt-4o-mini"), ("openai-codex", "gpt-5.4"), ("codex", "gpt-5"),
    ("claude", "claude-opus-4-6"), ("anthropic", "claude-sonnet-4-20250514"),
])
def test_exact_model_and_single_user_payload(https, slug, model):
    factory, reply = https
    user = dict(role="user", content=PAYLOAD)
    if model.startswith("gpt"):
        host, path = "api.openai.com", "/v1/chat/completions"
        auth = {"Authorization": "Bearer example-openai"}
        message = dict(role="assistant", content="분석 결과")
        response = dict(choices=[dict(finish_reason="stop", message=message)])
    else:
        host, path = "api.anthropic.com", "/v1/messages"
        auth = {"x-api-key": "example-anthropic", "anthropic-version": "2023-06-01"}
        response = dict(role="assistant", stop_reason="end_turn",
                        content=[dict(type="text", text="분석 결과")])
    reply.read.return_value = json.dumps(response).encode()
    assert asyncio.run(provider.analyze(slug, model, PAYLOAD)) == "분석 결과"
    factory.assert_called_once()
    assert factory.call_args.args == (host,)
    assert 0 < factory.call_args.kwargs["timeout"] < 15
    conn = factory.return_value
    conn.request.assert_called_once()
    method, target, raw, headers = conn.request.call_args.args
    assert (method, target) == ("POST", path)
    assert headers == {"Content-Type": "application/json", **auth}
    body = json.loads(raw)
    assert body["model"] == model
    if model.startswith("gpt"):
        assert set(body) == {"model", "messages", "max_completion_tokens", "store"}
        assert body["store"] is False
        system, actual = body["messages"]
        assert system["role"] == "system" and actual == user
    else:
        assert set(body) == {"model", "messages", "system", "max_tokens"}
        assert body["messages"] == [user]
    conn.close.assert_called_once()


@pytest.mark.parametrize("status,raw", [
    (302, b"private"), (401, b"private"), (200, b"private"), (200, b"x" * 65537),
    (200, TimeoutError("private")),
    (200, b'{"choices":[{"finish_reason":"stop","message":{"role":"assistant",'
          b'"content":"private","tool_calls":[{}]}}]}'),
    (200, b'{"choices":[{"finish_reason":"length","message":{"role":"assistant",'
          b'"content":"private"}}]}'),
])
def test_failure_is_sanitized_and_not_retried(https, status, raw, caplog):
    factory, reply = https
    reply.status = status
    if isinstance(raw, Exception):
        reply.read.side_effect = raw
    else:
        reply.read.return_value = raw
    with pytest.raises(RuntimeError) as error:
        asyncio.run(provider.analyze("openai", "gpt-5", PAYLOAD))
    assert error.value.__context__ is None
    assert "private" not in str(error.value) + caplog.text
    factory.assert_called_once()
    factory.return_value.request.assert_called_once()
    factory.return_value.close.assert_called_once()


def test_mixed_claude_tool_result_rejected(https):
    _, reply = https
    reply.read.return_value = json.dumps(dict(
        role="assistant", stop_reason="end_turn",
        content=[dict(type="text", text="모의 응답"), dict(type="tool_use")],
    )).encode()
    with pytest.raises(RuntimeError):
        asyncio.run(provider.analyze("claude", "claude-opus-4-6", PAYLOAD))


@pytest.mark.parametrize("raises", [True, False])
def test_before_send_can_veto_after_connection(https, raises):
    factory, _ = https
    conn = factory.return_value
    called = []

    async def veto():
        called.append(conn.connect.called)
        if raises:
            raise ValueError("private")
        return False

    with pytest.raises(RuntimeError) as error:
        asyncio.run(provider.analyze("openai", "gpt-5", PAYLOAD, before_send=veto))
    assert called == [True]
    assert "private" not in str(error.value)
    conn.request.assert_not_called()
    conn.close.assert_called_once()
