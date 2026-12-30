"""기존 미리보기에서 도움을 요청하는 헤드 안내와 도구 경계."""

import json
from unittest.mock import Mock

import pytest

from harness import async_test, make_env, send
from hejo_app import toolset_guide
from hejo_app.head import secure_input_tool

from .test_acceptance_delegation import HEAD, stage, turns


@async_test
async def test_followup_guidance_limits_browsing_and_preserves_secure_handoff(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        for request in ("웹에서 영화 찾아 줘", "이전 답변을 짧게 요약해 줘"):
            await send(env, topic, request, [HEAD])
            await env.idle()
            block = turns(env, HEAD)[-1]["context_block"]
            assert "이전 답변의 설명이나 요약에는 브라우저를 열지 마세요" in block
            assert "이전 전달의 공유 탭" in block
            assert secure_input_tool.INPUT_GUIDANCE in block
            assert "작업 탭 확인 직후 hejo_secure_input으로 도움을 요청" in block
            assert "로그인 화면에서 인증번호를 입력하고 확인을 누르세요" in block
            assert "‘AI에게 권한 넘기기’를 눌러 done이 오면 채팅 답변을 기다리지 말고 즉시 같은 탭에서" in block
            assert "비밀이 없는 결과 확인부터 재개" in block
            assert "결제는 다시 시도하지 마세요" in block


def test_toolset_explains_when_ai_resumes():
    guide = toolset_guide.describe("hejo_secure_input")
    assert "같은 화면에서 도움을 요청" in guide
    assert "‘AI에게 권한 넘기기’를 누르면 AI가 즉시 결과 확인을 재개" in guide
    assert "외부 인증 대기" in guide and "사용자가 명시한 기존 문자·숫자판 카드도 지원" in guide


def test_screen_guidance_precedes_legacy_modes_and_limits_follow_up():
    guidance = secure_input_tool.INPUT_GUIDANCE
    assert guidance.index("작업 탭을 확인한 직후 mode=screen을 단독으로") < guidance.index("mode=text")
    assert "인증이 예상되는 작업에는 hejo_browser를 사용하지 마세요" in guidance
    assert "사용자가 조작하는 동안 다른 조작 없이 기다리세요" in guidance
    assert "기존 미리보기가 자동으로 확대" in guidance
    assert "같은 탭에서 원래 작업을 즉시 한 번만 재개" in guidance
    assert "브라우저를 새로 실행하거나 새 탭을 열거나 주소를 다시 불러오지 마세요" in guidance
    assert "로그인" in guidance and "같은 탭" in guidance and "주소" in guidance
    assert "사용자가 앱에서 사이트를 선택" not in guidance
    assert "screen·text·keypad·wait 모두 작업 탭 확인" in guidance
    assert "실패만 보고 원인이나 주문 여부를 단정하지 마세요" in guidance
    assert "disconnected는 화면 연결이 끊겼고" in guidance
    assert "expired는 첫 연결 전에 요청이 만료" in guidance
    assert "15초" not in guidance and "300초" not in guidance
    assert "권한을 돌려받은 뒤에만" in guidance
    assert "연결이 끊겨도 자동으로 재요청하지 마세요" in guidance
    assert "unconfirmed는 일부 또는 전부 입력됐을 수 있으므로 미입력으로 알리거나 다시 보내지 마세요" in guidance
    assert "실패·취소·만료·결과 불명 뒤에는 다른 방식으로 대체하거나 자동으로 재요청하지 마세요" in guidance
    assert "비밀이 없는 결과만 확인하고 결제나 인증을 반복하지 마세요" in guidance
    assert "hejo_browser의 read" not in guidance
    assert guidance in secure_input_tool.TOOL_SCHEMA["description"]


@pytest.mark.parametrize("extra,reply,expected", [
    ({}, '{"status":"done"}', "done"),
    ({}, '{"status":"failed"}', "failed"),
    ({}, '{"status":"disconnected"}', "disconnected"),
    ({}, '{"status":"disconnected","length":0}', "unconfirmed"),
    ({}, '{"status":"entered","length":1}', "unconfirmed"),
    ({}, '{"status":"done","png":"private"}', "unconfirmed"),
    ({"show": "#qr"}, '{"status":"done"}', "failed"),
    ({"binding": "tab"}, '{"status":"done"}', "failed"),
])
def test_screen_tool_never_accepts_target_or_passes_input_details(extra, reply, expected):
    relay = Mock(return_value=reply)
    handler = secure_input_tool.make_handler(Mock(profile_name="head"), lambda: "head", relay)
    response = handler({"mode": "screen", "label": "인증", **extra}, session_id="session")
    assert json.loads(response) == {"status": expected}
    assert relay.call_count == int(not extra)


@pytest.mark.parametrize("mode, origin, binding, handed_off", [
    ("text", ("topic", "기존 문자 카드 사용"), ("", ""), False),
    ("keypad", ("topic", "기존 숫자판 카드 사용"), ("", ""), False),
    ("wait", None, ("", ""), False),
    ("screen", None, ("", ""), False),
    ("text", ("topic", "인증 준비"), ("", ""), False),
    ("keypad", ("topic", "결제해"), ("", ""), False),
    ("screen", None, ("A" * 32, "B" * 32), True),
    ("text", ("topic", "인증 준비"), ("A" * 32, "B" * 32), True),
    ("keypad", ("topic", "결제해"), ("A" * 32, "B" * 32), True),
    ("text", None, ("A" * 32, "B" * 32), False),
])
def test_effective_screen_requires_work_tab_without_inspecting_inputs(mode, origin, binding, handed_off, monkeypatch):
    service = Mock()
    service.head.mem.state.return_value = Mock(profile="head", revision=1)
    service.head.mem.secure_input_topic.return_value = "topic"
    service.head.mem.secure_input_origin.return_value = origin
    screens = service.secure_screens
    screen = screens.direct.return_value
    url = Mock(return_value="http://127.0.0.1:9")
    monkeypatch.setattr(secure_input_tool.browser_cdp, "focus_snapshot", lambda *a, **kw: pytest.fail("입력 요소 조회"))
    store = service.secure_inputs
    store.wait.return_value = {"status": "done"}
    result = secure_input_tool.handle(
        service, "head", "session", {"mode": mode, "label": "인증"},
        delivery_id="delivery", binding=binding, live=lambda: True,
        cdp_url_for=url,
    )
    screens.claim.assert_not_called()
    screens.prepare.assert_not_called()
    screens.handoff.assert_not_called()
    if not handed_off:
        assert json.loads(result) == {"status": "failed"}
        screens.direct.assert_not_called()
        url.assert_not_called()
        store.create.assert_not_called()
        return
    assert json.loads(result) == {"status": "done"}
    url.assert_called_once_with("head")
    screens.direct.assert_called_once()
    assert screens.direct.call_args.args[:3] == (("head", "session", "topic", 1), url.return_value, binding)
    assert store.create.call_args.kwargs["mode"] == "screen"
    assert store.create.call_args.kwargs["focus"] is screen
    assert store.create.call_args.kwargs["document"] == (url.return_value, *binding)
    store.screen_live.return_value = False
    assert not screens.direct.call_args.args[3]()
    store.screen_live.assert_called_once_with(store.create.return_value)


@pytest.mark.parametrize("case", ["denied", "missing", "revocation", "rejected", "exception", "issued"])
def test_screen_uses_only_current_browser_and_releases_unissued_screen(case, caplog):
    service = Mock()
    service.head.mem.state.return_value = Mock(profile="head", revision=1)
    service.head.mem.secure_input_topic.return_value = "topic"
    store = service.secure_inputs
    screen = Mock()
    handoff = service.secure_screens.direct
    revoke = service.head.browser_preview.revoke
    handoff.return_value = None if case == "missing" else screen
    if case == "denied":
        handoff.side_effect = PermissionError("private")
    elif case == "revocation":
        revoke.side_effect = PermissionError("private")
    elif case == "rejected":
        store.create.return_value = None
    elif case == "exception":
        store.create.side_effect = RuntimeError("private")
    store.wait.return_value = {"status": "done"}
    binding = ("A" * 32, "B" * 32)
    url = "http://127.0.0.1:9"
    result = secure_input_tool.handle(
        service, "head", "session", {"mode": "screen", "label": "인증"},
        delivery_id="delivery", binding=binding, live=lambda: True,
        cdp_url_for=lambda _: url,
    )
    assert json.loads(result) == {"status": "done" if case == "issued" else "failed"}
    assert "private" not in caplog.text
    service.secure_screens.prepare.assert_not_called()
    service.secure_screens.claim.assert_not_called()
    handoff.assert_called_once()
    assert handoff.call_args.args[:3] == (("head", "session", "topic", 1), url, binding)
    if case in ("denied", "missing"):
        revoke.assert_not_called()
    else:
        revoke.assert_called_once_with("head", "topic")
    current = handoff.call_args.args[3]
    authorized = store.create.call_args.kwargs["live"] if store.create.called else current
    if case == "issued":
        store.screen_live.return_value = False
        assert not current()
        store.screen_live.assert_called_once_with(store.create.return_value)
    assert authorized()
    service.head.mem.state.return_value = Mock(profile="head", revision=2)
    assert not authorized()
    if case in ("denied", "missing", "revocation"):
        store.create.assert_not_called()
    else:
        store.create.assert_called_once_with(mode="screen", focus=screen, profile="head", session="session",
                                             topic_id="topic", label="인증", live=authorized, document=(url, *binding))
    assert screen.close.call_count == int(case in ("revocation", "rejected", "exception"))
    assert store.wait.call_count == int(case == "issued")
