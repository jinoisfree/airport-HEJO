"""입금 분류, 한국 월 경계 및 연결·해제 시 수입 계산."""

import pytest

from hejo_app import finance_income as income, finance_matching as matching


DEPOSIT = dict(id="in", kind="deposit", amount="300000", account_id="bank",
               occurred_at="2026-01-31T15:00:00Z")


def test_monthly_income_excludes_unclassified_and_uses_korean_month():
    state = dict(movements=[
        dict(DEPOSIT, income_kind="salary"),
        dict(DEPOSIT, id="second", amount="500"),
        dict(DEPOSIT, id="third", amount="20"),
        dict(DEPOSIT, id="previous", occurred_at="2026-01-31T14:59:59Z"),
    ])
    income.change(state, dict(id="third", income_kind="other"))
    assert income.totals(state, "2026-02") == dict(
        salary="300000", other_income="20", income="300020", unclassified="500")
    income.change(state, dict(id="in", income_kind="unclassified"))
    assert income.totals(state, "2026-02") == dict(
        salary="0", other_income="20", income="20", unclassified="300500")


@pytest.mark.parametrize("kind", ["withdraw", "transfer"])
def test_link_excludes_deposit_but_preserves_classification_for_unlink(kind):
    state = dict(movements=[DEPOSIT.copy(), dict(DEPOSIT, id="out", kind=kind,
                                                 account_id="another", peer_id="bank")])
    income.change(state, dict(id="in", income_kind="salary"))
    matching.link(state, "out", "in")
    with pytest.raises(ValueError):
        income.change(state, dict(id="in", income_kind="other"))
    assert income.totals(state, "2026-02") == dict(
        salary="0", other_income="0", income="0", unclassified="0")
    matching.unlink(state, "in")
    assert income.totals(state, "2026-02")["salary"] == "300000"


@pytest.mark.parametrize("key, kind", [("unknown", "salary"), ("out", "other"), ("in", "invalid")])
def test_invalid_income_target_or_kind(key, kind):
    state = dict(movements=[DEPOSIT.copy(), dict(DEPOSIT, id="out", kind="withdraw")])
    with pytest.raises(ValueError):
        income.change(state, dict(id=key, income_kind=kind))
