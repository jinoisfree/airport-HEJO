"""계약 17절의 월별 집계와 예산·분류 명령."""

from datetime import datetime

import pytest

from hejo_app.finance_ledger import save
from hejo_app.finance_summary import change, summarize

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
