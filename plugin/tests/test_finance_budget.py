"""월별 배분 입력 검증, 이전 달 복사와 실제 사용액."""

import pytest

from hejo_app import finance_budget as budget


PLAN = dict(action="allocation", month="2026-01", salary="100",
            allowance="10", living="50", fixed="0", investment="40")


@pytest.mark.parametrize("invalid", [
    dict(month="2026-13"), dict(salary="101"), dict(living="50.0"),
    dict(allowance="-1", living="61"), dict(fixed=0),
    dict(salary="0", allowance="0", living="0", investment="0"),
    dict(action="allocation_copy"),
])
def test_invalid_change_preserves_plan(invalid):
    state = {}
    budget.change(state, PLAN)
    before = budget.rows(state, "2026-01")
    with pytest.raises(ValueError):
        budget.change(state, dict(PLAN, **invalid))
    assert budget.rows(state, "2026-01") == before


def test_copy_requires_previous_month_and_leaves_total_budget_alone():
    state = dict(budgets={"2026-01": "75"})
    copy = dict(action="allocation_copy", month="2026-01")
    assert budget.rows(state, "2026-01") == []
    with pytest.raises(ValueError):
        budget.change(state, copy)
    budget.change(state, dict(PLAN, month="2025-12"))
    budget.change(state, copy)
    budget.change(state, dict(PLAN, month="2025-12", living="49", fixed="1"))
    assert budget.rows(state, "2026-01")[0]["living"] == "50"
    assert state["budgets"] == {"2026-01": "75"}


def test_korean_month_refund_inherits_purchase_and_excludes_duplicates():
    at = "2025-12-31T15:00:00Z"
    state = dict(movements=[
        dict(id="old", occurred_at="2025-12-31T14:59:59Z", kind="purchase",
             bucket="living", spending="21"),
        dict(occurred_at=at, kind="refund", original_id="old", spending="-6"),
        dict(occurred_at=at, kind="transfer", amount="15", spending="0", bucket="investment"),
        dict(occurred_at=at, kind="withdraw", amount="3", spending="0", bucket="fixed"),
        dict(occurred_at=at, kind="withdraw", amount="30", spending="0"),
        dict(id="a", occurred_at=at, kind="purchase", spending="9", bucket="allowance"),
        dict(id="b", occurred_at=at, kind="purchase", spending="7"),
        dict(id="c", occurred_at=at, kind="purchase", spending="9", suppressed="true"),
    ], transactions=[dict(occurred_at=at, kind="approve", currency="KRW", amount="2")])
    budget.change(state, PLAN)
    assert budget.rows(state, "2026-01") == [
        dict(type="allocation", month="2026-01", salary="100", allowance="10",
             living="50", fixed="0", investment="40", allowance_used="9",
             living_used="-6", fixed_used="3", investment_used="15", unassigned="9")]
