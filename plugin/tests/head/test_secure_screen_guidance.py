"""전용 인증 화면을 요청하는 헤드 안내와 도구 경계."""

import json
from unittest.mock import Mock

import pytest

from hejo_app.head import secure_input_tool


def test_screen_guidance_precedes_legacy_modes_and_limits_follow_up():
    guidance = secure_input_tool.INPUT_GUIDANCE
    assert guidance.index("공유 탭 확인 없이 mode=screen을 단독으로") < guidance.index("mode=text")
    assert "사용자가 앱에서 사이트를 선택" in guidance
    assert "text·keypad·wait에만 작업 탭 확인" in guidance
    assert "실패만 보고 원인이나 주문 여부를 단정하지 마세요" in guidance
    assert "실패·취소·만료·결과 불명 뒤에는 다른 방식으로 대체하거나 자동으로 재요청하지 마세요" in guidance
    assert "비밀이 없는 결과만 확인하고 결제나 인증을 반복하지 마세요" in guidance
    assert guidance in secure_input_tool.TOOL_SCHEMA["description"]


@pytest.mark.parametrize("extra,reply,expected", [
    ({}, '{"status":"done"}', "done"),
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


@pytest.mark.parametrize("mode, origin, binding, prepared", [
    ("text", ("topic", "기존 문자 카드 사용"), ("", ""), False),
    ("keypad", ("topic", "기존 숫자판 카드 사용"), ("", ""), False),
    ("wait", None, ("", ""), False),
    ("screen", None, ("", ""), True),
    ("text", ("topic", "인증 준비"), ("", ""), True),
    ("keypad", ("topic", "결제해"), ("A" * 32, "B" * 32), True),
    ("text", None, ("A" * 32, "B" * 32), False),
])
def test_only_effective_screen_prepares_without_using_shared_tab(mode, origin, binding, prepared):
    service = Mock()
    service.head.mem.state.return_value = Mock(profile="head", revision=1)
    service.head.mem.secure_input_topic.return_value = "topic"
    service.head.mem.secure_input_origin.return_value = origin
    screens = service.secure_screens
    screen = screens.prepare.return_value
    screen.origin = "격리 창"
    store = service.secure_inputs
    store.wait.return_value = {"status": "done"}
    result = secure_input_tool.handle(
        service, "head", "session", {"mode": mode, "label": "인증"},
        delivery_id="delivery", binding=binding, live=lambda: True,
        cdp_url_for=lambda _: pytest.fail("일반 브라우저 조회"),
    )
    screens.claim.assert_not_called()
    if not prepared:
        assert json.loads(result) == {"status": "failed"}
        screens.prepare.assert_not_called()
        store.create.assert_not_called()
        return
    assert json.loads(result) == {"status": "done"}
    screens.prepare.assert_called_once()
    assert screens.prepare.call_args.args[:3] == ("head", "session", "delivery")
    assert store.create.call_args.kwargs["mode"] == "screen"
    assert store.create.call_args.kwargs["focus"] is screen
    assert "document" not in store.create.call_args.kwargs
    store.screen_live.return_value = False
    assert not screens.prepare.call_args.args[3]()
    store.screen_live.assert_called_once_with(store.create.return_value)


@pytest.mark.parametrize("case", ["denied", "rejected", "exception", "issued"])
def test_screen_uses_only_claimed_browser_and_releases_unissued_screen(case, caplog):
    service = Mock()
    service.head.mem.state.return_value = Mock(profile="head", revision=1)
    service.head.mem.secure_input_topic.return_value = "topic"
    store = service.secure_inputs
    screen = Mock()
    claim = service.secure_screens.claim
    claim.return_value = screen
    if case == "denied":
        claim.side_effect = PermissionError("private")
    elif case == "rejected":
        store.create.return_value = None
    elif case == "exception":
        store.create.side_effect = RuntimeError("private")
    store.wait.return_value = {"status": "done"}
    binding = ("A" * 32, "B" * 32)
    result = secure_input_tool.handle(
        service, "head", "session", {"mode": "screen", "label": "인증"},
        delivery_id="delivery", binding=binding, live=lambda: True,
        cdp_url_for=lambda _: pytest.fail("일반 브라우저 조회"),
    )
    assert json.loads(result) == {"status": "done" if case == "issued" else "failed"}
    assert "private" not in caplog.text
    assert claim.call_count == 1
    assert claim.call_args.args[:4] == ("head", "session", "delivery", binding)
    current = claim.call_args.args[4]
    authorized = store.create.call_args.kwargs["live"] if store.create.called else current
    if case == "issued":
        store.screen_live.return_value = False
        assert not current()
        store.screen_live.assert_called_once_with(store.create.return_value)
    assert authorized()
    service.head.mem.state.return_value = Mock(profile="head", revision=2)
    assert not authorized()
    if case == "denied":
        store.create.assert_not_called()
    else:
        store.create.assert_called_once_with(mode="screen", focus=screen, profile="head", session="session",
                                             topic_id="topic", label="인증", live=authorized)
    assert screen.close.call_count == int(case in ("rejected", "exception"))
    assert store.wait.call_count == int(case == "issued")
