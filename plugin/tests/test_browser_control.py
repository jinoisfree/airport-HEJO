"""화면 제어권은 첫 조회에서만 생기며 입력·완료·만료와 함께 검사한다."""

import select
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from unittest.mock import Mock, call

import pytest

from hejo_app.head.browser_control import ScrollGrant, take_browser, wait_for_browser
from hejo_app.head.secure_input import DONE, EXPIRED, UNCONFIRMED, SecureInputs
from hejo_app.head.secure_screen_protocol import ScreenStale, ScreenUnavailable

OWNER = "0a" * 32
OTHER = "b1" * 32
INPUT = {"frame_id": "frame", "text": "x"}


def test_scroll_sequence_is_bound_to_connection_and_document():
    grant = ScrollGrant()
    first, second = object(), object()
    frame = grant.frame(first, "document")
    assert len(frame["scroll_id"]) == 32 and bytes.fromhex(frame["scroll_id"]).hex() == frame["scroll_id"]
    assert frame["scroll_seq"] == 0
    for invalid in (0, True, 1.0, 2, 2147483648):
        with pytest.raises(ScreenStale):
            grant.consume(dict(frame, scroll_seq=invalid))
    grant.consume(dict(frame, scroll_seq=1))
    assert grant.frame(first, "document") == dict(frame, scroll_seq=1)
    changed = grant.frame(first, "other")
    reconnected = grant.frame(second, "other")
    assert len({item["scroll_id"] for item in (frame, changed, reconnected)}) == 3
    grant.clear(first)
    with pytest.raises(ScreenStale):
        grant.consume(dict(changed, scroll_seq=1))
    grant.consume(dict(reconnected, scroll_seq=1))
    grant.clear(second)
    with pytest.raises(ScreenStale):
        grant.consume(dict(reconnected, scroll_seq=2))


def test_manual_lock_waits_across_processes_and_drops_interrupted_action(hermes_home):
    code = """
from hejo_app.head.browser_control import wait_for_browser
import fcntl
flock = fcntl.flock
def observe(file, operation):
    if operation == fcntl.LOCK_SH:
        print("waiting", flush=True)
    return flock(file, operation)
fcntl.flock = observe
print(wait_for_browser("head"))
"""
    with take_browser("head") as lock:
        assert wait_for_browser("staff")
        with pytest.raises(ScreenStale):
            take_browser("head")
        files = list((hermes_home / "hejo_app" / "browser-locks").iterdir())
        assert len(files) == 2 and all(item.read_bytes() == b"" for item in files)
        with subprocess.Popen([sys.executable, "-c", code], cwd=Path(__file__).resolve().parents[1],
                              stdout=subprocess.PIPE, text=True) as child:
            try:
                assert select.select([child.stdout], [], [], 5)[0]
                assert child.stdout.readline().strip() == "waiting"
                assert child.poll() is None
            finally:
                lock.close()
            assert child.wait(timeout=5) == 0
            assert child.stdout.read().strip() == "False"
    assert wait_for_browser("head")


def test_unsafe_control_directory_blocks_both_sides(hermes_home, tmp_path):
    private = hermes_home / "hejo_app"
    private.mkdir()
    (private / "browser-locks").symlink_to(tmp_path)
    with pytest.raises(ScreenStale):
        take_browser("head")
    assert not wait_for_browser("head")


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
    assert store.wait(req) == {"status": "disconnected"}
    assert screen.mock_calls == [call.capture(), call.apply(INPUT), call.close()]


def test_control_expiring_during_authorization_cannot_be_renewed(card):
    store, req, screen, now = card
    store.screen_action(req, None, control=OWNER)

    def authorize():
        now.return_value = 15
        return True

    req.live = authorize
    assert store.screen_action(req, None, control=OWNER) is None
    assert store.wait(req) == {"status": "disconnected"}
    assert screen.mock_calls == [call.capture(), call.close()]


@pytest.mark.parametrize("delay", [ScreenStale, ScreenUnavailable, {
    "state": "preview", "png": "picture", "width": 1, "height": 1, "origin": "https://example.com",
}])
def test_owner_get_keeps_control_without_granting_input_until_ready(card, delay):
    store, req, screen, now = card
    frame = {"frame_id": "frame"}
    screen.capture.side_effect = [delay, frame, delay, delay, frame]
    for instant in (0, 14, 28, 42, 56):
        now.return_value = instant
        if instant in (14, 56):
            assert store.screen_action(req, None, control=OWNER) == frame
            continue
        if delay is ScreenStale:
            with pytest.raises(ScreenStale):
                store.screen_action(req, None, control=OWNER)
        else:
            expected = {"state": "waiting"} if delay is ScreenUnavailable else delay
            assert store.screen_action(req, None, control=OWNER) == expected
        with pytest.raises(ScreenStale):
            store.screen_action(req, None, control=OTHER)
        for body in (INPUT, {"confirmation_id": "old"}):
            with pytest.raises(ScreenStale):
                store.screen_action(req, body, control=OWNER)
        with pytest.raises(ScreenStale):
            store.claim(req.id, control=OWNER)
        screen.apply.assert_not_called()
    assert store.screen_action(req, INPUT, control=OWNER) == {"applied": True}
    assert store.finish(store.claim(req.id, control=OWNER), DONE) == DONE


def test_unclaimed_screen_expires_after_300_seconds(card):
    store, req, screen, now = card
    now.return_value = 299
    assert store.get(req.id) is req
    with pytest.raises(ScreenStale):
        store.screen_action(req, None, control=None)
    now.return_value = 300
    assert store.screen_action(req, None, control=OWNER) is None
    assert store.wait(req) == {"status": EXPIRED}
    screen.capture.assert_not_called()


@pytest.mark.parametrize("finish", ["done", "disconnected", "busy"])
def test_connected_screen_has_no_input_deadline_but_completion_is_bounded(card, finish):
    store, req, screen, now = card
    assert store.list("topic")[0]["expires"] == 0
    screen.capture.side_effect = ScreenUnavailable
    for instant in range(0, 611, 10):
        now.return_value = instant
        assert store.screen_action(req, None, control=OWNER) == {"state": "waiting"}
    assert store.list("topic")[0]["expires"] == 0
    if finish == "disconnected":
        now.return_value = 625
        assert store.get(req.id) is None
        assert store.wait(req) == {"status": "disconnected"}
        return
    screen.capture.side_effect = None
    assert store.screen_action(req, None, control=OWNER) == {"frame_id": "frame"}
    assert store.screen_action(req, INPUT, control=OWNER) == {"applied": True}
    assert store.claim(req.id, control=OWNER) is req
    assert store.can_send(req)
    if finish == "done":
        assert store.finish(req, DONE) == DONE
    else:
        now.return_value = 625
        assert not store.can_send(req)
        store.poll_seconds = 0
        assert store.wait(req) == {"status": UNCONFIRMED}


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
