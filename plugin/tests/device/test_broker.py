from concurrent.futures import ThreadPoolExecutor
import time

import pytest

from hejo_app import device


A = "a" * 64
B = "b" * 64
ARGS = {"op": "command", "payload": {"name": "date"}}
POLL = {"action": "poll", "channel": A, "profiles": ["atlas"], "workspace": "auto"}
EMPTY = {"request": None, "active_ids": [], "device_version": 2}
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


def receive(relay, channel=A, workspace="auto"):
    end = time.monotonic() + 2
    while time.monotonic() < end:
        data = relay.exchange(dict(POLL, channel=channel, workspace=workspace))
        if data["request"]:
            assert data["request"]["id"] in data["active_ids"]
            return data["request"]
        time.sleep(0.001)
    pytest.fail("기기 작업 도착 시간 초과")


def result(request, channel=A):
    return {"action": "result", "id": request["id"], "channel": channel,
            "ok": True, "output": "done", "error": ""}


def test_pending_steer_waits_for_acceptance(broker):
    relay, pool = broker
    relay.reserve_steer("child", "phone", "topic", "atlas", A, "auto", seq=1)
    for delivery in ("phone", "child"):
        assert pool.submit(relay.dispatch, delivery, ARGS).result(1)["error"] == "unavailable"
    relay.resolve_steer("child", accepted=True)
    future = pool.submit(relay.dispatch, "phone", ARGS)
    request = receive(relay)
    assert request["delivery_id"] == "phone"
    assert relay.exchange(result(request)) == {"accepted": True}
    assert future.result(1)["ok"]


@pytest.mark.parametrize("accepted", [True, False])
@pytest.mark.parametrize("withdraw", ["close", "profile", "workspace"])
def test_withdrawal_during_steer_cannot_be_undone_by_a_late_result(broker, accepted, withdraw):
    relay, pool = broker
    relay.reserve_steer("child", "phone", "topic", "atlas", A, "auto", seq=1)
    if withdraw == "close":
        relay.exchange({"action": "close", "channel": A})
    elif withdraw == "profile":
        relay.exchange(dict(POLL, profiles=[]))
    else:
        relay.exchange(dict(POLL, workspace="desktop"))
    relay.resolve_steer("child", accepted=accepted)
    for delivery in ("phone", "child"):
        assert pool.submit(relay.dispatch, delivery, ARGS).result(1)["error"] == "unavailable"


def test_late_receipt_cannot_restore_an_older_channel_after_close(broker):
    relay, pool = broker
    relay.reserve_steer("older", "phone", "topic", "atlas", A, "auto", seq=1)
    relay.reserve_steer("newer", "phone", "topic", "atlas", B, "auto", seq=2)
    relay.resolve_steer("newer", accepted=True)
    relay.exchange(dict(action="close", channel=B))
    relay.resolve_steer("older", accepted=True)
    assert pool.submit(relay.dispatch, "phone", ARGS).result(1)["error"] == "unavailable"


def test_same_channel_cannot_upgrade_a_running_workspace(broker):
    relay, pool = broker
    relay.bind("primary", "topic", "atlas", A, "auto")
    relay.reserve_steer("child", "primary", "topic", "atlas", A, "desktop", seq=1)
    relay.resolve_steer("child", accepted=True)
    assert pool.submit(relay.dispatch, "primary", GUI).result(1)["error"] == "unavailable"


def test_replacing_a_channel_never_replays_a_dispatched_request(broker):
    relay, pool = broker
    work = pool.submit(relay.dispatch, "one", ARGS)
    old = receive(relay)
    relay.reserve_steer("child", "one", "topic_one", "atlas", B, "auto", seq=1)
    assert relay.exchange(dict(POLL, channel=B)) == EMPTY
    relay.resolve_steer("child", accepted=True)
    assert work.result(1)["error"] == "cancelled"
    assert relay.exchange(result(old)) == {"accepted": False}
    assert relay.exchange(dict(POLL, channel=B)) == EMPTY
    new_work = pool.submit(relay.dispatch, "one", ARGS)
    new = receive(relay, B)
    assert new["id"] != old["id"]
    assert relay.exchange(result(new, B)) == {"accepted": True}
    assert new_work.result(1)["ok"]


def test_unapproved_profile_and_revocation_block_only_device_requests(broker):
    relay, pool = broker
    relay.reserve_steer("child", "phone", "topic", "atlas", A, "auto", seq=1)
    relay.resolve_steer("child", accepted=True)
    assert relay.exchange(dict(POLL, profiles=["mira"])) == EMPTY
    assert pool.submit(relay.dispatch, "phone", ARGS).result(1)["error"] == "unavailable"
    relay.reserve_steer("later", "phone", "topic", "atlas", B, "auto", seq=2)
    relay.resolve_steer("later", accepted=True)
    work = pool.submit(relay.dispatch, "phone", ARGS)
    request = receive(relay, B)
    assert relay.exchange(dict(POLL, channel=B, profiles=[])) == EMPTY
    assert work.result(1)["error"] == "cancelled"
    assert relay.exchange(result(request, B)) == {"accepted": False}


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
    (dict(result({"id": ""})), "id"),
])
def test_malformed_exchange(broker, body, field):
    relay, _ = broker
    with pytest.raises(ValueError, match=f"^{field}$"):
        relay.exchange(body)


@pytest.mark.parametrize("action", ["approve", "deny", "stop", "frame", "unsubscribe"])
def test_removed_actions_cannot_affect_an_active_run(broker, action):
    relay, pool = broker
    future = pool.submit(relay.dispatch, "one", ARGS)
    request = receive(relay)
    body = {"action": action, "channel": A, "id": request["id"]}
    if action in ("frame", "unsubscribe"):
        body["subscription"] = 1
    with pytest.raises(ValueError, match="^action$"):
        relay.exchange(body)
    assert relay.exchange(POLL) == dict(EMPTY, active_ids=[request["id"]])
    assert relay.exchange(result(request)) == {"accepted": True}
    assert future.result(1)["ok"]


@pytest.mark.parametrize("mode,args", [(None, GUI), ("auto", GUI), ("isolated", GUI), ("isolated", ARGS)])
def test_replay_cannot_upgrade_a_restricted_sender(broker, mode, args):
    relay, pool = broker
    relay.bind("restricted", "topic", "atlas", A, mode)
    relay.bind("restricted", "topic", "atlas", A, "desktop")
    future = pool.submit(relay.dispatch, "restricted", args)
    assert future.result(1) == {"ok": False, "error": "unavailable"}
    assert relay.exchange(dict(POLL, workspace=mode or "desktop")) == EMPTY


@pytest.mark.parametrize("mode", ["auto", "isolated"])
def test_desktop_requires_matching_poll_and_new_delivery_after_mode_change(broker, mode):
    relay, pool = broker
    relay.bind("screen", "topic", "atlas", A, "desktop")
    first = pool.submit(relay.dispatch, "screen", GUI)
    request = receive(relay, workspace="desktop")
    assert request["location"] == "desktop"
    assert relay.exchange(dict(POLL, workspace=mode)) == EMPTY
    assert first.result(1) == {"ok": False, "error": "cancelled"}
    assert relay.exchange(result(request)) == {"accepted": False}
    assert relay.exchange(dict(POLL, workspace="desktop")) == EMPTY
    assert relay.dispatch("screen", GUI)["error"] == "unavailable"

    relay.bind("new", "topic", "atlas", A, "desktop")
    second = pool.submit(relay.dispatch, "new", GUI)
    new = receive(relay, workspace="desktop")
    assert new["id"] != request["id"]
    assert relay.exchange(result(new)) == {"accepted": True}
    assert second.result(1) == {"ok": True, "output": "done"}


def test_legacy_isolated_poll_invalidates_already_sent_local_request(broker):
    relay, pool = broker
    future = pool.submit(relay.dispatch, "one", ARGS)
    request = receive(relay)
    assert relay.exchange(dict(POLL, workspace="isolated")) == EMPTY
    assert relay.exchange(result(request)) == {"accepted": False}
    assert future.result(1) == {"ok": False, "error": "unavailable"}
