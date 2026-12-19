"""헤드 브라우저 미리보기의 화면 주인 선택(헤드·위임 직원)과 격리, 73차 화면 누르기·숫자 키패드의 `frame_id` 확인.
화면 읽기·누르기는 대역으로 바꾸고 실제 브라우저는 부르지 않는다."""

from __future__ import annotations

import asyncio
import base64
from dataclasses import dataclass
from unittest.mock import AsyncMock, Mock

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp
from hejo_app.head.browser_preview import FRAME_TTL, BrowserPreview, KeypadNotFound, PreviewStale, _Shot

JPEG = b"\xff\xd8\xfftest\xff\xd9"
FRAME = base64.b64encode(JPEG).decode()
EMPTY = {"frame": None}
CDP = "http://127.0.0.1:9"
WS = "ws://127.0.0.1:9/devtools/page/P1"
VIEW = browser_cdp.View(JPEG, CDP, "P1", WS, 800, 600)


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
    head.mem.running.add(("topic", "delivery", "chief"))
    assert shown(read(BrowserPreview(), head), "chief")
    shots.assert_awaited_once_with("chief")


def test_delegated_staff_running_shows_staff_newest_first(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas"), Dlg("mira", "t_mira", "d_mira", state="reporting"),
                            Dlg("zed", "t_zed", "d_zed")]
    head.mem.running |= {("t_atlas", "d_atlas", "atlas"), ("t_mira", "d_mira", "mira")}
    assert shown(read(BrowserPreview(), head), "mira")
    shots.assert_awaited_once_with("mira")
    # 헤드 전달이 끝나도 위임 직원이 수행 중이면 보인다
    head.mem.running.discard(("topic", "delivery", "chief"))
    head.mem.running.discard(("t_mira", "d_mira", "mira"))
    assert shown(read(BrowserPreview(), head), "atlas")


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
    shots.side_effect = [VIEW, None]
    preview = BrowserPreview()
    assert shown(read(preview, head), "chief")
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
        return VIEW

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


# -- 73차: 화면 직접 누르기·숫자 키패드 -----------------------------------------------------------------------------
def click(preview, head, frame_id, x=0.5, y=0.75, topic="topic", delivery="delivery"):
    return asyncio.run(preview.click(head, topic, delivery, frame_id, x, y))


def keypad(preview, head, frame_id, digits="000000", topic="topic", delivery="delivery"):
    return asyncio.run(preview.keypad(head, topic, delivery, frame_id, digits))


def test_frame_ids_are_random_and_only_last_is_kept(head, shots):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()
    first, second = read(preview, head)["frame_id"], read(preview, head)["frame_id"]
    assert first != second
    assert list(preview._shots) == [("topic", "delivery")]


def test_click_success_scales_ratio_to_viewport(head, shots, presses):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert click(preview, head, frame_id) == {"clicked": True}
    assert click(preview, head, frame_id, x=0, y=1) == {"clicked": True}  # 같은 화면으로 여러 번 누를 수 있다
    calls = [c.args for c in presses[0].await_args_list]
    assert calls == [(CDP, "P1", WS, 400.0, 450.0), (CDP, "P1", WS, 0.0, 600.0)]


def test_click_on_delegated_staff_screen(head, shots, presses):
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert click(preview, head, frame_id) == {"clicked": True}
    head.mem.running.clear()  # 직원 전달이 끝나면 더 누르지 않는다
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    assert presses[0].await_count == 1


def test_stale_cases_never_press(head, shots, presses):
    head.mem.running |= {("topic", "delivery", "chief"), ("other", "delivery", "chief")}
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


def test_within_ttl_ok_then_owner_finished_or_changed_is_stale(head, shots, presses):
    head.mem.running.add(("topic", "delivery", "chief"))
    clock = Clock()
    preview = BrowserPreview(clock=clock)
    frame_id = read(preview, head)["frame_id"]
    clock.now += FRAME_TTL - 1
    assert click(preview, head, frame_id) == {"clicked": True}
    # 같은 주제의 화면 주인이 위임 직원으로 바뀌면 그 헤드 화면은 지난 화면이다
    head.mem.delegations = [Dlg("atlas", "t_atlas", "d_atlas")]
    head.mem.running.add(("t_atlas", "d_atlas", "atlas"))
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    head.mem.delegations = []
    head.mem.running.clear()  # 주인 전달 종료
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)
    assert presses[0].await_count == 1
    presses[1].assert_not_awaited()


def test_target_gone_is_stale(head, shots, presses):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    presses[0].return_value = False
    presses[1].return_value = None
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    with pytest.raises(PreviewStale):
        keypad(preview, head, frame_id)


def test_empty_read_forgets_last_frame(head, shots, presses):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    shots.return_value = None
    assert read(preview, head) == EMPTY
    with pytest.raises(PreviewStale):
        click(preview, head, frame_id)
    presses[0].assert_not_awaited()


def test_keypad_success_and_not_found(head, shots, presses):
    head.mem.running.add(("topic", "delivery", "chief"))
    preview = BrowserPreview()
    frame_id = read(preview, head)["frame_id"]
    assert keypad(preview, head, frame_id, "123456") == {"pressed": 6}
    assert presses[1].await_args.args == (CDP, "P1", WS, "123456", 800, 600)
    presses[1].return_value = browser_cdp.KEYPAD_NOT_FOUND
    with pytest.raises(KeypadNotFound):
        keypad(preview, head, frame_id, "123456")


# -- 공개 경로: 본문 검사와 오류 모양 ------------------------------------------------------------------------------------
BASE = "/topics/topic/deliveries/delivery/browser-preview"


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
