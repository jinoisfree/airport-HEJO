"""실제 원장의 증감과 중복 연결 경계를 함께 검사한다."""

import pytest

from hejo_app import finance_journal as journal
from hejo_app.finance_matching import auto_link, candidates, link, unlink


@pytest.fixture
def state():
    accounts = [
        dict(id=key, kind=kind, opening="1000", opened_at="2026-01-01T00:00:00Z",
             linked_id="a" if kind == "debit" else "")
        for key, kind in (("a", "bank"), ("b", "bank"), ("c", "credit"),
                          ("d", "debit"), ("w", "wallet"))
    ]
    return {"accounts": accounts, "movements": []}


def add(state, account, kind, peer="", **fields):
    cmd = dict(account_id=account, kind=kind, peer_id=peer, amount="100",
               occurred_at="2026-02-01T05:00:00Z")
    return journal.save(state, cmd | fields)


@pytest.mark.parametrize("account,kind,peer,bank,direction", [
    ("d", "purchase", "", "a", "withdraw"),
    ("a", "transfer", "b", "a", "withdraw"),
    ("a", "transfer", "b", "b", "deposit"),
    ("a", "topup", "w", "a", "withdraw"),
    ("a", "payment", "c", "a", "withdraw"),
])
def test_bank_duplicate_is_reversible(state, account, kind, peer, bank, direction):
    main = add(state, account, kind, peer, inbox_id="first")
    once = journal.balances(state)
    extra = add(state, bank, direction, inbox_id="second")
    twice = journal.balances(state)
    assert once != twice
    auto_link(state, extra)
    candidate, = candidates(state)
    assert (candidate["id"], candidate["peer_id"]) == (main["id"], extra["id"])
    link(state, extra["id"], main["id"])
    assert journal.balances(state) == once
    assert candidates(state) == []
    with pytest.raises(ValueError):
        link(state, main["id"], extra["id"])
    unlink(state, main["id"])
    assert journal.balances(state) == twice
    with pytest.raises(ValueError):
        unlink(state, main["id"])


def test_bank_transfer_keeps_both_legs(state):
    outgoing = add(state, "a", "withdraw")
    incoming = add(state, "b", "deposit")
    link(state, outgoing["id"], incoming["id"])
    totals = journal.balances(state)
    assert (totals["a"], totals["b"]) == (900, 1100)


@pytest.mark.parametrize("bank,direction,amount", [
    ("b", "withdraw", "100"), ("a", "deposit", "100"), ("a", "withdraw", "99"),
])
def test_bank_mismatch(state, bank, direction, amount):
    main = add(state, "d", "purchase")
    extra = add(state, bank, direction, amount=amount)
    assert not candidates(state)
    with pytest.raises(ValueError):
        link(state, main["id"], extra["id"])
    assert not main["link_id"] and not extra["link_id"]


def test_unique_pay_notification_and_manual_override(state):
    card = add(state, "c", "purchase", inbox_id="card", merchant="가상문구")
    pay = add(state, "c", "purchase", inbox_id="pay", merchant="가상문구",
              occurred_at="2026-02-01T14:00:00+09:00")
    pay["pay_via"] = "true"
    auto_link(state, pay)
    assert card["link_id"] == pay["id"] and pay["link_id"] == card["id"]
    assert journal.balances(state)["c"] == 1100
    unlink(state, pay["id"])
    auto_link(state, card)
    assert journal.balances(state)["c"] == 1200
    link(state, card["id"], pay["id"])
    assert journal.balances(state)["c"] == 1100


def test_ambiguous_notifications_and_refund(state):
    for key in ("first", "second"):
        add(state, "c", "purchase", inbox_id=key, merchant="가상문구")
    pay = add(state, "c", "purchase", inbox_id="pay", merchant="가상문구")
    pay["pay_via"] = "true"
    auto_link(state, pay)
    assert len(candidates(state)) == 2
    add(state, "c", "refund", original_id=pay["id"])
    assert not candidates(state)
