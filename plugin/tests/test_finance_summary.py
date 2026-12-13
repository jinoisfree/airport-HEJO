"""계약 17절의 월별 집계와 예산·분류 명령."""

from datetime import datetime

import pytest

from hejo_app import finance_journal as journal
from hejo_app.finance_ledger import save
from hejo_app.finance_summary import asset_summary, change, expense_rows, summarize

NOW = datetime.fromisoformat("2026-01-01T12:00:00+09:00")
PURCHASE = dict(merchant="구름별문구", card="가상카드", category="문구",
                occurred_at="2025-12-31T15:00:00Z", amount="8400")


@pytest.fixture
def state():
    return dict(transactions=[], budgets={}, rules={})


def test_empty_summary(state):
    assert summarize(state, "2026-01", NOW) == [
        dict(type="summary", currency="KRW", month="2026-01",
             total="0", today="0", previous="0", budget="0")
    ]


@pytest.fixture
def assets(state):
    state["accounts"] = [
        dict(id=key, name=key, kind=kind, opening=opening, linked_id="a" if kind == "debit" else "",
             opened_at="2025-12-01T00:00:00Z")
        for key, kind, opening in (("a", "bank", "1000"), ("b", "bank", "0"),
                                   ("체크", "debit", "0"), ("신용", "credit", "50"),
                                   ("페이", "wallet", "100"), ("적립", "points", "80"))
    ]
    state["movements"] = []
    return state


def test_current_balances_and_monthly_bank_flows(assets):
    def move(account, kind, amount, occurred_at=NOW.isoformat(), **fields):
        return journal.save(assets, dict(account_id=account, kind=kind, amount=amount,
                                         occurred_at=occurred_at, **fields))

    move("a", "deposit", "90", occurred_at="2025-12-31T14:59:59Z")
    move("a", "transfer", "200", peer_id="b", occurred_at="2025-12-31T15:00:00Z")
    move("체크", "purchase", "70")
    move("a", "payment", "20", peer_id="신용")
    move("a", "topup", "40", peer_id="페이")
    move("페이", "purchase", "30", points_id="적립", points_amount="10")
    duplicate = move("a", "withdraw", "70")
    duplicate.update(suppressed="true", link_id="paired")
    assets["movements"].append(dict(duplicate, id="adjust", kind="adjustment",
                                    suppressed="false", link_id="", delta="5"))
    dues = [dict(date="2026-01-10", amount="30"), dict(date="2026-02-10", amount="50")]
    assert asset_summary(assets, "2026-01", journal.balances(assets), dues) == dict(
        type="asset_summary", month="2026-01", assets="1075", debt="30", net="1045",
        points="70", inflow="200", outflow="330", spending="100", due="30",
        salary="0", other_income="0", income="0", unclassified="0")


def test_asset_summary_separates_income_from_bank_inflow(assets):
    fields = dict(account_id="a", kind="deposit", occurred_at=NOW.isoformat())
    journal.save(assets, dict(fields, amount="300000"))["income_kind"] = "salary"
    journal.save(assets, dict(fields, amount="20"))["income_kind"] = "other"
    journal.save(assets, dict(fields, amount="500"))
    summary = asset_summary(assets, "2026-01", journal.balances(assets), [])
    assert summary["inflow"] == "300520"
    assert summary["salary"] == "300000"
    assert summary["other_income"] == "20"
    assert summary["income"] == "300020"
    assert summary["unclassified"] == "500"


def test_expenses_combine_legacy_and_net_movement_once(assets):
    old = save(assets["transactions"], PURCHASE)
    change(assets, dict(action="rule", merchant=old["merchant"], category="취미"))
    fields = dict(account_id="신용", occurred_at=NOW.isoformat())
    original = journal.save(assets, dict(fields, kind="purchase", amount="300",
                                         merchant=old["merchant"]))
    journal.save(assets, dict(fields, kind="refund", amount="80", original_id=original["id"]))
    assets["movements"].append(dict(original, id="duplicate", suppressed="true"))
    rows = expense_rows(assets)
    assert [(r["kind"], r["amount"], r["category"]) for r in rows] == [
        ("approve", "8400", "문구"), ("approve", "300", "취미"), ("cancel", "80", "취미")]
    summary = summarize(assets, "2026-01", NOW)
    assert summary[0]["total"] == summary[0]["today"] == "8620"
    assert asset_summary(assets, "2026-01", journal.balances(assets), [])["spending"] == "8620"
    assert dict(type="card", name="신용", currency="KRW", total="220") in summary
    assert assets["transactions"] == [old]


def test_korean_calendar_and_installments(state):
    ledger = state["transactions"]
    save(ledger, dict(PURCHASE, occurred_at="2025-12-31T14:59:59Z", amount="500"))
    original = save(ledger, dict(PURCHASE, installments="3"))
    save(ledger, dict(kind="cancel", original_id=original["id"], amount="1400",
                      occurred_at="2026-01-01T15:00:00Z"))
    save(ledger, dict(PURCHASE, occurred_at="2026-01-31T15:00:00Z"))
    change(state, dict(action="budget", month="2026-01", amount="10000"))
    rows = summarize(state, "2026-01", NOW)
    assert rows[0] == dict(type="summary", currency="KRW", month="2026-01",
                           total="7000", today="8400", previous="500", budget="10000")
    assert {r["type"]: (r["name"], r["total"]) for r in rows[1:]} == {
        "category": ("문구", "7000"), "card": ("가상카드", "7000")
    }
    assert summarize(state, "2026-02", NOW)[0]["previous"] == "7000"


def test_currency_scale_rounding_and_separate_balances(state):
    ledger = state["transactions"]
    save(ledger, dict(PURCHASE, currency="USD", amount="125", rate="1320.4"))
    save(ledger, dict(PURCHASE, currency="JPY", amount="10", rate="9.1"))
    save(ledger, dict(PURCHASE, currency="USD", amount="250"))
    change(state, dict(action="budget", month="2026-01", amount="2000"))
    rows = summarize(state, "2026-01", NOW)
    assert {(r["type"], r["currency"]): r["total"] for r in rows} == {
        (kind, code): value for kind in ("summary", "category", "card")
        for code, value in (("KRW", "1742"), ("USD", "250"))
    }
    assert next(r for r in rows if r["currency"] == "USD" and r["type"] == "summary")["budget"] == "0"


def test_partial_foreign_cancellations_leave_no_rounding_residue(state):
    ledger = state["transactions"]
    original = save(ledger, dict(PURCHASE, currency="USD", amount="2", rate="1350"))
    for _ in range(2):
        save(ledger, dict(kind="cancel", original_id=original["id"],
                          amount="1", occurred_at=NOW.isoformat()))
    assert all(r["total"] == "0" for r in summarize(state, "2026-01", NOW))


def test_rules_affect_new_purchases_only(state):
    old = save(state["transactions"], PURCHASE)
    change(state, dict(action="rule", merchant="구름별문구", category="취미"))
    assert state["rules"] == {"구름별문구": "취미"}
    assert old["category"] == "문구"
    change(state, dict(action="unrule", merchant="구름별문구"))
    assert not state["rules"]


@pytest.mark.parametrize("cmd", [
    dict(action="budget", month="2026-1", amount="1"),
    dict(action="budget", month="2026-13", amount="1"),
    dict(action="budget", month="2026-01", amount="-1"),
    dict(action="budget", month="2026-01", amount="0.1"),
    dict(action="budget", month="2026-01", amount=1),
    dict(action="rule", merchant=" ", category="취미"),
    dict(action="rule", merchant="구름별문구"),
    dict(action="unrule", merchant="미등록"),
    dict(action="other"),
])
def test_invalid_settings_keep_state(state, cmd):
    with pytest.raises(ValueError):
        change(state, cmd)
    assert not state["rules"] and not state["budgets"]
