"""메일 후보는 승인을 대체할 수 없으며 수집 성공은 서버에서만 확인한다."""
import json

import pytest

from hejo_app.head.recall_export_flow import export_state


@pytest.fixture
def snapshot():
    lease = dict(nonce="a" * 32, expires=86400)
    event = dict(nonce=lease["nonce"], source="chat", device="local", revision=1,
                 state="ready", digest="b" * 64, sent=60)
    source = dict(id="chat", device="local", kind="claude_app", model=True,
                  state="waiting", last_success=None)
    return lease, event, dict(storage="ready", revision=1, sources=[source])


def test_duplicate_restart_and_cancel(snapshot):
    lease, event, status = snapshot
    event["state"] = "started"
    assert export_state(*snapshot, 90) == "started"
    event["state"] = "ready"
    saved = json.dumps(snapshot)
    assert export_state(*snapshot, 91) == "awaiting_approval"
    assert export_state(*snapshot, 92) == "awaiting_approval"
    assert json.dumps(snapshot) == saved
    assert export_state(*json.loads(saved), 93) == "awaiting_approval"
    assert export_state(*snapshot, lease["expires"]) == "expired"
    assert export_state({}, event, status, 94) == "disabled"
    assert export_state(dict(lease, nonce="c" * 32), event, status, 94) == "disabled"
    assert export_state(dict(lease, expires=172800), event, status, 94) == "disabled"


@pytest.mark.parametrize("success,expected", [
    ("1970-01-01T00:01:00Z", "awaiting_approval"),
    ("1970-01-01T00:01:01Z", "imported"),
    ("1970-01-01T00:02:00Z", "awaiting_approval"),
    ("invalid", "awaiting_approval"),
])
def test_only_later_server_success(snapshot, success, expected):
    snapshot[2]["sources"][0].update(state="ready", last_success=success)
    assert export_state(*snapshot, 90) == expected


def test_replayed_mail_predating_new_lease(snapshot):
    lease, event, status = snapshot
    lease.update(nonce="c" * 32, expires=86400 + 61)
    event["nonce"] = lease["nonce"]
    assert export_state(*snapshot, 90) == "disabled"
    event["sent"] = 61
    assert export_state(*snapshot, 90) == "awaiting_approval"


@pytest.mark.parametrize("state", ["pending", "waiting"])
def test_retained_success_is_not_current(snapshot, state):
    snapshot[2]["sources"][0].update(state=state, last_success="1970-01-01T00:01:01Z")
    assert export_state(*snapshot, 90) == "awaiting_approval"


def test_duplicate_after_restart_rechecks_authorization(snapshot):
    lease, event, status = snapshot
    status["sources"][0].update(state="ready", last_success="1970-01-01T00:01:01Z")
    saved = json.dumps([lease, event])
    assert export_state(*snapshot, 90) == "imported"
    status["sources"][0]["model"] = False
    assert export_state(*json.loads(saved), status, 91) == "disabled"
    status["sources"][0]["model"] = True
    status["revision"] += 1
    assert export_state(*json.loads(saved), status, 92) == "disabled"


@pytest.mark.parametrize("change", [
    dict(state="imported"), dict(state="downloading"), dict(state="verified"),
    dict(state="failed"), dict(digest="A" * 64), dict(digest=None), dict(sent=91),
    dict(sent=True), dict(revision=True), dict(revision=2), dict(source="other"),
    dict(device="other"), dict(last_success="1970-01-01T00:01:01Z"),
])
def test_reject_forged_event(snapshot, change):
    snapshot[1].update(change)
    assert export_state(*snapshot, 90) == "disabled"


@pytest.mark.parametrize("change", [
    dict(model=False), dict(model=1), dict(kind="paseo"), dict(state="blocked"),
])
def test_current_permission_required(snapshot, change):
    snapshot[2]["sources"][0].update(change)
    assert export_state(*snapshot, 90) == "disabled"


def test_incomplete_or_ambiguous_snapshot(snapshot):
    for record in snapshot:
        for key in list(record):
            value = record.pop(key)
            assert export_state(*snapshot, 90) == "disabled"
            record[key] = value
    status = snapshot[2]
    status["storage"] = "unavailable"
    assert export_state(*snapshot, 90) == "disabled"
    status["storage"] = "ready"
    status["sources"] *= 2
    assert export_state(*snapshot, 90) == "disabled"
