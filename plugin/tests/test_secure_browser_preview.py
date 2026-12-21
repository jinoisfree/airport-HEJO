"""격리 탭을 쓰는 주제에서 공유 미리보기로 돌아가지 않는다."""

from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp
from hejo_app.head.browser_preview import PreviewStale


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
        capture = AsyncMock(return_value=Mock(jpeg=b"frame", width=10, height=10))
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
