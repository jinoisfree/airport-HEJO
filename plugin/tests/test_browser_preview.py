"""헤드 브라우저 미리보기의 화면 주인 선택(헤드·위임 직원)과 격리, 73차 화면 누르기·숫자 키패드의 `frame_id` 확인.
화면 읽기·누르기는 대역으로 바꾸고 실제 브라우저는 부르지 않는다."""

from __future__ import annotations

import asyncio
import base64
import time
from contextlib import suppress
from dataclasses import dataclass, replace
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_activity, browser_cdp, browser_control
from hejo_app.head.browser_cast import CastFrame, PointerEvent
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

    def _head_turns(self, topic_id, profile):
        return [t[1] for t in self.turns if t[0] == topic_id and t[2] == profile and t[3] != "queued"]

    def preview_head_turn(self, topic_id, delivery_id, profile):
        return delivery_id in self._head_turns(topic_id, profile)

    def preview_superseded(self, topic_id, delivery_id, profile):
        order = [t[1] for t in self.turns]
        later = [d for d in self._head_turns(topic_id, profile)
                 if delivery_id in order and order.index(d) > order.index(delivery_id)]
        return any(self.preview_browser_used(topic_id, d, profile) for d in later) or any(
            self.preview_browser_used(d.target_topic_id, d.target_delivery_id, d.target_profile)
            for d in self.delegations if d.origin_delivery_id in later)

    def delegations_linked(self, delivery_id):
        return [("sent", d) for d in self.delegations if d.origin_delivery_id == delivery_id]

    def hermes_session(self, topic_id, profile):
        return {("topic", "chief"): "sess_chief"}.get((topic_id, profile))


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


class FakeStream:
    """`browser_cdp.PreviewStream` 대역. 화면·포인터는 `events`로 밀어 넣고 휠은 순번만 기록한다(처리 응답은 `hold`로 보류)."""

    def __init__(self, view, *, small=False):
        self.view = view
        self.small = small
        self.target = None
        self.lock = asyncio.Lock()
        self.wheels = browser_cdp._Wheels()
        self.events: asyncio.Queue = asyncio.Queue()
        self.latest = 0
        self.valid = True
        self.alerted = False
        self.reads = 0
        self.sent: list[int] = []
        self.futures: list[asyncio.Future] = []
        self.hold = False
        self.watching: list[int] = []
        self.unwatched = 0
        self.accept = None
        self.dropped = False
        self.closed = 0

    async def verified(self, profile, target=None):
        self.reads += 1
        view = self.view
        if view is not None:
            self.target = view.cdp_url, view.target_id, view.ws_url
        return view

    async def next_events(self, after, timeout, *, pointer):
        try:
            async with asyncio.timeout(timeout):
                item = await self.events.get()
        except TimeoutError:
            return []
        if isinstance(item, BaseException):
            raise item
        if isinstance(item, CastFrame):
            self.latest = item.seq
            return [item]
        # 실제 수신 작업처럼 리스너가 있을 때만, 판정을 통과한 이벤트만 받는다.
        if not pointer or self.accept is None or not self.accept(item):
            return []
        return [item]

    async def watch(self, generation, accept):
        self.accept = accept
        self.watching.append(generation)
        return True

    async def unwatch(self):
        self.accept = None
        self.unwatched += 1

    async def wheel(self, target, binding, focus, body):
        if target != self.target or not focus or not self.valid:
            raise browser_cdp._Refused("stale")
        await self.wheels.room()
        self.sent.append(body["scroll_seq"])
        future = asyncio.get_running_loop().create_future()
        self.futures.append(future)
        self.wheels.track(future, body["scroll_seq"], lambda: self.valid)
        if not self.hold:
            future.set_result({})

    async def settle(self):
        if not await self.wheels.settle():
            self.dropped = True

    async def delivered(self):
        self.flushes = getattr(self, "flushes", 0) + 1

    async def reset(self):
        await self.close()
        self.target = None

    async def close(self):
        self.closed += 1


def moved(seq, image=None, stamp=0.0):
    return CastFrame(seq, image or b"\xff\xd8\xff" + bytes([seq]) + b"\xff\xd9", stamp, 800, 600, 0.0)


async def collect(records, queue):
    try:
        async for record in records:
            await queue.put(record)
    except Exception as exc:  # noqa: BLE001 - 시험이 확인한다
        await queue.put(exc)


async def next_record(queue, timeout=2.0):
    item = await asyncio.wait_for(queue.get(), timeout)
    if isinstance(item, Exception):
        raise item
    return item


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
    log = []
    preview = BrowserPreview(touched=lambda target, active: log.append(active))
    args = (head, "topic", "delivery")
    frame = (await preview.read(*args))["frame_id"]
    preview.control(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    try:
        assert not await asyncio.wait_for(asyncio.to_thread(browser_control.wait_for_browser, "chief"), 3)
        assert browser_control.wait_for_browser("chief")
        assert log == [True, False]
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


def test_newer_head_turn_replaces_old_turn_only_when_it_uses_the_browser(head, shots, presses):
    head.mem.turn()
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    head.mem.set_state("delivery", "done")
    head.mem.turn(delivery="d_new")
    head.mem.unused.add(("topic", "d_new", "chief"))
    # 새 답이 브라우저를 쓰기 전까지 이전 화면이 살아 있고 조작도 된다. 새 답에는 화면이 없다.
    assert click(preview, head, frame_id) == {"clicked": True}
    assert keypad(preview, head, frame_id, "123456") == {"pressed": 6}
    assert read(preview, head, delivery="d_new") == EMPTY
    frame_id = read(preview, head)["frame_id"]
    presses[0].reset_mock()
    presses[1].reset_mock()
    head.mem.unused.clear()
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)
    assert read(preview, head) == EMPTY
    assert shown(read(preview, head, delivery="d_new"), "chief")
    presses[0].assert_not_awaited()
    presses[1].assert_not_awaited()
    # 다른 주제의 헤드 전달이나 다른 프로필의 전달은 이 주제의 화면을 밀어내지 않는다
    head.mem.turn(topic="other", delivery="d_other")
    head.mem.turn(delivery="d_staff", profile="atlas")
    assert shown(read(preview, head, delivery="d_new"), "chief")
    # 그 뒤에 브라우저를 쓰지 않는 답이 또 생겨도 처음 답은 되살아나지 않는다
    head.mem.turn(delivery="d_last")
    head.mem.unused.add(("topic", "d_last", "chief"))
    assert read(preview, head) == EMPTY
    assert shown(read(preview, head, delivery="d_new"), "chief")


@pytest.mark.parametrize("case", ["running", "finished", "old_staff_running"])
def test_staff_of_a_newer_turn_supersedes_old_turn(head, shots, case):
    """새 답이 맡긴 직원이 브라우저를 시작하면 끝난 뒤에도 밀려난 채다. 이전 답의 직원이 아직 수행 중이어도 같다."""
    head.mem.turn(state="done")
    preview = BrowserPreview()
    if case == "old_staff_running":
        head.mem.delegations.append(Dlg("atlas", "t_atlas", "d_atlas"))
        head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    head.mem.turn(delivery="d_new")
    staff = "t_mira", "d_mira", "mira"
    head.mem.unused |= {("topic", "d_new", "chief"), staff}
    task = Dlg("mira", "t_mira", "d_mira", origin_delivery_id="d_new")
    head.mem.delegations.append(task)
    head.mem.running.add(staff)
    assert shown(read(preview, head), "atlas" if case == "old_staff_running" else "chief")
    head.mem.unused.discard(staff)
    if case == "finished":
        head.mem.running.discard(staff)
        task.state = "reported"
    shots.reset_mock()
    assert read(preview, head) == EMPTY
    shots.assert_not_awaited()
    assert read(preview, head, delivery="d_new") == EMPTY if case == "finished" else shown(
        read(preview, head, delivery="d_new"), "mira")


async def _taken(preview, head):
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    return args


@pytest.mark.parametrize("newer", ["head", "staff"])
@async_test
async def test_manual_control_outlives_newer_browser_use_until_release(head, shots, presses, send_input, activate,
                                                                      newer):
    head.mem.turn(state="done")
    preview = BrowserPreview()
    args = await _taken(preview, head)
    try:
        head.mem.turn(delivery="d_new")
        if newer == "staff":
            head.mem.unused.add(("topic", "d_new", "chief"))
            head.mem.delegations.append(Dlg("mira", "t_mira", "d_mira", origin_delivery_id="d_new"))
            head.mem.running.add(("t_mira", "d_mira", "mira"))
        for act in (lambda frame: preview.click(*args, frame, .5, .5, control=CONTROL),
                    lambda frame: preview.input(*args, {"frame_id": frame, "text": "가"}, control=CONTROL)):
            frame = await preview.read(*args, control=CONTROL)
            assert shown(frame, "chief")
            await act(frame["frame_id"])
        assert preview._recheck(head, args[1:], CONTROL, preview._manual) == ("chief", "topic", "delivery")
        presses[0].assert_awaited_once()
        send_input.assert_awaited_once()
        with pytest.raises(PreviewStale):  # 조작 중에는 새 답의 화면을 열지 않는다
            await preview.read(head, "topic", "d_new")
    finally:
        assert await preview.control_async(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
    assert await preview.read(*args) == EMPTY
    assert shown(await preview.read(head, "topic", "d_new"), "chief" if newer == "head" else "mira")


@pytest.mark.parametrize("change", ["staff", "head", "blocked", "queued"])
@async_test
async def test_manual_control_still_ends_when_its_own_screen_is_taken_over(head, shots, send_input, activate, change):
    """조작 중에는 밀려남만 미룬다. 같은 답의 직원, 헤드 변경, 인증, 전달 자격 상실은 권한을 끝낸다."""
    blocked = set()
    head.mem.turn(state="done")
    preview = BrowserPreview(blocked=lambda profile, topic: (profile, topic) in blocked)
    args = await _taken(preview, head)
    head.mem.turn(delivery="d_new")
    frame = (await preview.read(*args, control=CONTROL))["frame_id"]
    if change == "staff":
        head.mem.delegations.append(Dlg("atlas", "staff", "task"))
        head.mem.running.add(("staff", "task", "atlas"))
    elif change == "head":
        head.scope.head.return_value = "other"
    elif change == "blocked":
        blocked.add(("chief", "topic"))
    else:
        head.mem.set_state("delivery", "queued")
    try:
        with pytest.raises(PreviewStale):
            await preview.input(*args, {"frame_id": frame, "text": "가"}, control=CONTROL)
        with pytest.raises(PreviewStale):
            await preview.read(*args, control=CONTROL)
        send_input.assert_not_awaited()
    finally:
        preview.revoke("chief", "topic")


def test_queued_turn_is_empty_and_does_not_hide_previous(head, shots):
    head.mem.turn(state="done")
    head.mem.turn(delivery="d_queued", state="queued")
    preview = BrowserPreview()
    assert read(preview, head, delivery="d_queued") == EMPTY
    assert shown(read(preview, head), "chief")  # 아직 시작하지 않은 전달은 밀어내지 않는다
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
    # 위임이 끝나고 헤드 전달도 끝났어도(답을 기다림) 밀려나지 않았으면 같은 주인이므로 누른다
    head.mem.delegations = []
    head.mem.running.clear()
    head.mem.set_state("delivery", "done")
    assert keypad(preview, head, frame_id) == {"pressed": 6}
    # 같은 주제의 새 헤드 전달이 브라우저를 시작하면 지난 화면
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


# 열: 표 번호, 헤드 있음, 헤드 차단, S2, S1(먼저 위임), 밀려나지 않음, 헤드 썼음, 새 주인(표에서 옮긴 값).
# 16행은 2026-12-24 '밀려남' 규칙으로 바꿨다: 뒤의 답이 브라우저를 쓰면 앞선 답의 직원 화면도 주지 않는다.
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
    (16, True, False, "run_used", "", False, False, None),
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
    """AC-1: 밀려나지 않은 헤드 전달이라도 브라우저 도구를 시작한 적이 없으면 화면을 찍지 않는다."""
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


# -- 실제 DB에서 헤드 전달과 밀려남 판정 --------------------------------------------------------------------------------
def test_memory_store_preview_head_turn_and_superseded(tmp_path):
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

        def used(did, value=1):
            store.run("UPDATE deliveries SET browser_used = ? WHERE id = ?", (value, did))

        def delegate(origin, target, state):
            store.run("INSERT INTO head_delegations(id, head_profile, origin_topic_id, origin_message_id, origin_delivery_id, "
                      "origin_session_id, target_profile, target_topic_id, target_message_id, target_delivery_id, digest, state, "
                      "created_at) VALUES (?, 'chief', 't1', 'm1', ?, 's', 'atlas', 't2', 'm1', ?, 'x', ?, ?)",
                      ("dlg_" + target, origin, target, state, t0))

        def turn(did, topic="t1", profile="chief"):
            return mem.preview_head_turn(topic, did, profile)

        def superseded(did, topic="t1", profile="chief"):
            return mem.preview_superseded(topic, did, profile)

        assert not turn("nope") and not superseded("nope")
        first = delivery("t1", "chief", "failed")
        used(first)
        assert turn(first) and not superseded(first)  # 끝난(실패한) 전달도 준다
        assert not turn(first, topic="t2") and not turn(first, profile="atlas")
        queued = delivery("t1", "chief", "queued")
        used(queued)
        assert not turn(queued) and not superseded(first)  # 대기 중인 전달은 후보도 아니고 밀어내지도 않는다
        used(delivery("t1", "atlas", "running"))  # 다른 프로필의 전달
        used(delivery("t2", "chief", "running"))  # 다른 주제의 헤드 전달
        steer = delivery("t1", "chief", "running", steer_of=first)
        used(steer)
        assert not turn(steer) and not superseded(first)  # 끼워 넣은 전달도 같다
        used(queued, 0)
        state(queued, "running")
        assert turn(first) and turn(queued) and not superseded(first)  # 브라우저를 쓰지 않은 답은 밀어내지 않는다
        used(queued)
        assert superseded(first) and not superseded(queued)
        state(queued, "done")
        assert superseded(first)
        # 새 답이 맡긴 위임은 상태와 관계없이, 대상 전달이 브라우저를 시작했을 때만 밀어낸다
        for value in ("sent", "reporting", "reported", "skipped"):
            before = delivery("t1", "chief", "done")
            later = delivery("t1", "chief", "done")
            staff = delivery("t2", "atlas", "done")
            delegate(later, staff, value)
            assert not superseded(before)
            used(staff)
            assert superseded(before) and not superseded(later)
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
            # 새 답이 브라우저를 쓴 것은 조작 중에는 권한을 끝내지 않는다. 같은 답의 직원이 넘겨받으면 끝난다.
            head.mem.turn(delivery="other")
            head.mem.delegations.append(Dlg("atlas", "staff", "task"))
            head.mem.running.add(("staff", "task", "atlas"))
            return True
        return False

    activate.side_effect = change
    with pytest.raises(asyncio.CancelledError if failure == "cancel" else PreviewStale):
        await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    with browser_control.take_browser("chief"):
        with pytest.raises(PreviewStale):
            await preview.read(*args, control=CONTROL)


@async_test
async def test_newer_browser_use_during_activation_keeps_control(head, shots, activate):
    """밀려남은 권한을 가져온 때부터 미룬다. 작업 탭을 활성화하는 사이에 새 답이 브라우저를 시작해도 권한이 남는다."""
    head.mem.turn()
    preview = BrowserPreview()
    shots.return_value = replace(VIEW, loader_id="doc")

    async def newer(*_):
        head.mem.turn(delivery="other")
        return True

    activate.side_effect = newer
    args = await _taken(preview, head)
    assert shown(await preview.read(*args, control=CONTROL), "chief")
    preview.revoke("chief", "topic")


# -- 조작 기록: 사용자가 만진 탭의 시작과 끝 ---------------------------------------------------------------------------
TAB = (CDP, "P1")
ONCE = [(TAB, True), (TAB, False)]


@pytest.mark.parametrize("end", ["release", "revoke", "expire", "activation", "cancel", "schedule"])
@async_test
async def test_control_records_one_start_and_one_end(head, shots, presses, activate, monkeypatch, end):
    log = []
    head.mem.turn()
    clock = Clock()
    preview = BrowserPreview(clock, touched=lambda *event: log.append(event))
    args = head, "topic", "delivery"
    shots.return_value = replace(VIEW, loader_id="doc")
    take = {"action": "take", "frame_id": (await preview.read(*args))["frame_id"]}
    assert log == []
    if end in ("activation", "cancel"):
        activate.side_effect = asyncio.CancelledError if end == "cancel" else None
        activate.return_value = False
    elif end == "schedule":
        monkeypatch.setattr("hejo_app.head.browser_preview.Timer", Mock(side_effect=lambda *_: Mock(
            start=Mock(side_effect=RuntimeError))))
    if end in ("activation", "cancel", "schedule"):
        with pytest.raises(asyncio.CancelledError if end == "cancel" else PreviewStale):
            await preview.control_async(*args, take, control=CONTROL)
    else:
        await preview.control_async(*args, take, control=CONTROL)
        assert log == [(TAB, True)]
        frame = (await preview.read(*args, control=CONTROL))["frame_id"]
        await preview.click(*args, frame, .5, .5, control=CONTROL)
        assert log == [(TAB, True)]  # 권한이 있는 동안의 누르기는 따로 기록하지 않는다
        if end == "release":
            await preview.control_async(*args, {"action": "release"}, control=CONTROL)
        elif end == "revoke":
            preview.revoke("chief", "topic")
        else:
            clock.now += browser_control.IDLE_SECONDS
            with pytest.raises(PreviewStale):
                await preview.read(*args, control=CONTROL)
    assert log == ONCE
    preview.revoke("chief", "topic")  # 권한이 없을 때의 회수는 기록하지 않는다
    assert log == ONCE and preview._manual is None


@pytest.mark.parametrize("action", ["click", "input", "keypad"])
@pytest.mark.parametrize("outcome", ["sent", "refused", "cancelled"])
@async_test
async def test_uncontrolled_send_is_recorded_around_the_dispatch(head, shots, presses, send_input, action, outcome):
    log = []
    head.mem.turn()
    preview = BrowserPreview(touched=lambda *event: log.append(event))
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    calls = {"click": (presses[0], lambda f: preview.click(*args, f, .5, .5)),
             "input": (send_input, lambda f: preview.input(*args, {"frame_id": f, "text": "가"})),
             "keypad": (presses[1], lambda f: preview.keypad(*args, f, "123456"))}
    fake, call = calls[action]
    with pytest.raises(PreviewStale):
        await call("frm_old")
    assert log == []  # 보내기 전에 거절하면 만지지 않은 것이다

    async def dispatch(*_, **__):
        assert log == [(TAB, True)]
        if outcome == "cancelled":
            raise asyncio.CancelledError
        return (6 if action == "keypad" else True) if outcome == "sent" else (None if action == "keypad" else False)

    fake.side_effect = dispatch
    if outcome == "sent":
        await call(frame)
    else:
        with pytest.raises(PreviewStale if outcome == "refused" else asyncio.CancelledError):
            await call(frame)
    fake.assert_awaited_once()
    assert log == ONCE


@pytest.mark.parametrize("broken", [True, False], ids=["start", "end"])
@async_test
async def test_failed_record_blocks_the_start_but_never_the_end(head, shots, presses, activate, caplog, broken):
    """시작을 남기지 못하면 만지지 않고, 끝을 남기지 못해도 권한 회수와 전송 결과는 그대로다."""
    log = []

    def touched(target, active):
        log.append((target, active))
        if active is broken:
            raise RuntimeError(CDP)

    head.mem.turn()
    preview = BrowserPreview(touched=touched)
    args = head, "topic", "delivery"
    shots.return_value = replace(VIEW, loader_id="doc")
    frame = (await preview.read(*args))["frame_id"]
    take = {"action": "take", "frame_id": frame}
    if broken:
        with pytest.raises(PreviewStale):
            await preview.click(*args, frame, .5, .5)
        with pytest.raises(PreviewStale):
            await preview.control_async(*args, take, control=CONTROL)
        presses[0].assert_not_awaited()
    else:
        assert await preview.click(*args, frame, .5, .5) == {"clicked": True}
        await preview.control_async(*args, take, control=CONTROL)
        assert await preview.control_async(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
    assert log == ONCE * 2 and preview._manual is None
    with browser_control.take_browser("chief"):
        pass  # AI가 다시 브라우저를 쓸 수 있다
    assert CDP not in caplog.text


# -- 사이트 이름 ---------------------------------------------------------------------------------------------------
@async_test
async def test_origin_is_optional_and_only_on_verified_frames(head, shots):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    assert "origin" not in await preview.read(*args)
    shots.return_value = replace(VIEW, loader_id="doc", origin="https://example.com")
    assert (await preview.read(*args))["origin"] == "https://example.com"
    stream = FakeStream(shots.return_value)
    queue: asyncio.Queue = asyncio.Queue()
    pump = asyncio.create_task(collect(preview.records(*args, control=None, stream=stream), queue))
    try:
        first = await next_record(queue)
        assert first.kind == "verified" and first.header["origin"] == "https://example.com"
        await stream.events.put(moved(1))
        display = await next_record(queue)
        assert display.kind == "display" and "origin" not in display.header
        assert (await next_record(queue)).header["origin"] == "https://example.com"
        stream.view = None
        stream.alerted = True
        state = await next_record(queue)
        assert state.kind == "state" and state.header == EMPTY
    finally:
        pump.cancel()


@async_test
async def test_release_during_stream_capture_discards_pending_picture(head, shots, send_input, activate):
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    stream = FakeStream(shots.return_value)

    async def release(profile, target=None):
        assert target == (CDP, "P1", WS)
        assert await preview.control_async(*args, {"action": "release"}, control=CONTROL) == {"owner": "ai"}
        return shots.return_value

    stream.verified = release
    records = preview.records(*args, control=CONTROL, stream=stream)
    with pytest.raises(PreviewStale):
        await anext(records)
    with pytest.raises(PreviewStale):
        await preview.input(*args, {"frame_id": frame, "key": "Tab"})
    send_input.assert_not_awaited()


async def _manual_stream(preview, head, shots, stream):
    args = head, "topic", "delivery"
    frame = (await preview.read(*args))["frame_id"]
    await preview.control_async(*args, {"action": "take", "frame_id": frame}, control=CONTROL)
    queue: asyncio.Queue = asyncio.Queue()
    pump = asyncio.create_task(collect(preview.records(*args, control=CONTROL, stream=stream), queue))
    return queue, pump


@async_test
async def test_stream_display_has_no_frame_id_and_still_screen_issues_one_verified(head, shots, send_input, presses,
                                                                                activate):
    """AC-06a·b·c: 움직이는 동안의 그림에는 frame_id가 없고 이전 frame_id로는 누를 수 없다. 멈추면 새 frame_id 한 장을
    발급하고, 같은 화면이 멈춰 있으면 다시 찍지 않는다. 제어 중 그 frame_id는 한 번만 쓴다."""
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = FakeStream(shots.return_value)
    queue, pump = await _manual_stream(preview, head, shots, stream)
    try:
        first = await next_record(queue)
        assert first.kind == "verified" and first.image == "jpeg" and first.body == JPEG
        assert set(first.header) == {"profile", "frame_id", "width", "height", "scroll_id", "scroll_seq"}
        assert first.header["scroll_seq"] == 0
        await stream.events.put(moved(1))
        display = await next_record(queue)
        assert display.kind == "display" and display.body == moved(1).image
        assert display.header == {"profile": "chief", "width": 800, "height": 600,
                                  "scroll_id": first.header["scroll_id"], "scroll_seq": 0}
        # 표시 전용 그림을 보낸 뒤에는 이전 frame_id로 누르거나 입력할 수 없다.
        with pytest.raises(PreviewStale):
            await preview.click(*args, first.header["frame_id"], .5, .5, control=CONTROL)
        presses[0].assert_not_awaited()
        verified = await next_record(queue)
        assert verified.kind == "verified" and verified.header["frame_id"] != first.header["frame_id"]
        reads = stream.reads
        await asyncio.sleep(0.4)
        assert queue.empty() and stream.reads == reads  # 멈춘 같은 화면은 다시 찍지 않는다
        assert await preview.click(*args, verified.header["frame_id"], .5, .5, control=CONTROL) == {"clicked": True}
        with pytest.raises(PreviewStale):
            await preview.click(*args, verified.header["frame_id"], .5, .5, control=CONTROL)
        presses[0].assert_awaited_once()
    finally:
        pump.cancel()
        await preview.control_async(*args, {"action": "release"}, control=CONTROL)


@async_test
async def test_stream_wheel_sequence_backlog_failure_and_release(head, shots, send_input, activate, monkeypatch):
    """AC-05a·b: 중복·역순·건너뛴 순번은 전송 없이 409. 처리 응답 대기 4건 상한. CDP 오류 뒤 같은 scroll_id는 409이고
    다시 보내지 않는다. 수신자가 읽지 않아도 휠 POST는 응답한다(AC-04 기능)."""
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = FakeStream(shots.return_value)
    queue, pump = await _manual_stream(preview, head, shots, stream)
    try:
        first = await next_record(queue)
        body = dict(scroll_id=first.header["scroll_id"], scroll=80, x=0.2, y=0.8)
        stream.hold = True
        # 수신자는 레코드를 읽지 않는다(큐를 비우지 않음). 휠 POST는 처리 응답을 기다리지 않고 돌아온다.
        for seq in (1, 2, 3, 4):
            assert await preview.input(*args, dict(body, scroll_seq=seq), control=CONTROL) == {"applied": True}
        for seq in (4, 3, 6):
            with pytest.raises(PreviewStale):
                await preview.input(*args, dict(body, scroll_seq=seq), control=CONTROL)
        assert stream.sent == [1, 2, 3, 4] and stream.wheels.pending == 4
        with pytest.raises(PreviewStale):
            await preview.click(*args, first.header["frame_id"], .5, .5, control=CONTROL)
        monkeypatch.setattr(browser_cdp, "_WHEEL_WAIT", 0.05)
        with pytest.raises(PreviewStale):
            await preview.input(*args, dict(body, scroll_seq=5), control=CONTROL)
        assert stream.sent == [1, 2, 3, 4]
        # 실패한 요청 뒤 같은 scroll_id는 모두 거절한다.
        with pytest.raises(PreviewStale):
            await preview.input(*args, dict(body, scroll_seq=6), control=CONTROL)
        for future in stream.futures:
            future.set_result({})
        await asyncio.sleep(0.3)
        fresh = [r for r in [await next_record(queue)] if r.kind == "verified"][0]
        assert fresh.header["scroll_id"] != first.header["scroll_id"] and fresh.header["scroll_seq"] == 0
        body["scroll_id"] = fresh.header["scroll_id"]
        assert await preview.input(*args, dict(body, scroll_seq=1), control=CONTROL) == {"applied": True}
        stream.futures[-1].set_exception(browser_cdp.CastCommandError("x"))
        await asyncio.sleep(0)
        with pytest.raises(PreviewStale):
            await preview.input(*args, dict(body, scroll_seq=2), control=CONTROL)
        assert stream.sent == [1, 2, 3, 4, 1]
    finally:
        pump.cancel()
        await preview.control_async(*args, {"action": "release"}, control=CONTROL)


@async_test
async def test_release_waits_for_pending_wheels_and_blocks_queued_wheel(head, shots, send_input, activate, monkeypatch):
    """반환은 입력 잠금을 잡고 증명을 폐기한다. 잠금을 기다리던 휠은 전송 없이 409, 응답 대기 휠이 남으면 입력 연결을 닫는다."""
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    stream = FakeStream(shots.return_value)
    queue, pump = await _manual_stream(preview, head, shots, stream)
    try:
        first = await next_record(queue)
        body = dict(scroll_id=first.header["scroll_id"], scroll_seq=1, scroll=80, x=0.2, y=0.8)
        stream.hold = True
        assert await preview.input(*args, body, control=CONTROL) == {"applied": True}
        monkeypatch.setattr(browser_cdp, "_WHEEL_WAIT", 0.05)
        release = asyncio.create_task(preview.control_async(*args, {"action": "release"}, control=CONTROL))
        wheel = asyncio.create_task(preview.input(*args, dict(body, scroll_seq=2), control=CONTROL))
        assert await release == {"owner": "ai"}
        with pytest.raises(PreviewStale):
            await wheel
        assert stream.sent == [1] and stream.dropped
        with pytest.raises(PreviewStale):
            await next_record(queue)  # 권한을 잃은 연속 전송은 끝난다
    finally:
        pump.cancel()


@async_test
async def test_ai_pointer_only_inside_tool_window_and_stops_on_take(head, shots, send_input, activate, monkeypatch):
    """AC-09·10: 화면 주인 세션의 도구 구간 안에서 만들어진 이벤트만 포인터 레코드가 된다. 가져오면 즉시 리스너를 걷는다."""
    head.mem.turn()
    preview = BrowserPreview()
    args = head, "topic", "delivery"
    start = time.time() - 5
    opened = {("chief", "sess_chief"): start}
    monkeypatch.setattr(browser_activity, "started", lambda profile, session: opened.get((profile, session)))
    stream = FakeStream(shots.return_value)
    queue: asyncio.Queue = asyncio.Queue()
    pump = asyncio.create_task(collect(preview.records(*args, control=None, stream=stream), queue))
    try:
        first = await next_record(queue)
        assert first.kind == "verified"
        await asyncio.sleep(0.05)
        assert stream.watching
        now = time.time()
        rejected = [PointerEvent("move", .1, .1, start - 1, 0.0),          # 구간 시작 전에 만들어짐
                    PointerEvent("move", .1, .1, start + 0.001, 0.0),     # 정밀도 여유 안쪽
                    PointerEvent("move", .1, .1, now - 1, 1.0),           # 시계 어긋남 1초 이상
                    PointerEvent("move", .1, .1, now + 5, 0.0)]           # 미래
        for event in rejected:
            await stream.events.put(event)
        await stream.events.put(PointerEvent("click", .25, .75, now - 1, 0.01))
        pointer = await next_record(queue)
        assert pointer.kind == "pointer" and pointer.header == {"pointer": {"kind": "click", "x": .25, "y": .75}}
        assert pointer.body == b"" and pointer.image is None
        opened.clear()  # 구간이 닫히면(다른 세션만 열려 있어도) 0건
        opened[("chief", "other_session")] = start
        await stream.events.put(PointerEvent("move", .5, .5, time.time() - 0.5, 0.0))
        await asyncio.sleep(0.2)
        assert queue.empty()
        take = {"action": "take", "frame_id": first.header["frame_id"]}
        assert await preview.control_async(*args, take, control=CONTROL) == {"owner": "user"}
        assert stream.unwatched >= 1 and stream.accept is None
        with pytest.raises(PreviewStale):
            await next_record(queue)
    finally:
        pump.cancel()
        with suppress(PreviewStale):
            await preview.control_async(*args, {"action": "release"}, control=CONTROL)


@async_test
async def test_manual_stream_never_installs_pointer(head, shots, send_input, activate, monkeypatch):
    head.mem.turn()
    preview = BrowserPreview()
    monkeypatch.setattr(browser_activity, "started", lambda profile, session: 0.0)
    stream = FakeStream(shots.return_value)
    queue, pump = await _manual_stream(preview, head, shots, stream)
    try:
        await next_record(queue)
        await stream.events.put(PointerEvent("move", .5, .5, time.time() - 0.5, 0.0))
        await asyncio.sleep(0.3)
        assert not stream.watching and queue.empty()
    finally:
        pump.cancel()
        await preview.control_async(head, "topic", "delivery", {"action": "release"}, control=CONTROL)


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


def decode_record(data: bytes):
    import json
    import struct

    size = struct.unpack(">I", data[:4])[0]
    header = json.loads(data[4:4 + size])
    length = struct.unpack(">I", data[4 + size:8 + size])[0]
    assert len(data) == 8 + size + length
    return header, data[8 + size:]


@async_test
async def test_stream_negotiation_and_single_connection(hermes_home, shots, monkeypatch):
    """AC-11a: 새 Accept만 이진 레코드, 옛 NDJSON·JSON은 JSON 단건. 화면 크기 헤더 검사, 연결 하나, 종료 때 정리."""
    from harness import MOUNT_PREFIX, SseStream
    from hejo_app.head.browser_stream import MEDIA_TYPE

    shots.return_value = replace(VIEW, loader_id="doc", focus=(("frame",), "element", {"clientWidth": 800,
                                                                                        "clientHeight": 600}))
    made = []

    def factory(*, small=False):
        made.append(FakeStream(shots.return_value, small=small))
        return made[-1]

    monkeypatch.setattr(browser_cdp, "PreviewStream", factory)
    async with make_env(hermes_home) as env:
        preview = env.runtime.service.head.browser_preview
        preview._owner = lambda *_: ("chief", "topic", "delivery")
        for accept in ("application/x-ndjson", "application/json"):
            response = await env.request("GET", BASE, headers={"Accept": accept, "X-Hejo-Screen-Size": "huge"})
            assert response.status_code == 200 and response.headers["content-type"] == "application/json"
            assert response.json()["frame"] == FRAME and response.json()["frame_id"]
        for size in ("huge", "SMALL", ""):
            response = await env.request("GET", BASE, headers={"Accept": MEDIA_TYPE, "X-Hejo-Screen-Size": size})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert not made
        headers = {"Accept": MEDIA_TYPE, "X-Hejo-Screen-Size": "small"}
        async with SseStream(env.app, MOUNT_PREFIX + BASE, headers=headers) as stream:
            assert stream.status == 200 and stream.response_headers["content-type"] == MEDIA_TYPE
            assert stream.response_headers["cache-control"] == "no-store"
            header, body = decode_record((await stream._next_message())["body"])
            assert header["kind"] == "verified" and header["image"] == "jpeg" and body == JPEG
            assert set(header) == {"kind", "image", "profile", "frame_id", "width", "height"}
            assert made[0].small
            await made[0].events.put(moved(1))
            header, body = decode_record((await stream._next_message())["body"])
            assert header == {"kind": "display", "image": "jpeg", "profile": "chief", "width": 800, "height": 600}
            # 연속 전송은 화면마다 하나다. 겹치면 기존과 같은 409다.
            async with SseStream(env.app, MOUNT_PREFIX + BASE, headers=headers) as duplicate:
                assert duplicate.status == 409
        await asyncio.sleep(0.05)
        assert made[0].closed >= 1 and not preview._streams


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
