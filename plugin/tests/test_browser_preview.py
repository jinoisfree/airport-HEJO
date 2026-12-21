"""헤드 브라우저 미리보기의 화면 주인 선택(헤드·위임 직원)과 격리, 73차 화면 누르기·숫자 키패드의 `frame_id` 확인.
화면 읽기·누르기는 대역으로 바꾸고 실제 브라우저는 부르지 않는다."""

from __future__ import annotations

import asyncio
import base64
from dataclasses import dataclass, replace
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp, browser_control
from hejo_app.head.browser_preview import FRAME_TTL, BrowserPreview, KeypadNotFound, PreviewStale, _Shot
from hejo_app.head.secure_screen_protocol import ScreenStale

JPEG = b"\xff\xd8\xfftest\xff\xd9"
FRAME = base64.b64encode(JPEG).decode()
EMPTY = {"frame": None}
CDP = "http://127.0.0.1:9"
WS = "ws://127.0.0.1:9/devtools/page/P1"
VIEW = browser_cdp.View(JPEG, CDP, "P1", WS, 800, 600)
CONTROL = "ab" * 32
OTHER_CONTROL = "cd" * 32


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
    """`running`은 위임 직원 전달의 수행 중(`preview_running`), `turns`는 헤드 전달 `[주제, 전달, 프로필, 상태]`의 생성 순서다.
    `unused`는 브라우저 도구를 시작한 적이 없는 전달 `(주제, 전달, 프로필)`이다. 기존 시험은 브라우저를 쓴 전달을 가정하므로
    기본은 모두 썼음이다(`preview_browser_used`)."""

    def __init__(self):
        self.running: set[tuple[str, str, str]] = set()
        self.delegations: list[Dlg] = []
        self.turns: list[list[str]] = []
        self.unused: set[tuple[str, str, str]] = set()

    def preview_browser_used(self, topic_id, delivery_id, profile):
        return (topic_id, delivery_id, profile) not in self.unused

    def turn(self, topic="topic", delivery="delivery", state="running", profile="chief"):
        self.turns.append([topic, delivery, profile, state])

    def set_state(self, delivery, state):
        for t in self.turns:
            if t[1] == delivery:
                t[3] = state

    def preview_running(self, topic_id, delivery_id, profile):
        return (topic_id, delivery_id, profile) in self.running

    def preview_latest_head(self, topic_id, delivery_id, profile):
        ids = [t[1] for t in self.turns if t[0] == topic_id and t[2] == profile and t[3] != "queued"]
        return bool(ids) and ids[-1] == delivery_id

    def delegations_linked(self, delivery_id):
        return [("sent", d) for d in self.delegations if d.origin_delivery_id == delivery_id]


class Clock:
    def __init__(self):
        self.now = 1000.0

    def __call__(self):
        return self.now


@pytest.fixture
def head():
    head = Mock()
    head.scope.head.return_value = "chief"
    head.mem = Mem()
    return head


@pytest.fixture
def shots(monkeypatch):
    fake = AsyncMock(return_value=VIEW)
    monkeypatch.setattr(browser_cdp, "capture_profile_view", fake)
    return fake


@pytest.fixture
def activate(monkeypatch):
    activate = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "activate_view", activate)
    return activate


@pytest.fixture
def presses(monkeypatch):
    click = AsyncMock(return_value=True)
    digits = AsyncMock(return_value=6)
    monkeypatch.setattr(browser_cdp, "click", click)
    monkeypatch.setattr(browser_cdp, "press_digits", digits)
    return click, digits


def read(preview, head, topic="topic", delivery="delivery"):
    return asyncio.run(preview.read(head, topic, delivery))


def shown(result, profile):
    """화면이 있으면 `frame_id`·`width`·`height`가 함께 붙는다."""
    assert set(result) == {"frame", "profile", "frame_id", "width", "height"}
    assert result["frame"] == FRAME and result["profile"] == profile
    assert result["frame_id"].startswith("frm_") and len(result["frame_id"]) > 12
    assert (result["width"], result["height"]) == (800, 600)
    return True


def test_head_running_shows_head_profile(head, shots):
    head.mem.turn()
    assert shown(read(BrowserPreview(), head), "chief")
    shots.assert_awaited_once_with("chief")


@async_test
async def test_manual_control_pins_owner_and_tab_and_discards_old_inputs(head, shots, presses, monkeypatch):
    head.mem.turn(state="done")
    preview = BrowserPreview()
    args = (head, "topic", "delivery")
    shots.return_value = view = replace(VIEW, loader_id="doc")
    send = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "preview_input", send)
    old = (await preview.read(*args))["frame_id"]
    frame = (await preview.read(*args))["frame_id"]
    take = {"action": "take", "frame_id": frame}
    with pytest.raises(PreviewStale):
        preview.control(*args, dict(take, frame_id=old), control=CONTROL)
    assert preview.control(*args, take, control=CONTROL) == {"owner": "user"}
    try:
        for wrong in (None, OTHER_CONTROL):
            with pytest.raises(PreviewStale):
                await preview.read(*args, control=wrong)
            with pytest.raises(PreviewStale):
                preview.control(*args, take, control=wrong)
            with pytest.raises(PreviewStale):
                preview.control(*args, {"action": "release"}, control=wrong)
            with pytest.raises(PreviewStale):
                await preview.click(*args, frame, 0, 0, control=wrong)
            with pytest.raises(PreviewStale):
                await preview.input(*args, {"frame_id": frame, "text": "x"}, control=wrong)
            with pytest.raises(PreviewStale):
                await preview.keypad(*args, frame, "1", control=wrong)
        with pytest.raises(PreviewStale):
            await preview.read(head, "other", "delivery", control=CONTROL)
        with pytest.raises(PreviewStale):
            await preview.keypad(*args, frame, "1", control=CONTROL)
        presses[1].assert_not_awaited()
        presses[0].assert_not_awaited()
        send.assert_not_awaited()
        assert shots.await_count == 2
        assert await preview.click(*args, frame, 0, 0, control=CONTROL) == {"clicked": True}
        presses[0].assert_awaited_once_with(CDP, "P1", WS, 0, 0, loader_id="doc")
        with pytest.raises(PreviewStale):
            await preview.click(*args, frame, 0, 0, control=CONTROL)
        shots.return_value = None
        assert await preview.read(*args, control=CONTROL) == EMPTY
        shots.return_value = view
        frame = (await preview.read(*args, control=CONTROL))["frame_id"]
        shots.return_value = replace(view, target_id="other")
        with pytest.raises(PreviewStale):
            await preview.read(*args, control=CONTROL)
        with pytest.raises(PreviewStale):
            await preview.input(*args, {"frame_id": frame, "key": "Enter"}, control=CONTROL)
        send.assert_not_awaited()
        shots.return_value = replace(view, loader_id="next")
        frame = (await preview.read(*args, control=CONTROL))["frame_id"]
        assert await preview.input(*args, {"frame_id": frame, "key": "Enter"}, control=CONTROL) == {"applied": True}
        send.assert_awaited_once()
        frame = (await preview.read(*args, control=CONTROL))["frame_id"]
        head.mem.delegations.append(Dlg("staff", "other", "task"))
        head.mem.running.add(("other", "task", "staff"))
        with pytest.raises(PreviewStale):
            await preview.read(*args, control=CONTROL)
    finally:
        assert preview.control(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
    head.mem.running.clear()
    with pytest.raises(PreviewStale):
        await preview.click(*args, frame, 0, 0)
    with pytest.raises(PreviewStale):
        await preview.read(*args, control=CONTROL)
    assert shown(await preview.read(*args), "chief")


@async_test
async def test_control_expiry_renews_only_after_valid_request(head, shots):
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock)
    args = (head, "topic", "delivery")
    frame = (await preview.read(*args))["frame_id"]
    preview.control(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    clock.now += 14
    await preview.read(*args, control=CONTROL)
    clock.now += 14
    with pytest.raises(PreviewStale):
        await preview.read(*args, control=OTHER_CONTROL)
    shots.return_value = None
    assert await preview.read(*args, control=CONTROL) == EMPTY
    clock.now += 1
    with pytest.raises(PreviewStale):
        await preview.read(*args, control=CONTROL)
    shots.return_value = VIEW
    assert shown(await preview.read(*args), "chief")


@async_test
async def test_manual_lock_expires_without_polling(head, shots, monkeypatch):
    monkeypatch.setattr(browser_control, "IDLE_SECONDS", 0.2)
    head.mem.turn()
    preview = BrowserPreview()
    args = (head, "topic", "delivery")
    frame = (await preview.read(*args))["frame_id"]
    preview.control(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    try:
        assert not await asyncio.wait_for(asyncio.to_thread(browser_control.wait_for_browser, "chief"), 3)
        assert browser_control.wait_for_browser("chief")
    finally:
        preview.revoke("chief", "topic")


@pytest.mark.parametrize("applied", [True, False])
@async_test
async def test_manual_click_crossing_expiry_holds_lock_until_result(head, shots, presses, applied):
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock)
    args = (head, "topic", "delivery")
    shots.return_value = replace(VIEW, loader_id="doc")
    frame = (await preview.read(*args))["frame_id"]
    preview.control(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    clock.now += 14

    async def click_in_flight(*_, **kwargs):
        clock.now += 2
        with pytest.raises(PreviewStale):
            await preview.read(*args)
        with pytest.raises(ScreenStale):
            browser_control.take_browser("chief")
        return applied

    presses[0].side_effect = click_in_flight
    try:
        click_request = preview.click(*args, frame, 0, 0, control=CONTROL)
        if applied:
            assert await click_request == {"clicked": True}
            assert preview.control(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
        else:
            with pytest.raises(PreviewStale):
                await click_request
            assert shown(await preview.read(*args), "chief")
    finally:
        preview.revoke("chief", "topic")


@pytest.mark.parametrize("state", ["done", "failed", "cancelled"])
def test_latest_head_turn_shown_and_pressable_after_it_ends(head, shots, presses, state):
    """74차: 헤드가 답을 기다리는 동안(전달이 끝난 뒤)에도 화면·누르기·숫자 입력을 쓴다."""
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    head.mem.set_state("delivery", state)
    assert click(preview, head, frame_id) == {"clicked": True}
    assert keypad(preview, head, frame_id, "123456") == {"pressed": 6}
    assert shown(read(preview, head), "chief")


def test_newer_head_turn_makes_old_turn_empty_and_stale(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    head.mem.set_state("delivery", "done")
    head.mem.turn(delivery="d_new")
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)
    assert read(preview, head) == EMPTY
    assert shown(read(preview, head, delivery="d_new"), "chief")
    presses[0].assert_not_awaited()
    presses[1].assert_not_awaited()
    # 다른 주제의 헤드 전달이나 다른 프로필의 전달은 이 주제의 가장 최근을 바꾸지 않는다
    head.mem.turn(topic="other", delivery="d_other")
    head.mem.turn(delivery="d_staff", profile="atlas")
    assert shown(read(preview, head, delivery="d_new"), "chief")


def test_queued_turn_is_empty_and_does_not_hide_previous(head, shots):
    head.mem.turn(state="done")
    head.mem.turn(delivery="d_queued", state="queued")
    preview = BrowserPreview()
    assert read(preview, head, delivery="d_queued") == EMPTY
    assert shown(read(preview, head), "chief")  # 아직 시작하지 않은 전달은 가장 최근 후보가 아니다
    head.mem.set_state("d_queued", "running")
    assert read(preview, head) == EMPTY
    assert shown(read(preview, head, delivery="d_queued"), "chief")


def test_delegated_staff_running_shows_staff_newest_first(head, shots):
    head.mem.turn()
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas"), Dlg("mira", "t_mira", "d_mira", state="reporting"),
                            Dlg("zed", "t_zed", "d_zed")]
    head.mem.running |= {("t_atlas", "d_atlas", "atlas"), ("t_mira", "d_mira", "mira")}
    assert shown(read(BrowserPreview(), head), "mira")
    shots.assert_awaited_once_with("mira")
    # 헤드 전달이 끝나도(헤드 화면을 줄 수 있어도) 위임 직원이 수행 중이면 직원 화면이 우선한다
    head.mem.set_state("delivery", "done")
    head.mem.running.discard(("t_mira", "d_mira", "mira"))
    assert shown(read(BrowserPreview(), head), "atlas")
    # 직원 전달이 모두 끝나면 다시 헤드 화면
    head.mem.running.clear()
    assert shown(read(BrowserPreview(), head), "chief")


def test_no_head_turn_and_no_staff_running_is_empty(head, shots):
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_not_awaited()


def test_other_topic_or_delivery_or_no_head_refused(head, shots):
    head.mem.turn()
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    preview = BrowserPreview()
    assert read(preview, head, topic="other") == EMPTY
    assert read(preview, head, delivery="d_atlas") == EMPTY  # 직원 전달 id로 직접 묻지 않는다
    assert read(preview, head, topic="t_atlas", delivery="d_atlas") == EMPTY
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas", origin_topic_id="other")]
    head.mem.turns.clear()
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
    head.mem.turn()
    shots.side_effect = [VIEW, None]
    preview = BrowserPreview()
    assert shown(read(preview, head), "chief")
    assert read(preview, head) == EMPTY
    assert shots.await_count == 2


@pytest.mark.parametrize("change", ["head", "superseded", "delegated"])
def test_discard_if_owner_changes_during_capture(head, shots, change):
    head.mem.turn()

    async def change_while_capturing(_profile):
        if change == "head":
            head.scope.head.return_value = "other"
        elif change == "superseded":
            head.mem.turn(delivery="d_new")
        else:
            head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
            head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
        return VIEW

    shots.side_effect = change_while_capturing
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_awaited_once_with("chief")


def test_staff_delivery_replaced_on_same_profile_during_capture(head, shots, presses):
    head.mem.turn()
    head.mem.delegations = [Dlg("atlas", "staff", "first")]
    head.mem.running.add(("staff", "first", "atlas"))
    preview = BrowserPreview()
    old = read(preview, head)["frame_id"]

    async def replace_delivery(profile):
        head.mem.delegations.append(Dlg(profile, "staff", "second"))
        head.mem.running.add(("staff", "second", profile))
        return VIEW

    shots.side_effect = replace_delivery
    assert read(preview, head) == EMPTY
    head.mem.running.remove(("staff", "second", "atlas"))
    with pytest.raises(PreviewStale):
        click(preview, head, old)
    presses[0].assert_not_awaited()


def test_direct_handoff_revokes_other_topics_and_inflight_capture(head, shots, presses):
    head.mem.turn()
    head.mem.turn(topic="other", delivery="d2")
    preview = BrowserPreview()
    frame = read(preview, head)["frame_id"]

    async def handoff(_profile):
        preview.revoke("atlas", "staff")
        return VIEW

    shots.side_effect = handoff
    assert read(preview, head, "other", "d2") == EMPTY
    with pytest.raises(PreviewStale):
        click(preview, head, frame)
    presses[0].assert_not_awaited()


def test_direct_handoff_refused_during_preview_input(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame = read(preview, head)["frame_id"]

    async def handoff(*_args):
        with pytest.raises(PermissionError):
            preview.revoke("chief", "topic")
        return True

    presses[0].side_effect = handoff
    assert click(preview, head, frame) == {"clicked": True}
    with pytest.raises(PreviewStale):
        click(preview, head, frame)
    presses[0].assert_awaited_once()


@pytest.fixture
def send_input(shots, monkeypatch):
    shots.return_value = replace(VIEW, loader_id="document",
                                 focus=(("frame",), "element", {"clientWidth": 800, "clientHeight": 600}))
    send = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "preview_input", send)
    return send


@pytest.mark.parametrize("applied", [True, False])
@async_test
async def test_input_consumes_document_even_when_dispatch_fails(head, shots, send_input, applied):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    body = {"frame_id": (await preview.read(*args))["frame_id"], "text": "가"}
    send_input.return_value = applied
    results = await asyncio.gather(preview.input(*args, body), preview.input(*args, body), return_exceptions=True)
    if applied:
        assert results[0] == {"applied": True}
    else:
        assert isinstance(results[0], PreviewStale)
    assert isinstance(results[1], PreviewStale)
    send_input.assert_awaited_once_with(CDP, "P1", WS, "document", body, focus=shots.return_value.focus)


@pytest.mark.parametrize("cause", ["missing_document", "owner", "expired", "replaced", "revoke"])
@async_test
async def test_input_rechecks_frame_before_dispatch(head, shots, send_input, cause):
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock)
    args = head, "topic", "delivery"
    if cause == "missing_document":
        shots.return_value = VIEW
    body = {"frame_id": (await preview.read(*args))["frame_id"], "key": "Tab"}
    if cause == "owner":
        head.mem.delegations = [Dlg("atlas", "staff", "first")]
        head.mem.running.add(("staff", "first", "atlas"))
    elif cause == "expired":
        clock.now += FRAME_TTL + 1
    elif cause == "replaced":
        await preview.read(*args)
    elif cause == "revoke":
        def handoff(_target):
            with pytest.raises(PermissionError):
                preview.revoke("chief", "topic")
            return True

        preview._allowed = handoff
    with pytest.raises(PreviewStale):
        await preview.input(*args, body)
    send_input.assert_not_awaited()


@async_test
async def test_input_blocks_handoff_and_discards_overlapping_capture(head, shots, send_input):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    body = {"frame_id": (await preview.read(*args))["frame_id"], "scroll": 80, "x": 0.2, "y": 0.8}

    async def during_capture(_profile):
        assert await preview.input(*args, body) == {"applied": True}
        return shots.return_value

    shots.side_effect = during_capture
    assert await preview.read(*args) == EMPTY
    shots.side_effect = None
    body["frame_id"] = (await preview.read(*args))["frame_id"]

    async def handoff(*args_cdp, **kwargs):
        with pytest.raises(PermissionError):
            preview.revoke("atlas", "other")
        assert await preview.read(*args) == EMPTY
        return True

    send_input.side_effect = handoff
    assert await preview.input(*args, body) == {"applied": True}


def test_busy_drops_poll_and_cancellation_releases_capture(head, shots):
    head.mem.turn()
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


# -- 73차: 화면 직접 누르기·숫자 키패드 -----------------------------------------------------------------------------
def click(preview, head, frame_id, x=0.5, y=0.75, topic="topic", delivery="delivery"):
    return asyncio.run(preview.click(head, topic, delivery, frame_id, x, y))


def keypad(preview, head, frame_id, digits="000000", topic="topic", delivery="delivery"):
    return asyncio.run(preview.keypad(head, topic, delivery, frame_id, digits))


def test_frame_ids_are_random_and_only_last_is_kept(head, shots):
    head.mem.turn()
    preview = BrowserPreview()
    first, second = read(preview, head)["frame_id"], read(preview, head)["frame_id"]
    assert first != second
    assert list(preview._shots) == [("topic", "delivery")]


def test_click_success_scales_ratio_to_viewport(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert click(preview, head, frame_id) == {"clicked": True}
    assert click(preview, head, frame_id, x=0, y=1) == {"clicked": True}  # 같은 화면으로 여러 번 누를 수 있다
    calls = [c.args for c in presses[0].await_args_list]
    assert calls == [(CDP, "P1", WS, 400.0, 450.0), (CDP, "P1", WS, 0.0, 600.0)]


def test_click_on_delegated_staff_screen(head, shots, presses):
    head.mem.turn(state="done")
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert click(preview, head, frame_id) == {"clicked": True}
    head.mem.running.clear()  # 직원 전달이 끝나면 그 직원 화면은 더 누르지 않는다(주인이 헤드로 바뀐다)
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)
    assert presses[0].await_count == 1
    presses[1].assert_not_awaited()
    assert shown(read(preview, head), "chief")


def test_stale_cases_never_press(head, shots, presses):
    head.mem.turn()
    head.mem.turn(topic="other")
    clock = Clock()
    preview = BrowserPreview(clock=clock)
    old = read(preview, head)["frame_id"]
    current = read(preview, head)["frame_id"]
    other = read(preview, head, topic="other")["frame_id"]
    for frame_id, topic in ((old, "topic"), (other, "topic"), (current, "other"), ("", "topic"), ("frm_x", "topic")):
        with pytest.raises(PreviewStale):
            click(preview, head, frame_id, topic=topic)
        with pytest.raises(PreviewStale):
            keypad(preview, head, frame_id, topic=topic)
    with pytest.raises(PreviewStale):  # 다른 전달
        click(preview, head, current, delivery="d2")
    # 30초가 지나면 만료
    clock.now += FRAME_TTL + 0.1
    with pytest.raises(PreviewStale):
        click(preview, head, current)
    presses[0].assert_not_awaited()
    presses[1].assert_not_awaited()


def test_within_ttl_ok_then_owner_changed_or_superseded_is_stale(head, shots, presses):
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock=clock)
    frame_id = read(preview, head)["frame_id"]
    clock.now += FRAME_TTL - 2
    assert click(preview, head, frame_id) == {"clicked": True}
    # 같은 주제의 화면 주인이 위임 직원으로 바뀌면 그 헤드 화면은 지난 화면이다
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    # 위임이 끝나고 헤드 전달도 끝났어도(답을 기다림) 가장 최근 헤드 전달이면 같은 주인이므로 누른다
    head.mem.delegations = []
    head.mem.running.clear()
    head.mem.set_state("delivery", "done")
    assert keypad(preview, head, frame_id) == {"pressed": 6}
    # 같은 주제에 새 헤드 전달이 시작되면 지난 화면
    head.mem.turn(delivery="d_new")
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    assert presses[0].await_count == 1
    assert presses[1].await_count == 1


def test_target_gone_is_stale(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    presses[0].return_value = False
    presses[1].return_value = None
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)


def test_empty_read_forgets_last_frame(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    shots.return_value = None
    assert read(preview, head) == EMPTY
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    presses[0].assert_not_awaited()


def test_keypad_success_and_not_found(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert keypad(preview, head, frame_id, "123456") == {"pressed": 6}
    assert presses[1].await_args.args == (CDP, "P1", WS, "123456", 800, 600)
    presses[1].return_value = browser_cdp.KEYPAD_NOT_FOUND
    with pytest.raises(KeypadNotFound):
        keypad(preview, head, frame_id, "123456")


# -- 브라우저를 쓴 전달에서만 미리보기(handoff 8절 기대 주인 표, AC-1·AC-4) ---------------------------------------------
H = ("chief", "topic", "delivery")
S2 = ("s2", "t_s2", "d_s2")
S1 = ("s1", "t_s1", "d_s1")


def _staff(head, owner, spec, blocked):
    """`spec`: 수행 여부(`run`·`idle`·`closed`), 브라우저 사용(`used`·`unused`), 차단(`blocked`)을 `_`로 잇는다."""
    if not spec:
        return
    parts = spec.split("_")
    profile, topic, delivery = owner
    head.mem.delegations.append(Dlg(profile, topic, delivery, state="reported" if "closed" in parts else "sent"))
    if "run" in parts or "closed" in parts:
        head.mem.running.add((topic, delivery, profile))
    if "unused" in parts:
        head.mem.unused.add((topic, delivery, profile))
    if "blocked" in parts:
        blocked.add((profile, topic))


# 열: 표 번호, 헤드 있음, 헤드 차단, S2, S1(먼저 위임), 최근 헤드 전달, 헤드 썼음, 새 주인(표에서 옮긴 값).
OWNER_TABLE = [
    (1, False, False, "run_used", "", True, True, None),
    (2, True, True, "run_used", "", True, True, None),
    (3, True, False, "", "", True, True, ("chief", "topic", "delivery")),
    (4, True, False, "", "", True, False, None),
    (5, True, False, "", "", False, True, None),
    (6, True, False, "run_used", "", True, True, ("s2", "t_s2", "d_s2")),
    (7, True, False, "run_unused", "", True, True, None),
    (8, True, False, "run_used_blocked", "", True, True, None),
    (9, True, False, "idle_used", "", True, True, ("chief", "topic", "delivery")),
    (10, True, False, "idle_used", "", True, False, None),
    (11, True, False, "run_unused", "run_used", True, True, None),
    (12, True, False, "run_used", "run_used", True, True, ("s2", "t_s2", "d_s2")),
    (13, True, False, "idle_used", "run_used", True, True, ("s1", "t_s1", "d_s1")),
    (14, True, False, "idle_used", "run_unused", True, True, None),
    (15, True, False, "idle_used", "run_used_blocked", True, True, None),
    (16, True, False, "run_used", "", False, False, ("s2", "t_s2", "d_s2")),
    (17, True, False, "run_used_blocked", "run_used", True, True, None),
    (18, True, False, "closed_used", "", True, True, ("chief", "topic", "delivery")),
    (19, True, False, "run_unused", "", False, False, None),
]


@pytest.mark.parametrize("row, has_head, head_blocked, s2, s1, latest, head_used, expected", OWNER_TABLE,
                         ids=[f"row{r[0]}" for r in OWNER_TABLE])
def test_owner_table(head, shots, row, has_head, head_blocked, s2, s1, latest, head_used, expected):
    """AC-10: 새 주인은 지금 규칙의 주인이거나 없음이며, 브라우저를 쓰지 않은 후보 대신 다른 후보로 넘어가지 않는다."""
    blocked: set[tuple[str, str]] = set()
    if not has_head:
        head.scope.head.return_value = None
    if head_blocked:
        blocked.add(("chief", "topic"))
    head.mem.turn(state="done")
    if not latest:
        head.mem.turn(delivery="d_newer")
    if not head_used:
        head.mem.unused.add(("topic", "delivery", "chief"))
    _staff(head, S1, s1, blocked)
    _staff(head, S2, s2, blocked)
    preview = BrowserPreview(blocked=lambda profile, topic: (profile, topic) in blocked)
    assert preview._owner(head, "topic", "delivery") == expected
    result = read(BrowserPreview(blocked=lambda profile, topic: (profile, topic) in blocked), head)
    if expected is None:
        assert result == EMPTY
        shots.assert_not_awaited()
    else:
        assert shown(result, expected[0])
        shots.assert_awaited_once_with(expected[0])


@pytest.mark.parametrize("state", ["running", "done"])
def test_latest_head_turn_without_browser_is_empty_and_never_captured(head, shots, state):
    """AC-1: 가장 최근 헤드 전달이라도 브라우저 도구를 시작한 적이 없으면 화면을 찍지 않는다."""
    head.mem.turn(state=state)
    head.mem.unused.add(("topic", "delivery", "chief"))
    assert read(BrowserPreview(), head) == EMPTY
    shots.assert_not_awaited()


@pytest.mark.parametrize("lost", [False, True], ids=["control", "lost"])
@pytest.mark.parametrize("action", ["click", "keypad", "input", "take"])
@async_test
async def test_operation_after_browser_use_lost_is_stale_and_never_sent(head, shots, presses, monkeypatch, action,
                                                                        lost):
    """AC-4: 매개변수마다 새 준비(새 미리보기, 조회 한 번으로 받은 소비되지 않은 `frame_id`, 권한 없음, 30초 안, 같은
    대상)를 쓴다. 대조군과 상실군의 차이는 화면 발급 뒤 사용 값 하나뿐이다."""
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock)
    args = head, "topic", "delivery"
    shots.return_value = replace(VIEW, loader_id="doc")
    send = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "preview_input", send)
    frame = (await preview.read(*args))["frame_id"]
    shots.assert_awaited_once_with("chief")
    clock.now += 1
    if lost:
        head.mem.unused.add(("topic", "delivery", "chief"))
    operations = {
        "click": (lambda: preview.click(*args, frame, 0.5, 0.5), {"clicked": True}, presses[0]),
        "keypad": (lambda: preview.keypad(*args, frame, "123456"), {"pressed": 6}, presses[1]),
        "input": (lambda: preview.input(*args, {"frame_id": frame, "key": "Tab"}), {"applied": True}, send),
    }
    try:
        if action == "take":
            take = {"action": "take", "frame_id": frame}
            if lost:
                with pytest.raises(PreviewStale):
                    preview.control(*args, take, control=CONTROL)
                assert preview._manual is None
                with browser_control.take_browser("chief"):
                    pass  # 권한이 생기지 않았으므로 브라우저를 가져갈 수 있다
            else:
                assert preview.control(*args, take, control=CONTROL) == {"owner": "user"}
                assert preview._manual is not None
            sent = []
        else:
            call, success, fake = operations[action]
            if lost:
                with pytest.raises(PreviewStale):
                    await call()
                fake.assert_not_awaited()
            else:
                assert await call() == success
                fake.assert_awaited_once()
            sent = [fake]
        for other in (presses[0], presses[1], send):
            if other not in sent:
                other.assert_not_awaited()
        if lost:
            assert preview._shots == {}
            assert await preview.read(*args) == EMPTY
            shots.assert_awaited_once()
    finally:
        preview.revoke("chief", "topic")


# -- 74차: 실제 DB에서 가장 최근 헤드 전달 판정 ------------------------------------------------------------------------
def test_memory_store_preview_latest_head(tmp_path):
    from harness import TestClock
    from hejo_app.head.memory_store import MemoryStore
    from hejo_app.store import Store

    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    try:
        mem = MemoryStore(store)
        t0 = "2026-01-01T00:00:00Z"
        store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', '프로젝트', ?, ?)", (t0, t0))
        for no, tid in enumerate(("t1", "t2"), 1):
            store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES (?, 'p', ?, '주제', ?, ?)",
                      (tid, no, t0, t0))
        n = 0

        def delivery(topic, profile, state, steer_of=None):
            nonlocal n
            n += 1
            mid, sid, did = f"m{n}", f"ts_{topic}_{profile}", f"d{n}"
            store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) "
                      "VALUES (?, ?, ?, 'user', '본문', 'completed', ?)", (mid, topic, n, t0))
            store.run("INSERT OR IGNORE INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, ?)",
                      (sid, topic, profile, t0))
            store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, "
                      "created_at, steer_of) VALUES (?, ?, ?, 'p', ?, ?, ?, ?, ?)", (did, mid, topic, profile, sid, state, t0, steer_of))
            return did

        def state(did, value):
            store.run("UPDATE deliveries SET state = ? WHERE id = ?", (value, did))

        assert not mem.preview_latest_head("t1", "nope", "chief")
        first = delivery("t1", "chief", "failed")
        assert mem.preview_latest_head("t1", first, "chief")  # 끝난(실패한) 전달도 가장 최근이면 준다
        assert not mem.preview_latest_head("t2", first, "chief")
        assert not mem.preview_latest_head("t1", first, "atlas")
        queued = delivery("t1", "chief", "queued")
        assert not mem.preview_latest_head("t1", queued, "chief")
        assert mem.preview_latest_head("t1", first, "chief")  # 대기 중인 전달은 후보가 아니다
        delivery("t1", "atlas", "running")  # 다른 프로필의 전달
        delivery("t2", "chief", "running")  # 다른 주제의 헤드 전달
        steer = delivery("t1", "chief", "running", steer_of=first)  # 끼어들기는 후보가 아니다
        assert mem.preview_latest_head("t1", first, "chief")
        assert not mem.preview_latest_head("t1", steer, "chief")
        state(queued, "running")
        assert mem.preview_latest_head("t1", queued, "chief") and not mem.preview_latest_head("t1", first, "chief")
        state(queued, "done")
        assert mem.preview_latest_head("t1", queued, "chief")
    finally:
        store.close()


# -- 공개 경로: 본문 검사와 오류 모양 ------------------------------------------------------------------------------------
BASE = "/topics/topic/deliveries/delivery/browser-preview"


@async_test
async def test_manual_http_control_requires_one_header_and_never_caches(hermes_home, shots, presses, caplog, activate):
    shots.return_value = replace(VIEW, loader_id="doc")
    headers = {"X-Hejo-Control": CONTROL}
    path = BASE + "/control"
    async with make_env(hermes_home) as env:
        preview = env.runtime.service.head.browser_preview
        preview._owner = lambda *_: ("chief", "topic", "delivery")
        frame = (await env.get(BASE)).json()["frame_id"]
        take = {"action": "take", "frame_id": frame}
        for body in ([], {"action": "take"}, dict(take, action="release"), dict(take, extra=1)):
            response = await env.request("POST", path, body=body, headers=headers)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
            assert response.headers["cache-control"] == "no-store"
        for invalid in (None, {"X-Hejo-Control": CONTROL.upper()}, list(headers.items()) * 2):
            response = await env.request("POST", path, body=take, headers=invalid)
            assert response.status_code == 409 and response.json()["error"]["code"] == "preview_stale"
        response = await env.request("POST", path, body=take, headers=headers)
        assert response.status_code == 200 and response.json() == {"owner": "user"}
        assert response.headers["cache-control"] == "no-store"
        try:
            for wrong in (None, {"X-Hejo-Control": OTHER_CONTROL}, list(headers.items()) * 2):
                response = await env.request("GET", BASE, headers=wrong)
                assert response.status_code == 409 and response.json()["error"]["code"] == "preview_stale"
                assert response.headers["cache-control"] == "no-store"
            frame = (await env.request("GET", BASE, headers=headers)).json()["frame_id"]
            click_body = {"frame_id": frame, "x": 0.5, "y": 0.5}
            assert (await env.post(BASE + "/click", click_body)).status_code == 409
            response = await env.request("POST", BASE + "/click", headers=headers, body=click_body)
            assert response.status_code == 200 and response.json() == {"clicked": True}
            presses[0].assert_awaited_once()
            response = await env.request("POST", path, body={"action": "release"}, headers=headers)
            assert response.status_code == 200 and response.json() == {"owner": "ai"}
            assert response.headers["cache-control"] == "no-store"
            assert (await env.get(BASE)).json()["frame"]
        finally:
            preview.revoke("chief", "topic")
    assert CONTROL not in caplog.text and OTHER_CONTROL not in caplog.text
    activate.assert_awaited_once_with(CDP, "P1", WS, "doc")


@async_test
async def test_manual_stream_wheel_reuses_document_but_consumes_picture(head, shots, send_input, monkeypatch):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = Mock(read=AsyncMock(return_value=shots.return_value))
    wheel = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "preview_wheel", wheel)
    initial = await preview.read(*args, stream=stream)
    assert "scroll_id" not in initial
    preview.control(*args, {"action": "take", "frame_id": initial["frame_id"]}, control=CONTROL)
    try:
        assert "scroll_id" not in await preview.read(*args, control=CONTROL)
        opts = dict(stream=stream, control=CONTROL)
        frame = await preview.read(*args, **opts)
        assert frame["scroll_seq"] == 0
        stream.invalidate.reset_mock()
        body = dict(scroll_id=frame["scroll_id"], scroll_seq=1, scroll=80, x=0.2, y=0.8)
        with pytest.raises(PreviewStale):
            await preview.input(*args, body, control=OTHER_CONTROL)
        assert await preview.input(*args, body, control=CONTROL) == {"applied": True}
        for seq in (1, 3):
            with pytest.raises(PreviewStale):
                await preview.input(*args, dict(body, scroll_seq=seq), control=CONTROL)
        assert await preview.input(*args, dict(body, scroll_seq=2), control=CONTROL) == {"applied": True}
        with pytest.raises(PreviewStale):
            await preview.click(*args, frame["frame_id"], 0.2, 0.8, control=CONTROL)
        fresh = await preview.read(*args, **opts)
        assert fresh["scroll_id"] == frame["scroll_id"] and fresh["scroll_seq"] == 2
        assert fresh["frame_id"] != frame["frame_id"]
        stream.invalidate.assert_not_called()
        with pytest.raises(PreviewStale):
            await preview.input(*args, dict(frame_id=frame["frame_id"], key="Tab"), control=CONTROL)
        assert await preview.input(*args, dict(frame_id=fresh["frame_id"], key="Tab"), control=CONTROL)
        send_input.assert_awaited_once()
        frame = await preview.read(*args, **opts)
        preview.close_stream(stream)
        with pytest.raises(PreviewStale):
            await preview.input(*args, dict(body, scroll_id=frame["scroll_id"]), control=CONTROL)
        assert wheel.await_count == 2
    finally:
        preview.control(*args, {"action": "release"}, control=CONTROL)


@async_test
async def test_overlapping_wheels_keep_sending_pictures_without_click_rights(head, shots, send_input, monkeypatch):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = Mock(read=AsyncMock(return_value=shots.return_value))
    wheel = AsyncMock(return_value=True)
    monkeypatch.setattr(browser_cdp, "preview_wheel", wheel)
    initial = await preview.read(*args, stream=stream)
    preview.control(*args, {"action": "take", "frame_id": initial["frame_id"]}, control=CONTROL)
    try:
        opts = dict(stream=stream, control=CONTROL)
        frame = await preview.read(*args, **opts)
        body = dict(scroll_id=frame["scroll_id"], scroll=80, x=0.2, y=0.8)

        async def overlap(profile, target):
            await preview.input(*args, dict(body, scroll_seq=seq), control=CONTROL)
            return replace(shots.return_value, jpeg=bytes([seq]))

        stream.read.side_effect = overlap
        for seq in range(1, 5):
            moving = await preview.read(*args, **opts)
            assert base64.b64decode(moving["frame"]) == bytes([seq])
            assert moving["scroll_seq"] == seq - 1 and moving["scroll_id"] == frame["scroll_id"]
            with pytest.raises(PreviewStale):
                await preview.input(*args, dict(frame_id=moving["frame_id"], key="Tab"), control=CONTROL)
        stream.read.side_effect = None
        assert (await preview.read(*args, **opts))["scroll_seq"] == 4
        wheel.return_value = False
        for seq in (5, 6):
            with pytest.raises(PreviewStale):
                await preview.input(*args, dict(body, scroll_seq=seq), control=CONTROL)
        assert wheel.await_count == 5
        assert (await preview.read(*args, **opts))["scroll_id"] != frame["scroll_id"]
    finally:
        preview.control(*args, {"action": "release"}, control=CONTROL)


@async_test
async def test_stream_same_frame_reusable_until_consumed_and_pinned_on_take(head, shots, send_input, activate):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = Mock(read=AsyncMock(return_value=shots.return_value))
    frame = (await preview.read(*args, stream=stream))["frame_id"]
    stream.read.side_effect = asyncio.CancelledError
    with pytest.raises(asyncio.CancelledError):
        await preview.read(*args, stream=stream)
    stream.read.side_effect = None
    take = {"action": "take", "frame_id": frame}
    assert await preview.control_async(*args, take, control=CONTROL) == {"owner": "user"}
    try:
        opts = dict(stream=stream, control=CONTROL)
        assert (await preview.read(*args, **opts))["frame_id"] == frame
        stream.read.assert_awaited_with("chief", target=(CDP, "P1", WS))
        stream.invalidate.reset_mock()
        body = {"frame_id": frame, "key": "Tab"}

        async def overlap(profile, target):
            await preview.input(*args, body, control=CONTROL)
            stream.read.side_effect = None
            return replace(VIEW, jpeg=b"superseded")

        stream.read.side_effect = overlap
        next_frame = await preview.read(*args, **opts)
        assert next_frame["frame"] == FRAME and next_frame["frame_id"] != frame
        stream.invalidate.assert_called_once_with()
        with pytest.raises(PreviewStale):
            await preview.input(*args, body, control=CONTROL)
        send_input.assert_awaited_once()
        for changes in (dict(focus=(("other",), *shots.return_value.focus[1:])), dict(loader_id="next"),
                        dict(jpeg=b"changed"), dict(width=500)):
            stream.read.return_value = replace(stream.read.return_value, **changes)
            previous = next_frame
            next_frame = await preview.read(*args, **opts)
            assert next_frame["frame_id"] != previous["frame_id"]
        stream.read.return_value = replace(VIEW, target_id="other")
        with pytest.raises(PreviewStale):
            await preview.read(*args, **opts)
        with pytest.raises(PreviewStale):
            await preview.click(*args, next_frame["frame_id"], 0, 0, control=CONTROL)
        activate.assert_awaited_once_with(CDP, "P1", WS, "document")
    finally:
        await preview.control_async(*args, {"action": "release"}, control=CONTROL)


@pytest.mark.parametrize("failure", ["activation", "owner", "cancel"])
@async_test
async def test_failed_activation_rolls_back_exclusive_control(head, shots, activate, failure):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    shots.return_value = replace(VIEW, loader_id="doc")
    frame = (await preview.read(*args))["frame_id"]

    async def change(*_):
        with pytest.raises(ScreenStale):
            browser_control.take_browser("chief")
        if failure == "cancel":
            raise asyncio.CancelledError
        if failure == "owner":
            head.mem.turn(delivery="other")
            return True
        return False

    activate.side_effect = change
    with pytest.raises(asyncio.CancelledError if failure == "cancel" else PreviewStale):
        await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    with browser_control.take_browser("chief"):
        with pytest.raises(PreviewStale):
            await preview.read(*args, control=CONTROL)


@async_test
async def test_release_during_stream_capture_discards_pending_picture(head, shots, send_input, activate):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)

    async def release(profile, target):
        assert target == (CDP, "P1", WS)
        assert await preview.control_async(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
        return shots.return_value

    stream = Mock(read=AsyncMock(side_effect=release))
    with pytest.raises(PreviewStale):
        await preview.read(*args, stream=stream, control=CONTROL)
    with pytest.raises(PreviewStale):
        await preview.input(*args, {"frame_id": frame, "key": "Tab"})
    send_input.assert_not_awaited()


@async_test
async def test_release_waits_for_input(head, shots, send_input, activate):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    entered, finish = asyncio.Event(), asyncio.Event()

    async def pause(*_, **kwargs):
        entered.set()
        await finish.wait()
        return True

    send_input.side_effect = pause
    body = {"frame_id": frame, "key": "Tab"}
    action = asyncio.create_task(preview.input(*args, body, control=CONTROL))
    await entered.wait()
    release = asyncio.create_task(preview.control_async(*args, {"action": "release"}, control=CONTROL))
    await asyncio.sleep(0)
    try:
        assert not release.done()
        with pytest.raises(ScreenStale):
            browser_control.take_browser("chief")
    finally:
        finish.set()
    assert await action == {"applied": True}
    assert await release == {"owner": "ai"}
    assert browser_control.wait_for_browser("chief")


@async_test
async def test_routes_validate_body_and_map_errors(tmp_path, presses, caplog):
    caplog.set_level("DEBUG")
    async with make_env(tmp_path / "home") as env:
        preview = env.runtime.service.head.browser_preview
        owner = ("chief", "topic", "delivery")
        preview._owner = lambda _head, _topic, _delivery: owner
        bad_click = [None, [], {"frame_id": "f", "x": 0.5}, {"frame_id": "f", "x": 0.5, "y": 0.5, "z": 1},
                     {"frame_id": "", "x": 0.5, "y": 0.5}, {"frame_id": "f" * 129, "x": 0.5, "y": 0.5},
                     {"frame_id": 1, "x": 0.5, "y": 0.5}, {"frame_id": "f", "x": True, "y": 0.5},
                     {"frame_id": "f", "x": -0.1, "y": 0.5}, {"frame_id": "f", "x": 0.5, "y": 1.01},
                     {"frame_id": "f", "x": "0.5", "y": 0.5}]
        for body in bad_click:
            response = await env.request("POST", BASE + "/click", body=body)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", body
            assert response.headers["cache-control"] == "no-store"
        for digits in ("", "1234567890123", "12a", "１２", 123, None, "12\n"):
            response = await env.request("POST", BASE + "/keypad", body={"frame_id": "f", "digits": digits})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", digits
        response = await env.request("POST", BASE + "/keypad", body={"frame_id": "f", "digits": "1"}, query={"tab": "x"})
        assert response.status_code == 400 and response.json()["error"]["details"] == {"field": "query"}
        response = await env.request("POST", BASE + "/keypad", body={"frame_id": "f", "digits": "1", "x": 1})
        assert response.status_code == 400
        # 화면을 내준 적이 없으면 지난 화면이다
        for path, body in (("/click", {"frame_id": "frm_x", "x": 0, "y": 1}), ("/keypad", {"frame_id": "frm_x", "digits": "975310"})):
            response = await env.request("POST", BASE + path, body=body)
            assert response.status_code == 409 and response.json()["error"]["code"] == "preview_stale"
            assert response.headers["cache-control"] == "no-store"
        presses[0].assert_not_awaited()
        presses[1].assert_not_awaited()
        # 화면을 내준 뒤에는 누른다
        preview._shots[("topic", "delivery")] = _Shot("frm_ok", owner, CDP, "P1", WS, 800, 600, preview._clock())
        response = await env.request("POST", BASE + "/click", body={"frame_id": "frm_ok", "x": 1, "y": 0})
        assert response.status_code == 200 and response.json() == {"clicked": True}
        assert response.headers["cache-control"] == "no-store"
        assert presses[0].await_args.args == (CDP, "P1", WS, 800.0, 0.0)
        response = await env.request("POST", BASE + "/keypad", body={"frame_id": "frm_ok", "digits": "975310"})
        assert response.status_code == 200 and response.json() == {"pressed": 6}
        presses[1].return_value = browser_cdp.KEYPAD_NOT_FOUND
        response = await env.request("POST", BASE + "/keypad", body={"frame_id": "frm_ok", "digits": "975310"})
        assert response.status_code == 409 and response.json() == {"error": {
            "code": "keypad_not_found", "message": "숫자 버튼을 찾지 못했습니다. 화면을 직접 눌러 입력하세요.", "details": {}}}
        assert "975310" not in response.text
    assert "975310" not in caplog.text
