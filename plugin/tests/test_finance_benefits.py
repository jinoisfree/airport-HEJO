"""신용카드 월 실적의 대상과 귀속 월을 확인한다."""

from hejo_app.finance_benefits import rows


def test_only_credit_cards_with_threshold_even_without_activity():
    state = dict(accounts=[
        dict(id="bank", kind="bank", threshold="300"),
        dict(id="unset", kind="credit"),
        dict(id="zero", kind="credit", threshold="0"),
        dict(id="card", kind="credit", threshold="100"),
    ], movements=[])
    assert rows(state, "2026-01") == [
        dict(type="benefit", account_id="card", month="2026-01",
             threshold="100", actual="0", remaining="100")]


def test_approval_month_and_partial_refund_across_korean_midnight():
    purchase = dict(id="p", account_id="card", kind="purchase", installments="3",
                    occurred_at="2026-01-31T14:59:59Z", amount="120")
    refund = dict(id="r", account_id="card", kind="refund", original_id="p",
                  occurred_at="2026-01-31T15:00:00Z", amount="30", eligible="false")
    state = dict(accounts=[dict(id="card", kind="credit", threshold="100")],
                 movements=[refund, purchase])
    assert rows(state, "2026-01") == [
        dict(type="benefit", account_id="card", month="2026-01",
             threshold="100", actual="120", remaining="0")]
    assert rows(state, "2026-02") == [
        dict(type="benefit", account_id="card", month="2026-02",
             threshold="100", actual="-30", remaining="130")]


def test_suppression_and_eligibility_are_card_specific():
    purchase = dict(id="p", account_id="a", kind="purchase",
                    occurred_at="2026-01-10T00:00:00Z", amount="80")
    refund = dict(account_id="a", kind="refund", occurred_at="2026-01-12T00:00:00Z",
                  amount="15", original_id="p")
    state = dict(accounts=[dict(id=key, kind="credit", threshold="100") for key in ("a", "b")],
                 movements=[
                     purchase, dict(purchase, id="second", account_id="b", amount="20"),
                     dict(purchase, id="skip", eligible="false"),
                     dict(purchase, id="duplicate", suppressed="true"),
                     dict(refund, id="r1", original_id="skip"),
                     dict(refund, id="r2", original_id="duplicate"),
                     dict(refund, id="r3", suppressed="true"),
                     dict(refund, id="r4"),
                 ])
    assert {r["account_id"]: r["actual"] for r in rows(state, "2026-01")} == {"a": "65", "b": "20"}
