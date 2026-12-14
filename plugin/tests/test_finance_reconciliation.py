from copy import deepcopy
from datetime import datetime

import pytest

from hejo_app import finance_journal as journal
from hejo_app.finance_reconciliation import reconcile


NOW = datetime.fromisoformat("2026-02-01T12:00:00+09:00")


@pytest.fixture
def state():
    accounts = [{"id": kind, "kind": kind, "opening": "100", "opened_at": "2026-01-01T00:00:00Z"}
                for kind in ("bank", "wallet", "credit", "points", "debit")]
    accounts[-1].update(linked_id="bank", opening="0")
    return {"accounts": accounts, "movements": []}


@pytest.mark.parametrize("key,actual,delta", [
    ("bank", "-30", "-130"), ("wallet", "80", "-20"),
    ("credit", "120", "20"), ("points", "0", "-100"),
])
def test_signed_adjustment_preserves_history_and_excludes_spending(state, key, actual, delta):
    reconcile(state, {"account_id": key, "expected": "100", "actual": actual}, NOW)
    row, = state["movements"]
    assert row["id"]
    assert row == {
        "type": "movement", "kind": "adjustment", "account_id": key, "id": row["id"],
        "amount": delta.lstrip("-"), "delta": delta, "occurred_at": "2026-02-01T12:00:00+09:00",
        "peer_id": "", "peer_delta": "0", "points_id": "", "points_amount": "0",
        "points_delta": "0", "spending": "0", "merchant": "", "installments": "1",
        "original_id": "", "link_id": "", "inbox_id": "", "suppressed": "false",
    }
    assert journal.balances(state)[key] == int(actual)
    with pytest.raises(ValueError):
        journal.delete(state, row["id"])
    reconcile(state, {"account_id": key, "expected": actual, "actual": actual}, NOW)
    assert state["movements"] == [row]


def test_intervening_purchase_rejects_stale_balance_before_adjustment(state):
    journal.save(state, {"account_id": "debit", "kind": "purchase", "amount": "20",
                         "occurred_at": NOW.isoformat()})
    before = deepcopy(state)
    cmd = {"account_id": "bank", "actual": "110", "expected": "100"}
    with pytest.raises(ValueError):
        reconcile(state, cmd, NOW)
    assert state == before
    reconcile(state, dict(cmd, expected="80"), NOW)
    assert state["movements"][-1]["delta"] == "30"
    assert journal.balances(state)["debit"] == 110
    assert sum(int(row["spending"]) for row in state["movements"]) == 20


@pytest.mark.parametrize("key,actual", [
    ("unknown", "1"), ("debit", "20"), ("wallet", "-1"), ("points", "-1"),
    ("credit", "-1"), ("bank", "1.2"), ("bank", ""), ("bank", 3),
])
def test_invalid_balance_does_not_post(state, key, actual):
    with pytest.raises(ValueError):
        reconcile(state, {"account_id": key, "actual": actual, "expected": "100"}, NOW)
    assert not state["movements"]
