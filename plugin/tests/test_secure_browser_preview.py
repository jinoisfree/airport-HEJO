"""인증 탭의 화면과 조작 권한이 일반 미리보기로 넘어가지 않는다."""

from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp
from hejo_app.head.browser_preview import PreviewStale


@async_test
async def test_reserved_direct_tab_blocks_other_topics_before_card(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        head = service.head
        monkeypatch.setattr(head.scope, "head", lambda: "chief")
        monkeypatch.setattr(head.mem, "preview_latest_head", lambda *_: True)
        # 브라우저를 쓴 전달이어도 인증 탭 예약 때문에 화면을 내주지 않는다.
        monkeypatch.setattr(head.mem, "preview_browser_used", lambda *_: True)
        monkeypatch.setattr(head.mem, "delegations_linked", lambda *_: [])
        capture = AsyncMock()
        monkeypatch.setattr(browser_cdp, "capture_profile_view", capture)
        tab = Mock()
        monkeypatch.setattr(browser_cdp, "DirectTab", lambda *_, activation: tab)
        service.secure_screens.direct(("atlas", "session", "staff", 1), "http://localhost:9",
                                      ("same", "loader"), lambda: True)
        try:
            assert await head.browser_preview.read(head, "other", "another") == {"frame": None}
            capture.assert_not_awaited()
        finally:
            tab.on_closed()


@async_test
async def test_direct_target_stays_private_after_cancel(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        head = service.head
        preview = head.browser_preview
        monkeypatch.setattr(head.scope, "head", lambda: "chief")
        monkeypatch.setattr(head.mem, "preview_latest_head", lambda *_: True)
        monkeypatch.setattr(head.mem, "preview_browser_used", lambda *_: True)
        monkeypatch.setattr(head.mem, "delegations_linked", lambda *_: [])
        view = browser_cdp.View(b"frame", "http://localhost:9", "same", "ws://localhost:9", 10, 10,
                                "loader", ("frame", "element", (10, 10)))
        capture = AsyncMock(return_value=view)
        monkeypatch.setattr(browser_cdp, "capture_profile_view", capture)
        click, keypad = AsyncMock(), AsyncMock()
        monkeypatch.setattr(browser_cdp, "click", click)
        monkeypatch.setattr(browser_cdp, "press_digits", keypad)
        send_input = AsyncMock(return_value=True)
        monkeypatch.setattr(browser_cdp, "preview_input", send_input)
        args = (head, "other", "another")
        frame = (await preview.read(*args))["frame_id"]
        request = service.secure_inputs.create(
            profile="chief", topic_id="topic", session="session", mode="screen", label="인증",
            focus=Mock(), live=lambda: True, document=("http://127.0.0.1:9", "same", "loader"))
        with pytest.raises(PreviewStale):
            await preview.click(*args, frame, 0.5, 0.5)
        assert service.secure_inputs.cancel(request.id)
        with pytest.raises(PreviewStale):
            await preview.keypad(*args, frame, "1")
        with pytest.raises(PreviewStale):
            await preview.input(*args, {"frame_id": frame, "key": "Enter"})
        send_input.assert_not_awaited()
        click.assert_not_awaited()
        keypad.assert_not_awaited()
        assert await preview.read(*args) == {"frame": None}
        capture.return_value = browser_cdp.View(b"frame", view.cdp_url, "new", view.ws_url, 10, 10)
        assert (await preview.read(*args))["frame"]


@pytest.mark.parametrize("isolated", [("chief", "topic"), ("atlas", "staff_topic")])
@pytest.mark.parametrize("operation", ["read", "click", "keypad", "during_capture", "handoff",
                                       "without_poll", "short_handoff", "resume"])
@async_test
async def test_isolated_topic_suppresses_shared_preview(hermes_home, monkeypatch, operation, isolated):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        head = service.head
        preview = head.browser_preview
        monkeypatch.setattr(head.scope, "head", lambda: "chief")
        monkeypatch.setattr(head.mem, "preview_latest_head", lambda *_: True)
        delegation = SimpleNamespace(origin_topic_id="topic", origin_delivery_id="delivery", head_profile="chief",
                                     target_profile="atlas", target_topic_id="staff_topic",
                                     target_delivery_id="staff_delivery", state="sent")
        linked = [("sent", delegation)] if isolated[0] == "atlas" else []
        monkeypatch.setattr(head.mem, "delegations_linked", lambda *_: linked)
        monkeypatch.setattr(head.mem, "preview_running", lambda *_: True)
        monkeypatch.setattr(head.mem, "preview_browser_used", lambda *_: True)
        blocked = set()
        cards = set()

        def has_tab(profile, topic):
            if operation == "handoff" and (profile, topic) in blocked:
                cards.add((profile, topic))
                blocked.remove((profile, topic))
            return (profile, topic) in blocked

        def has_card(profile, topic):
            if operation == "resume" and (profile, topic) in cards:
                blocked.add((profile, topic))
                cards.remove((profile, topic))
            return (profile, topic) in cards

        monkeypatch.setattr(service.secure_browser_sessions, "blocks_preview", has_tab)
        monkeypatch.setattr(service.secure_screens, "blocks_preview", has_card)
        capture = AsyncMock(return_value=browser_cdp.View(
            b"frame", "http://localhost:9", "tab", "ws://localhost:9", 10, 10))
        monkeypatch.setattr(browser_cdp, "capture_profile_view", capture)
        click, keypad = AsyncMock(), AsyncMock()
        monkeypatch.setattr(browser_cdp, "click", click)
        monkeypatch.setattr(browser_cdp, "press_digits", keypad)
        args = (head, "topic", "delivery")
        frame = (await preview.read(*args))["frame_id"]
        capture.assert_awaited_once_with(isolated[0])
        if operation == "without_poll":
            preview.revoke(*isolated)
        elif operation == "resume":
            cards.add(isolated)
            assert await preview.read(*args) == {"frame": None}
            capture.assert_awaited_once()
        elif operation in ("during_capture", "short_handoff"):
            async def start_isolation(profile):
                if operation == "short_handoff":
                    preview.revoke(*isolated)
                else:
                    blocked.add(isolated)
                return capture.return_value

            capture.side_effect = start_isolation
            assert await preview.read(*args) == {"frame": None}
            capture.side_effect = None
        else:
            blocked.add(isolated)
            if operation in ("read", "handoff"):
                assert await preview.read(*args) == {"frame": None}
            elif operation == "click":
                with pytest.raises(PreviewStale):
                    await preview.click(*args, frame, 0.5, 0.5)
            else:
                with pytest.raises(PreviewStale):
                    await preview.keypad(*args, frame, "1")
            capture.assert_awaited_once()
        assert (await preview.read(head, "other", "another"))["frame"]
        blocked.clear()
        cards.clear()
        with pytest.raises(PreviewStale):
            await preview.click(*args, frame, 0.5, 0.5)
        with pytest.raises(PreviewStale):
            await preview.keypad(*args, frame, "1")
        click.assert_not_awaited()
        keypad.assert_not_awaited()
