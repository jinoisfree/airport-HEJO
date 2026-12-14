from copy import deepcopy

import pytest

from hejo_app import finance_journal as journal


@pytest.fixture
def state():
    accounts = [
        {"id": name, "kind": kind, "opening": opening, "opened_at": "2026-01-01T00:00:00+09:00"}
        for name, kind, opening in [
            ("a", "bank", "10000"), ("b", "bank", "0"), ("c", "credit", "0"),
            ("w", "wallet", "0"), ("p", "points", "400"), ("d", "debit", "0"),
        ]
    ]
    accounts[-1]["linked_id"] = "a"
    return {"accounts": accounts, "movements": []}


def post(state, account, kind, amount, **fields):
    return journal.save(state, {"account_id": account, "kind": kind, "amount": str(amount),
                                "occurred_at": "2025-12-31T15:00:00Z", **fields})


def test_cash_flows_and_consumption(state):
    post(state, "a", "deposit", 100)
    post(state, "a", "withdraw", 100)
    post(state, "a", "transfer", 1000, peer_id="b")
    post(state, "a", "topup", 3000, peer_id="w")
    post(state, "w", "purchase", 2000)
    post(state, "c", "purchase", 8400, installments="3")
    post(state, "a", "payment", 2800, peer_id="c")
    assert journal.balances(state) == {"a": 3200, "b": 1000, "c": 5600, "w": 1000, "p": 400, "d": 3200}
    assert sum(int(row["spending"]) for row in state["movements"]) == 10400
    with pytest.raises(ValueError):
        post(state, "a", "payment", 5601, peer_id="c")


def test_debit_historical_bank_and_refund(state):
    sale = post(state, "d", "purchase", 600)
    state["accounts"][-1]["linked_id"] = "b"
    journal.save(state, {"id": sale["id"], "amount": "500"})
    post(state, "d", "refund", 200, original_id=sale["id"])
    post(state, "b", "deposit", 1000)
    post(state, "d", "purchase", 100)
    assert journal.balances(state) == {"a": 9700, "b": 900, "c": 0, "w": 0, "p": 400, "d": 900}


def test_combined_refunds_are_bounded_and_atomic(state):
    sale = post(state, "c", "purchase", 8400, points_id="p", points_amount="400")
    ref = {"original_id": sale["id"]}
    post(state, "c", "refund", 2000, points_amount="100", **ref)
    assert journal.balances(state)["p"] == 100
    before = deepcopy(state)
    with pytest.raises(ValueError):
        post(state, "c", "refund", 6401, **ref)
    with pytest.raises(ValueError):
        post(state, "c", "refund", 100, points_amount="301", **ref)
    with pytest.raises(ValueError):
        journal.save(state, {"id": sale["id"], "amount": "1999"})
    with pytest.raises(ValueError):
        journal.delete(state, sale["id"])
    assert state == before
    post(state, "c", "refund", 6400, **ref)
    assert journal.balances(state)["p"] == 400
    assert journal.balances(state)["c"] == 0
    assert sum(int(row["spending"]) for row in state["movements"]) == 0


def test_points_reversal_cannot_overdraw(state):
    earned = post(state, "p", "earn", 100)
    post(state, "p", "expire", 200)
    redeemed = post(state, "p", "redeem", 300)
    with pytest.raises(ValueError):
        journal.delete(state, earned["id"])
    with pytest.raises(ValueError):
        journal.save(state, {"id": redeemed["id"], "amount": "301"})
    assert journal.balances(state)["p"] == 0
    journal.delete(state, redeemed["id"])
    assert journal.balances(state)["p"] == 300


def test_duplicate_and_non_manual_transactions(state):
    main = post(state, "a", "transfer", 2000, peer_id="b")
    extra = post(state, "a", "withdraw", 2000, inbox_id="notice")
    with pytest.raises(ValueError):
        journal.delete(state, extra["id"])
    with pytest.raises(ValueError):
        post(state, "a", "withdraw", 2000, inbox_id="notice")
    main.update(link_id=extra["id"])
    extra.update(link_id=main["id"], suppressed="true")
    assert journal.balances(state)["a"] == 8000
    with pytest.raises(ValueError):
        journal.save(state, {"id": main["id"], "amount": "1000"})
    with pytest.raises(ValueError):
        journal.delete(state, main["id"])


@pytest.mark.parametrize("account,kind,amount,fields", [
    ("a", "transfer", 1, {"peer_id": "a"}),
    ("a", "topup", 1, {"peer_id": "c"}),
    ("a", "deposit", 1, {"occurred_at": "2025-12-31T14:59:59Z"}),
    ("a", "withdraw", 1, {"occurred_at": "2026-01-01"}),
    ("a", "deposit", 0, {}),
    ("a", "withdraw", "1.5", {}),
    ("c", "purchase", 1, {"currency": "USD"}),
    ("c", "purchase", 1, {"points_id": "w", "points_amount": "20"}),
    ("d", "purchase", 1, {"peer_id": "b"}),
    ("c", "refund", 1, {}),
    ("p", "purchase", 1, {}),
    ("a", "adjustment", 1, {}),
])
def test_invalid_movement(state, account, kind, amount, fields):
    with pytest.raises(ValueError):
        post(state, account, kind, amount, **fields)
    assert not state["movements"]
