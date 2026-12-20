"""직원 도구의 실시간 요청과 현재 제출을 결속하는 계약."""

from concurrent.futures import ThreadPoolExecutor
import json

import pytest

from hejo_app.head import vault_relay
from hejo_app.head.vault_relay import VaultRelay


def _turn(relay, admission="first", session="alpha", generation=None):
    return relay.begin(session, "epoch", 5, dict(admission_id=admission, execution_generation=generation))


def _events(admission="first", session="alpha", manager="bitwarden", request="a" * 64):
    def frame(seq, kind, **payload):
        return dict(type=kind, session_id=session, admission_id=admission, execution_generation=3,
                    replay_epoch="epoch", seq=seq, payload=payload)
    tool = dict(name="hejo_vault_request", tool_id="model-choice")
    return [
        frame(6, "message.start"),
        frame(8, "tool.start", **tool, args=dict(manager=manager)),
        frame(9, "tool.complete", **tool, args=dict(manager=manager), is_error=False,
              result='{"ok":false,"request":"' + request + '"}'),
    ]


def _collect(turn, events):
    return [manager for event in events if (manager := turn.accept(event)) is not None]


def _listed(result, *, manager="bitwarden", error=False):
    start, request, completed = _events(manager=manager)
    for event in (request, completed):
        event["seq"] += 2
        event["payload"]["args"]["action"] = "vault.unlock"
    tool = dict(name="browser_vault", tool_id="lookup", args={"action": "list"})
    return [start, dict(start, type="tool.start", seq=7, payload=tool),
            dict(start, type="tool.complete", seq=8, payload=dict(tool, result=result, is_error=error)),
            request, completed]


def test_list_only_confirms_explicit_matching_unlock_and_does_not_retain_items():
    result = dict(success=True, locked=[dict(backend="bitwarden")],
                  items=[dict(backend="local", label="fixture-label")], errors=[dict(backend="onepassword")])
    for raw in (result, json.dumps(result)):
        turn = _turn(VaultRelay())
        events = _listed(raw)
        assert not _collect(turn, events[:3])
        assert "fixture-label" not in repr(vars(turn))
        evidence, = _collect(turn, events[3:])
        assert evidence.manager == "bitwarden"
        assert not _collect(_turn(VaultRelay()), _listed(raw, manager="onepassword"))
        assert not _collect(_turn(VaultRelay()), _listed(raw, error=True))
        events[2]["payload"]["args"] = {"action": "fill"}
        assert not _collect(_turn(VaultRelay()), events)


@pytest.mark.parametrize("change", [
    dict(locked=[]), dict(locked=None), dict(locked=[{"backend": "onepassword"}]),
    dict(locked=[{"backend": "bitwarden"}] * 2), dict(success=1),
    dict(errors=[{"backend": "bitwarden"}]), dict(items=[{"backend": "bitwarden"}]),
    dict(errors="locked"), dict(items=[{}]),
])
def test_unconfirmed_list_never_triggers_unlock(change):
    result = dict(success=True, locked=[dict(backend="bitwarden")], items=[])
    assert not _collect(_turn(VaultRelay()), _listed(result | change))
    assert not _collect(_turn(VaultRelay()), _listed('{"success":false,' + json.dumps(result)[1:]))


def test_unlock_cannot_replace_lock_in_either_half_of_a_call():
    for index in (1, 2):
        events = _events()
        events[index]["payload"]["args"]["action"] = "vault.unlock"
        assert not _collect(_turn(VaultRelay()), events)


def test_same_model_id_distinct_staff_and_duplicate_result():
    relay = VaultRelay()
    events = _events()
    turn = _turn(relay, generation=3)
    assert _collect(turn, events + events) == ["bitwarden"]
    assert _turn(relay) is None
    beta = _turn(relay, "second", "beta")
    assert not _collect(beta, _events("second", "beta", "onepassword"))
    events = _events("third", "beta", "onepassword")
    events[2]["payload"]["result"] = dict(ok=False, request="b" * 64)
    assert _collect(_turn(relay, "third", "beta"), events) == ["onepassword"]


def test_concurrent_same_request_has_one_consumer():
    relay = VaultRelay()

    def attempt(index):
        admission = str(index)
        return _collect(_turn(relay, admission), _events(admission))

    with ThreadPoolExecutor(max_workers=8) as pool:
        assert list(pool.map(attempt, range(16))).count(["bitwarden"]) == 1


@pytest.mark.parametrize("receipt", [
    None, {}, dict(admission_id=" "), dict(admission_id=True), dict(admission_id="x", session_id="beta"),
    dict(admission_id="x", execution_generation=True), dict(admission_id="x", execution_generation=0),
    dict(admission_id="x", ref=None), dict(admission_id="x", ref={"session_id": "beta"}),
    dict(admission_id="x", status="rejected"), dict(admission_id="x", outcome="failed"),
])
def test_invalid_submission(receipt):
    assert VaultRelay().begin("alpha", "epoch", 5, receipt) is None


def test_missing_or_mismatched_cursor():
    relay = VaultRelay()
    for session, epoch, seq in (("", "epoch", 0), ("alpha", None, 5), ("alpha", "epoch", False),
                                ("alpha", "epoch", -1), ("alpha", "epoch", 1.0)):
        assert relay.begin(session, epoch, seq, dict(admission_id="x")) is None
    assert not _collect(_turn(relay, generation=4), _events())


@pytest.mark.parametrize("index", [0, 1, 2])
@pytest.mark.parametrize("change", [
    {"session_id": "beta"}, {"admission_id": "other"}, {"replay_epoch": "expired"},
    {"execution_generation": 4}, {"execution_generation": True}, {"execution_generation": 3.0},
    {"seq": True}, {"seq": 5}, {"seq": 8.0},
])
def test_mismatched_envelope_invalidates_turn(index, change):
    events = _events()
    events[index].update(change)
    assert not _collect(_turn(VaultRelay()), events + _events())


@pytest.mark.parametrize("index", [1, 2])
@pytest.mark.parametrize("change", [
    {"tool_id": ""}, {"tool_id": "other"}, {"name": "other"}, {"args": None},
    {"args": dict(manager="onepassword")}, {"args": dict(manager="bitwarden", profile="alpha")},
])
def test_pair_requires_matching_id_name_and_both_managers(index, change):
    events = _events()
    events[index]["payload"].update(change)
    assert not _collect(_turn(VaultRelay()), events)


@pytest.mark.parametrize("change", [
    {"is_error": 0}, {"is_error": True}, {"is_error": None}, {"error": "failed"},
    {"result": '{"ok":true}'}, {"result": '{"ok":false}'},
    {"result": '{"ok":true,"ok":false,"request":"' + "a" * 64 + '"}'},
    {"result": dict(ok=0, request="a" * 64)}, {"result": dict(ok=False, request="a" * 63)},
    {"result": dict(ok=False, request="A" * 64)}, {"result": dict(ok=False, request="a" * 64, extra=1)},
])
def test_error_or_ambiguous_result_cannot_be_replaced(change):
    events = _events()
    events[2]["payload"].update(change)
    assert not _collect(_turn(VaultRelay()), events + [dict(_events()[2], seq=10)])


def test_missing_duplicate_and_interrupted_events():
    start, call, end = _events()
    for events in ([call, end], [start, end], [start, call, dict(end, seq=8)],
                   [start, dict(start, seq=7), call, end],
                   [start, dict(call, seq=7), call, end],
                   [start, call, dict(end, type="message.complete"), dict(end, seq=10)],
                   [start, call, {"type": "_disconnected"}, end]):
        assert not _collect(_turn(VaultRelay()), events)


def test_limits_never_evict_old_evidence(monkeypatch):
    monkeypatch.setattr(vault_relay, "_MAX_RECEIPTS", 1)
    relay = VaultRelay()
    assert _collect(_turn(relay), _events()) == ["bitwarden"]
    assert _turn(relay, "new") is None
    assert _turn(relay) is None
    monkeypatch.setattr(vault_relay, "_MAX_CALLS", 1)
    start, call, end = _events()
    other = dict(call, seq=7, payload=dict(tool_id="unrelated", name="other"))
    assert not _collect(_turn(VaultRelay()), [start, other, call, end])


@pytest.mark.parametrize("change", ["session_id", "execution_generation", "admission_id",
                                     "replay_epoch", "request", "tool_id", "repeat", "none"])
def test_wait_is_bound_to_the_live_request(change):
    turn = _turn(VaultRelay())
    assert _collect(turn, _events()) == ["bitwarden"]
    ref = turn.issued_request
    event = dict(_events()[1], seq=10, payload=dict(name="hejo_vault_wait", tool_id="second", args={"request": ref}))
    if change in event:
        event[change] = 4 if change == "execution_generation" else "other"
    elif change == "request":
        event["payload"]["args"]["request"] = "b" * 64
    elif change == "tool_id":
        event["payload"]["tool_id"] = "model-choice"
    assert turn.accept(event) is None
    if change in ("none", "repeat"):
        assert turn.wait_request == ref and turn.waiting(ref)
        assert turn.accept(dict(event, seq=11, type="tool.complete")) is None
        if change == "repeat":
            assert turn.accept(dict(event, seq=12, payload=dict(event["payload"], tool_id="third"))) is None
    assert turn.wait_request is None and not turn.waiting(ref)
