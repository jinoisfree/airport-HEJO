"""등록된 도구는 현재 프로필과 허용 명령만 중계하고 제한된 결과만 전달한다."""

import json
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from hejo_app.head import secure_browser_tool as tool
from hejo_app.head.secure_browser_relay import validate_result


def test_same_tab_only_after_safe_resumption():
    description = tool.TOOL_SCHEMA["description"]
    assert "처음부터 hejo_browser" in description
    assert "같은 탭에서 hejo_browser의 read" in description
    assert "안전하게 복귀" in description and "자동 재시도" in description
    assert "원인이나 주문 여부를 단정하지 마세요" in description


@pytest.mark.parametrize("args", [
    {"action": "open", "url": "https://example.com"},
    {"action": "click", "ref": "a" * 32},
    {"action": "scroll", "delta": -800},
])
def test_handler(args):
    ctx = SimpleNamespace(profile_name="head")
    relay = Mock(return_value='{"status":"ok"}')
    handle = tool.make_handler(ctx, lambda: "head", relay)
    assert json.loads(handle(args, session_id="topic")) == {"status": "ok"}
    assert handle(args) == '{"status":"failed"}'
    ctx.profile_name = "other"
    assert handle(args, session_id="topic") == '{"status":"failed"}'
    relay.assert_called_once_with("head", "topic", args)


@pytest.mark.parametrize("args", [
    {"action": "open", "url": "http://example.com"},
    {"action": "open", "url": "https://127.0.0.1"},
    {"action": "open", "url": "https://user@example.com"},
    {"action": "open", "url": "https://example.com:8443"},
    {"action": "open", "url": "https://example.com/" + "a" * 2048},
    {"action": "click", "ref": "#input"},
    {"action": "scroll", "delta": True},
    {"action": "scroll", "delta": 0},
    {"action": "scroll", "delta": 801},
    {"action": "read", "code": "extra"},
    {"action": "type", "text": "extra"},
])
def test_reject_before_relay(args):
    relay = Mock()
    handle = tool.make_handler(SimpleNamespace(profile_name="head"), lambda: "head", relay)
    assert handle(args, session_id="topic") == '{"status":"failed"}'
    relay.assert_not_called()


@pytest.mark.parametrize("raw", [
    '{"status":"ok","status":"failed"}',
    {"status": "ok"},
    {"status": "ok", "text": "x" * 4001, "controls": []},
    {"status": "ok", "text": "", "controls": [{"ref": "a" * 32, "label": "next", "value": "extra"}]},
    {"status": "ok", "text": "", "controls": [{"ref": "a" * 32, "label": "next"}] * 2},
])
def test_read_result_shape(raw):
    with pytest.raises(ValueError):
        validate_result(raw, {"action": "read"})
