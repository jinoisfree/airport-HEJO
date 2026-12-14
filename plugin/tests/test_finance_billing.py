"""원장의 신용카드 거래를 선택 월의 미납 청구액으로 환산한다."""

import pytest

from hejo_app.finance_billing import schedule
from hejo_app.finance_journal import save


@pytest.fixture
def state():
    opened = "2023-12-01T00:00:00+09:00"
    return dict(accounts=[
        dict(id="card", kind="credit", opening="0", opened_at=opened, close_day="20", due_day="31"),
        dict(id="bank", kind="bank", opening="5000", opened_at=opened),
    ], movements=[])


def post(state, amount, at="2023-12-20T14:59:59Z", **fields):
    row = dict(account_id="card", kind="purchase", amount=str(amount), occurred_at=at)
    return save(state, row | fields)["id"]


def test_close_inclusive_korean_time_and_leap_month(state):
    first = post(state, 1001, installments="3")
    second = post(state, 80, "2023-12-20T15:00:00Z")
    assert schedule(state, "2023-12") == []
    assert schedule(state, "2024-01") == [
        dict(type="due", account_id="card", date="2024-01-31", amount="334",
             movement_id=first, installment="1")]
    assert schedule(state, "2024-02") == [
        dict(type="due", account_id="card", date="2024-02-29", amount="334",
             movement_id=first, installment="2"),
        dict(type="due", account_id="card", date="2024-02-29", amount="80",
             movement_id=second, installment="1")]
    assert schedule(state, "2024-03")[0]["amount"] == "333"
    assert schedule(state, "2024-04") == []


@pytest.mark.parametrize("day, month, expected", [
    ("15", "2024-06", "2024-06-14"),
    ("15", "2024-09", "2024-09-13"),
    ("15", "2024-07", "2024-07-15"),
    ("31", "2024-06", "2024-06-28"),
])
def test_early_weekend_after_month_end_clamp(state, day, month, expected):
    state["accounts"][0].update(due_day=day, weekend_early="true")
    post(state, 900, installments="9")
    assert schedule(state, month)[0]["date"] == expected


def test_shifted_installment_belongs_only_to_previous_month(state):
    card = state["accounts"][0]
    card.update(due_day="1", weekend_early="false")
    post(state, 300, "2024-04-10T00:00:00+09:00", installments="3")
    assert schedule(state, "2024-06")[0]["date"] == "2024-06-01"
    card.update(weekend_early="true")
    assert [(r["date"], r["installment"]) for r in schedule(state, "2024-05")] == [
        ("2024-05-01", "1"), ("2024-05-31", "2")]
    assert schedule(state, "2024-06") == []
    post(state, 125, "2024-05-31T00:00:00+09:00", account_id="bank", kind="payment", peer_id="card")
    assert [r["amount"] for r in schedule(state, "2024-05")] == ["75"]
    assert schedule(state, "2024-07")[0]["amount"] == "100"


def test_opening_after_shifted_friday_waits_for_next_due(state):
    state["accounts"][0].update(opening="50", opened_at="2024-08-31T00:00:00+09:00",
                                due_day="1", weekend_early="true")
    assert schedule(state, "2024-08") == []
    assert schedule(state, "2024-09") == []
    assert schedule(state, "2024-10")[0]["date"] == "2024-10-01"


def test_only_active_credit_purchases_and_net_refunds(state):
    first = post(state, 100, installments="3")
    post(state, 2, kind="refund", original_id=first)
    post(state, 50, account_id="bank")
    post(state, 100)
    state["movements"][-1].update(suppressed="true", link_id=first)
    assert [[r["amount"] for r in schedule(state, month)]
            for month in ("2024-01", "2024-02", "2024-03")] == [["33"], ["33"], ["32"]]
    post(state, 98, kind="refund", original_id=first)
    assert all(schedule(state, month) == [] for month in ("2024-01", "2024-02", "2024-03"))


def test_payment_covers_opening_then_earliest_installments(state):
    state["accounts"][0].update(opening="180", due_day="10")
    post(state, 600, installments="3")
    assert schedule(state, "2023-12") == [
        dict(type="due", account_id="card", date="2023-12-10", amount="180",
             movement_id="", installment="1")]
    post(state, 420, "2024-02-10T10:00:00+09:00", account_id="bank", kind="payment", peer_id="card")
    assert schedule(state, "2023-12") == []
    assert schedule(state, "2024-01") == []
    assert schedule(state, "2024-02")[0]["amount"] == "160"
    assert schedule(state, "2024-03")[0]["amount"] == "200"


def test_opening_after_due_and_adjustments(state):
    state["accounts"][0].update(opening="50", due_day="10", opened_at="2023-12-11T00:00:00+09:00")
    for key, delta in (("increase", "25"), ("decrease", "-10")):
        state["movements"].append(dict(id=key, account_id="card", kind="adjustment", delta=delta,
                                       occurred_at="2023-12-15T00:00:00+09:00"))
    assert schedule(state, "2023-12") == []
    assert [(r["movement_id"], r["amount"]) for r in schedule(state, "2024-01")] == [
        ("", "40"), ("increase", "25")]
