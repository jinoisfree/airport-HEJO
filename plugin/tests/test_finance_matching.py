"""실제 원장의 증감과 중복 연결 경계를 함께 검사한다."""

import pytest

from hejo_app import finance_duplicates, finance_income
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


@pytest.mark.parametrize("kind,balance", [("withdraw", 1100), ("transfer", 1200)])
def test_transfer_excludes_income_until_unlinked(state, kind, balance):
    outgoing = add(state, "a", kind, "b" if kind == "transfer" else "", inbox_id="first")
    incoming = add(state, "b", "deposit", inbox_id="second")
    cmd = dict(id=incoming["id"], income_kind="salary")
    finance_income.change(state, cmd)
    link(state, outgoing["id"], incoming["id"])
    totals = journal.balances(state)
    assert (totals["a"], totals["b"]) == (900, 1100)
    assert finance_income.totals(state, "2026-02")["income"] == "0"
    with pytest.raises(ValueError):
        finance_income.change(state, cmd | {"income_kind": "other"})
    unlink(state, incoming["id"])
    assert finance_income.totals(state, "2026-02")["salary"] == "100"
    assert journal.balances(state)["b"] == balance


def test_transfer_candidate_time_window(state):
    outgoing = add(state, "a", "withdraw")
    near = add(state, "b", "deposit", occurred_at="2026-02-04T14:00:00+09:00")
    add(state, "b", "deposit", occurred_at="2026-02-04T14:00:01+09:00")
    candidate, = candidates(state)
    assert (candidate["id"], candidate["peer_id"]) == (outgoing["id"], near["id"])


def test_duplicate_target_cannot_be_suppressed(state):
    for account in state["accounts"]:
        account["source"] = account["id"]
    incoming = add(state, "b", "deposit")
    state["inbox"] = [dict(id="notice", status="review", bank="b", amount="100",
                           direction="deposit", occurred_at=incoming["occurred_at"])]
    finance_duplicates.change(state, dict(action="duplicate", id="notice", peer_id=incoming["id"]))
    transfer = add(state, "a", "transfer", "b")
    assert not candidates(state)
    with pytest.raises(ValueError):
        link(state, incoming["id"], transfer["id"])
    outgoing = add(state, "a", "withdraw")
    link(state, outgoing["id"], incoming["id"])
    assert incoming["suppressed"] == "false"
    unlink(state, outgoing["id"])
    finance_duplicates.change(state, dict(action="unduplicate", id="notice"))
    link(state, incoming["id"], transfer["id"])
    assert incoming["suppressed"] == "true"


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
