"""화면 제어권은 첫 조회에서만 생기며 입력·완료·만료와 함께 검사한다."""

from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import Mock, call

import pytest

from hejo_app.head.secure_input import DONE, EXPIRED, UNCONFIRMED, SecureInputs
from hejo_app.head.secure_screen_protocol import ScreenStale

OWNER = "0a" * 32
OTHER = "b1" * 32
INPUT = {"frame_id": "frame", "text": "x"}


@pytest.fixture
def card():
    now = Mock(return_value=0)
    store = SecureInputs(clock=now)
    screen = Mock(spec=["capture", "apply", "close", "complete"])
    screen.capture.return_value = {"frame_id": "frame"}
    request = store.create(profile="head", session="session", topic_id="topic", label="인증",
                           mode="screen", focus=screen, live=lambda: True)
    return store, request, screen, now


def test_only_first_valid_get_can_take_control(card):
    store, req, screen, now = card
    now.return_value = 20
    for invalid in (None, "", OWNER.upper(), OWNER[:-1], OWNER + "0", "g" * 64, OWNER + "\n", [OWNER]):
        with pytest.raises(ScreenStale):
            store.screen_action(req, None, control=invalid)
    with pytest.raises(ScreenStale):
        store.screen_action(req, INPUT, control=OWNER)
    with pytest.raises(ScreenStale):
        store.claim(req.id, control=OWNER)
    assert not screen.mock_calls
    assert store.screen_action(req, None, control=OWNER) == {"frame_id": "frame"}
    assert OWNER not in repr((req, req.control, store.list("topic"), req.result()))
    for invalid in (None, OTHER):
        with pytest.raises(ScreenStale):
            store.screen_action(req, None, control=invalid)
        with pytest.raises(ScreenStale):
            store.screen_action(req, INPUT, control=invalid)
        with pytest.raises(ScreenStale):
            store.claim(req.id, control=invalid)
    assert screen.mock_calls == [call.capture()]
    assert store.claim(req.id, control=OWNER) is req
    assert store.finish(req, DONE) == DONE
    assert screen.mock_calls == [call.capture(), call.complete()]
    assert store.screen_action(req, None, control=OWNER) is None


def test_other_device_cannot_race_first_capture(card):
    store, req, screen, _ = card
    started, released = Event(), Event()

    def capture():
        started.set()
        assert released.wait(5)
        return {"frame_id": "frame"}

    screen.capture.side_effect = capture
    with ThreadPoolExecutor(max_workers=1) as executor:
        first = executor.submit(store.screen_action, req, None, control=OWNER)
        try:
            assert started.wait(5)
            with pytest.raises(ScreenStale):
                store.screen_action(req, None, control=OTHER)
            assert store.screen_action(req, None, control=OWNER) is None
        finally:
            released.set()
        assert first.result() == {"frame_id": "frame"}
    assert store.cancel(req.id)
    assert screen.mock_calls == [call.capture(), call.close()]


def test_invalid_or_stale_actions_do_not_extend_control(card):
    store, req, screen, now = card
    store.screen_action(req, None, control=OWNER)
    now.return_value = 14
    with pytest.raises(ScreenStale):
        store.screen_action(req, None, control=OTHER)
    screen.apply.side_effect = ScreenStale
    with pytest.raises(ScreenStale):
        store.screen_action(req, INPUT, control=OWNER)
    now.return_value = 15
    assert not store.screen_live(req)
    assert store.screen_action(req, None, control=OTHER) is None
    assert store.wait(req) == {"status": EXPIRED}
    assert screen.mock_calls == [call.capture(), call.apply(INPUT), call.close()]


def test_control_expiring_during_authorization_cannot_be_renewed(card):
    store, req, screen, now = card
    store.screen_action(req, None, control=OWNER)

    def authorize():
        now.return_value = 15
        return True

    req.live = authorize
    assert store.screen_action(req, None, control=OWNER) is None
    assert store.wait(req) == {"status": EXPIRED}
    assert screen.mock_calls == [call.capture(), call.close()]


def test_successful_get_and_post_renew_until_idle_then_discard(card):
    store, req, screen, now = card
    store.screen_action(req, None, control=OWNER)
    now.return_value = 14
    assert store.screen_action(req, None, control=OWNER)
    now.return_value = 28

    def apply(body):
        now.return_value = 30
        assert store.screen_live(req)

    screen.apply.side_effect = apply
    assert store.screen_action(req, INPUT, control=OWNER) == {"applied": True}
    now.return_value = 42.99
    assert store.screen_live(req)
    now.return_value = 43
    assert store.claim(req.id, control=OWNER) is None
    assert store.wait(req) == {"status": UNCONFIRMED}
    assert screen.mock_calls == [call.capture(), call.capture(), call.apply(INPUT), call.close()]
