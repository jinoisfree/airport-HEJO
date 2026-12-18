from concurrent.futures import ThreadPoolExecutor
from threading import Event
import time
from unittest.mock import Mock

import pytest

from hejo_app import device, device_isolation


A = "a" * 64
B = "b" * 64
ARGS = {"op": "command", "payload": {"name": "date"}}
POLL = {"action": "poll", "channel": A, "profiles": ["atlas"], "workspace": "auto"}
EMPTY = {"request": None, "active_ids": [], "sessions": [], "device_version": 2}
GUI = {"op": "observe", "payload": {"app": "sample"}}


@pytest.fixture
def broker():
    relay = device.DeviceBroker()
    relay.bind("one", "topic_one", "atlas", A)
    relay.bind("two", "topic_two", "atlas", B)
    with ThreadPoolExecutor(max_workers=6) as pool:
        try:
            yield relay, pool
        finally:
            relay.shutdown()


def receive(relay, channel=A):
    end = time.monotonic() + 2
    while time.monotonic() < end:
        data = relay.exchange(dict(POLL, channel=channel))
        if data["request"]:
            assert data["request"]["id"] in data["active_ids"]
            return data["request"]
        time.sleep(0.001)
    pytest.fail("기기 작업 도착 시간 초과")


def result(request, channel=A):
    return {"action": "result", "id": request["id"], "channel": channel,
            "ok": True, "output": "done", "error": ""}


def test_channel_isolation_and_concurrent_replies(broker):
    relay, pool = broker
    relay.bind("one", "topic_two", "atlas", B)
    first = pool.submit(relay.dispatch, "one", ARGS)
    second = pool.submit(relay.dispatch, "two", ARGS)
    one, two = receive(relay), receive(relay, B)
    assert one["topic_id"] == "topic_one" and two["topic_id"] == "topic_two"
    assert one["id"] != two["id"]
    assert one["payload"] == {"name": "date"}
    assert time.time() < one["expires_at"] <= time.time() + 60
    assert relay.exchange(POLL) == dict(EMPTY, active_ids=[one["id"]])
    assert relay.exchange(result(one, B)) == {"accepted": False}
    replies = list(pool.map(relay.exchange, [result(one)] * 8))
    assert replies.count({"accepted": True}) == 1
    assert first.result(1) == {"ok": True, "output": "done"}
    assert relay.exchange(POLL) == EMPTY
    assert relay.exchange(dict(result(two, B), ok=False, error="denied")) == {"accepted": True}
    assert second.result(1) == {"ok": False, "error": "denied"}


@pytest.mark.parametrize("reason", ["interrupt", "close", "revoke", "shutdown"])
def test_cancel_wakes_waiter_and_invalidates_generation(broker, reason):
    relay, pool = broker
    future = pool.submit(relay.dispatch, "one", ARGS)
    request = receive(relay)
    if reason == "interrupt":
        relay.cancel("one")
    elif reason == "close":
        assert relay.exchange({"action": "close", "channel": A}) == {"accepted": True}
    elif reason == "revoke":
        assert relay.exchange(dict(POLL, profiles=[])) == EMPTY
    else:
        relay.shutdown()
    assert future.result(1) == {"ok": False, "error": "cancelled"}
    assert relay.exchange(POLL) == EMPTY
    assert relay.exchange(result(request)) == {"accepted": False}
    assert relay.dispatch("one", ARGS) == {"ok": False, "error": "unavailable"}


def test_expiry_rejects_late_response_without_redelivery(broker, monkeypatch):
    relay, pool = broker
    future = pool.submit(relay.dispatch, "one", ARGS)
    request = receive(relay)
    monkeypatch.setattr(device.time, "time", lambda: request["expires_at"])
    assert relay.exchange(result(request)) == {"accepted": False}
    assert future.result(1) == {"ok": False, "error": "timeout"}
    assert relay.exchange(POLL) == EMPTY


def test_no_poll_times_out_and_unsupported_location_does_not_fall_back(broker, monkeypatch):
    relay, pool = broker
    with monkeypatch.context() as patch:
        patch.setattr(device, "_TIMEOUT", 0.01)
        assert pool.submit(relay.dispatch, "one", ARGS).result(1) == {"ok": False, "error": "timeout"}
    assert relay.exchange(POLL) == EMPTY
    future = pool.submit(relay.dispatch, "two", ARGS)
    end = time.monotonic() + 2
    while not future.done() and time.monotonic() < end:
        assert relay.exchange(dict(POLL, channel=B, workspace="isolated")) == EMPTY
        time.sleep(0.001)
    assert future.result(1) == {"ok": False, "error": "unavailable"}


@pytest.mark.parametrize("body,field", [
    ({"action": "close"}, "channel"),
    (dict(POLL, channel=A.upper()), "channel"),
    (dict(POLL, profiles="atlas"), "profiles"),
    (dict(POLL, workspace=[]), "workspace"),
    (dict(POLL, extra=True), "body"),
    (dict(result({"id": "x"}), output="x" * 4097), "output"),
    (dict(result({"id": "x"}), ok=1), "ok"),
    (dict(result({"id": "x"}), error="failed"), "error"),
    (dict(action="approve", channel=A, id=""), "id"),
    (dict(action="frame", channel=A, id="x", subscription=True), "subscription"),
    (dict(action="unsubscribe", channel=A, id="x", subscription=0), "subscription"),
    (dict(action="stop", channel=A, id="x", delivery_id="one"), "body"),
])
def test_malformed_exchange(broker, body, field):
    relay, _ = broker
    with pytest.raises(ValueError, match=f"^{field}$"):
        relay.exchange(body)


@pytest.fixture
def windows(monkeypatch):
    manager = Mock(spec=device.WindowManager)
    manager.execute.return_value = {"ok": True, "output": "sample"}
    manager.frame.return_value = None
    monkeypatch.setattr(device, "WindowManager", lambda: manager)
    monkeypatch.setattr(device_isolation, "available", lambda: True)
    return manager


def action(request, name, **fields):
    return dict(action=name, id=request["id"], channel=A) | fields


def test_approval_is_single_use_and_session_tracks_latest_call(windows, broker):
    relay, pool = broker
    relay.bind("window", "topic", "atlas", A, "auto")
    first = pool.submit(relay.dispatch, "window", GUI)
    one = receive(relay)
    assert one["location"] == "isolated"
    assert relay.exchange(result(one)) == {"accepted": False}
    assert relay.exchange(action(one, "approve", channel=B)) == {"accepted": False}
    frame = action(one, "frame", subscription=1)
    assert relay.exchange(frame) == {"frame": None}
    windows.frame.assert_not_called()
    windows.execute.assert_not_called()
    replies = list(pool.map(relay.exchange, [action(one, "approve")] * 8))
    assert replies.count({"accepted": True}) == 1
    assert first.result(1) == {"ok": True, "output": "sample"}
    windows.execute.assert_called_once_with("window", one)
    assert relay.exchange(POLL) == dict(EMPTY, sessions=[one])
    assert relay.exchange(dict(POLL, channel=B)) == EMPTY
    assert relay.exchange(dict(frame, channel=B)) == {"frame": None}
    relay.exchange(frame)
    assert relay.exchange(dict(frame, action="unsubscribe")) == {"accepted": True}
    relay.exchange(frame)
    windows.frame.assert_called_once_with("window")
    windows.close.assert_not_called()

    second = pool.submit(relay.dispatch, "window", GUI)
    two = receive(relay)
    assert relay.exchange(POLL) == dict(EMPTY, sessions=[one], active_ids=[two["id"]])
    assert relay.exchange(action(two, "approve")) == {"accepted": True}
    assert second.result(1)["ok"]
    assert relay.exchange(POLL) == dict(EMPTY, sessions=[two])
    assert relay.exchange(dict(frame, subscription=2)) == {"frame": None}
    assert relay.exchange(action(one, "stop")) == {"accepted": False}
    assert relay.exchange(action(two, "stop", channel=B)) == {"accepted": False}
    assert relay.exchange(action(two, "stop")) == {"accepted": True}
    windows.close.assert_called_once_with("window")
    windows.frame.assert_called_once_with("window")
    assert relay.exchange(POLL) == EMPTY
    assert relay.dispatch("window", GUI)["error"] == "unavailable"


@pytest.mark.parametrize("reason,error", [
    ("deny", "denied"), ("stop", "cancelled"), ("mode", "cancelled"), ("expired", "timeout"),
])
def test_unapproved_requests_never_start(windows, broker, monkeypatch, reason, error):
    relay, pool = broker
    relay.bind("window", "topic", "atlas", A, "auto")
    future = pool.submit(relay.dispatch, "window", GUI)
    request = receive(relay)
    if reason == "expired":
        monkeypatch.setattr(device.time, "time", lambda: request["expires_at"])
    elif reason == "mode":
        assert relay.exchange(dict(POLL, workspace="desktop")) == EMPTY
    else:
        assert relay.exchange(action(request, reason)) == {"accepted": True}
    assert relay.exchange(action(request, "approve")) == {"accepted": False}
    assert future.result(1) == {"ok": False, "error": error}
    windows.execute.assert_not_called()


@pytest.mark.parametrize("reason", ["stop", "lost", "cancel", "close", "revoke", "timeout"])
def test_inflight_execution_is_cancelled_without_waiting_for_result(windows, broker, monkeypatch, reason):
    relay, pool = broker
    started, release, closed = Event(), Event(), Event()

    def blocked(delivery, request):
        started.set()
        assert release.wait(3)
        return {"ok": True, "output": "late"}

    windows.execute.side_effect = blocked
    windows.close.side_effect = lambda delivery: closed.set()
    if reason == "lost":
        monkeypatch.setattr(device, "_LEASE", 0.25)
    if reason == "timeout":
        monkeypatch.setattr(device, "_TIMEOUT", 0.25)
    relay.bind("window", "topic", "atlas", A, "auto")
    future = pool.submit(relay.dispatch, "window", GUI)
    request = receive(relay)
    try:
        assert relay.exchange(action(request, "approve")) == {"accepted": True}
        assert started.wait(1)
        assert relay.exchange(action(request, "deny")) == {"accepted": False}
        if reason == "stop":
            assert relay.exchange(action(request, "stop")) == {"accepted": True}
        elif reason == "cancel":
            relay.cancel("window")
        elif reason == "close":
            assert relay.exchange(dict(action="close", channel=A)) == {"accepted": True}
        elif reason == "revoke":
            assert relay.exchange(dict(POLL, profiles=[])) == EMPTY
        assert closed.wait(1)
        assert future.result(1)["error"] == ("timeout" if reason == "timeout" else "cancelled")
        assert relay.exchange(POLL) == EMPTY
        assert relay.exchange(action(request, "approve")) == {"accepted": False}
        assert relay.dispatch("window", GUI)["error"] == "unavailable"
    finally:
        release.set()
    windows.close.assert_called_once_with("window")


def test_window_failure_retires_delivery(windows, broker):
    relay, pool = broker
    windows.execute.return_value = {"ok": False, "error": "failed"}
    relay.bind("window", "topic", "atlas", A, "auto")
    future = pool.submit(relay.dispatch, "window", GUI)
    assert relay.exchange(action(receive(relay), "approve")) == {"accepted": True}
    assert future.result(1) == {"ok": False, "error": "failed"}
    assert relay.exchange(POLL) == EMPTY
    assert relay.dispatch("window", GUI)["error"] == "unavailable"


def test_lost_connection_reaps_idle_session_without_another_poll(windows, broker, monkeypatch):
    relay, pool = broker
    closed = Event()
    windows.close.side_effect = lambda delivery: closed.set()
    monkeypatch.setattr(device, "_LEASE", 0.25)
    relay.bind("window", "topic", "atlas", A, "auto")
    future = pool.submit(relay.dispatch, "window", GUI)
    request = receive(relay)
    assert relay.exchange(action(request, "approve")) == {"accepted": True}
    assert future.result(1)["ok"]
    assert relay.exchange(POLL) == dict(EMPTY, sessions=[request])
    assert closed.wait(1)
    assert relay.exchange(POLL) == EMPTY
    assert relay.exchange(action(request, "frame", subscription=1)) == {"frame": None}
    windows.frame.assert_not_called()
    windows.close.assert_called_once_with("window")
