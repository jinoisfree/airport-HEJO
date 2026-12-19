"""헤드 브라우저 미리보기의 화면 주인 선택(헤드·위임 직원)과 격리. 화면 읽기는 대역으로 바꾸고 실제 브라우저는 부르지 않는다."""

from __future__ import annotations

import asyncio
import base64
from dataclasses import dataclass
from unittest.mock import AsyncMock, Mock

import pytest

from hejo_app.head import browser_cdp
from hejo_app.head.browser_preview import BrowserPreview

JPEG = b"\xff\xd8\xfftest\xff\xd9"
FRAME = base64.b64encode(JPEG).decode()
EMPTY = {"frame": None}


@dataclass
class Dlg:
    target_profile: str
    target_topic_id: str
    target_delivery_id: str
    state: str = "sent"
    origin_topic_id: str = "topic"
    origin_delivery_id: str = "delivery"
    head_profile: str = "chief"


class Mem:
    def __init__(self):
        self.running: set[tuple[str, str, str]] = set()
        self.delegations: list[Dlg] = []

    def preview_running(self, topic_id, delivery_id, profile):
        return (topic_id, delivery_id, profile) in self.running

    def delegations_linked(self, delivery_id):
        return [("sent", d) for d in self.delegations if d.origin_delivery_id == delivery_id]


@pytest.fixture
def head():
    head = Mock()
    head.scope.head.return_value = "chief"
    head.mem = Mem()
    return head


@pytest.fixture
def shots(monkeypatch):
    fake = AsyncMock(return_value=JPEG)
    monkeypatch.setattr(browser_cdp, "capture_profile", fake)
    return fake


def read(preview, head, topic="topic", delivery="delivery"):
    return asyncio.run(preview.read(head, topic, delivery))


def test_head_running_shows_head_profile(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    assert read(BrowserPreview(), head) == {"frame": FRAME, "profile": "chief"}
    shots.assert_awaited_once_with("chief")


def test_delegated_staff_running_shows_staff_newest_first(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas"), Dlg("mira", "t_mira", "d_mira", state="reporting"),
                            Dlg("zed", "t_zed", "d_zed")]
    head.mem.running |= {("t_atlas", "d_atlas", "atlas"), ("t_mira", "d_mira", "mira")}
    assert read(BrowserPreview(), head) == {"frame": FRAME, "profile": "mira"}
    shots.assert_awaited_once_with("mira")
    # 헤드 전달이 끝나도 위임 직원이 수행 중이면 보인다
    head.mem.running.discard(("topic", "delivery", "chief"))
    head.mem.running.discard(("t_mira", "d_mira", "mira"))
    assert read(BrowserPreview(), head) == {"frame": FRAME, "profile": "atlas"}


def test_nothing_running_is_empty(head, shots):
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_not_awaited()


def test_other_topic_or_delivery_or_no_head_refused(head, shots):
    head.mem.running |= {("topic", "delivery", "chief"), ("t_atlas", "d_atlas", "atlas")}
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    preview = BrowserPreview()
    assert read(preview, head, topic="other") == EMPTY
    assert read(preview, head, delivery="d_atlas") == EMPTY  # 직원 전달 id로 직접 묻지 않는다
    assert read(preview, head, topic="t_atlas", delivery="d_atlas") == EMPTY
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas", origin_topic_id="other")]
    head.mem.running.discard(("topic", "delivery", "chief"))
    assert read(preview, head) == EMPTY
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas", head_profile="old_head")]
    assert read(preview, head) == EMPTY
    for profile in ("", None):
        head.scope.head.return_value = profile
        assert read(preview, head) == EMPTY
    shots.assert_not_awaited()


@pytest.mark.parametrize("state", ["reported", "skipped"])
def test_closed_delegation_is_not_shown(head, shots, state):
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas", state=state)]
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_not_awaited()


def test_no_frame_has_no_profile_and_no_cache(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    shots.side_effect = [JPEG, None]
    preview = BrowserPreview()
    assert read(preview, head) == {"frame": FRAME, "profile": "chief"}
    assert read(preview, head) == EMPTY
    assert shots.await_count == 2


@pytest.mark.parametrize("change", ["head", "completed", "delegated"])
def test_discard_if_owner_changes_during_capture(head, shots, change):
    head.mem.running.add(("topic", "delivery", "chief"))

    async def change_while_capturing(_profile):
        if change == "head":
            head.scope.head.return_value = "other"
        elif change == "completed":
            head.mem.running.clear()
        else:
            head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
            head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
        return JPEG

    shots.side_effect = change_while_capturing
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_awaited_once_with("chief")


def test_busy_drops_poll_and_cancellation_releases_capture(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()

    async def scenario():
        started = asyncio.Event()

        async def hold(_profile):
            started.set()
            await asyncio.Future()

        shots.side_effect = hold
        task = asyncio.create_task(preview.read(head, "topic", "delivery"))
        await started.wait()
        assert await preview.read(head, "topic", "delivery") == EMPTY
        shots.assert_awaited_once_with("chief")
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        shots.side_effect = None
        assert (await preview.read(head, "topic", "delivery"))["frame"] == FRAME

    asyncio.run(asyncio.wait_for(scenario(), timeout=2))
