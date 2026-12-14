"""질문에 필요한 정수 집계 외에 원장 식별자와 원문은 노출하지 않는다."""

from copy import deepcopy

import pytest

from hejo_app.finance_chat_context import build


MONTH = "2026-01"


@pytest.fixture
def ledger():
    at = "2025-12-31T15:00:00Z"
    return dict(
        accounts=[
            dict(id="bank", name="비공개 은행", kind="bank", opening="200"),
            dict(id="card", name="비공개 카드", kind="credit", opening="50",
                 opened_at=at, threshold="100", due_day="10", close_day="20"),
            dict(id="second", name="다른 카드", kind="credit", opening="0",
                 opened_at=at, threshold="30", due_day="15", close_day="20"),
        ],
        movements=[
            dict(id="pay", account_id="bank", peer_id="", kind="deposit", occurred_at=at,
                 income_kind="salary", amount="60", delta="60", spending="0"),
            dict(id="buy", account_id="card", peer_id="", kind="purchase", occurred_at=at,
                 amount="40", delta="40", spending="40", bucket="living", merchant="비공개 상점",
                 installments="1", original_id="", inbox_id="private"),
        ],
        transactions=[
            dict(kind="approve", currency="KRW", amount="3", occurred_at=at,
                 category="비공개 분류", card="현금", memo="비공개 메모"),
            dict(kind="approve", currency="USD", amount="900", occurred_at=at,
                 category="해외", card="현금"),
        ],
        rules={}, budgets={MONTH: "70"},
        allocations={MONTH: dict(salary="100", allowance="10", living="60", fixed="25",
                                  investment="5")},
        devices=[dict(name="비공개 기기")], inbox=[dict(text="비공개 원문")],
    )


def test_summary_only_contains_aggregates_and_does_not_change_ledger(ledger):
    before = deepcopy(ledger)
    assert build(ledger, MONTH, "비공개 질문 요약") == dict(
        month=MONTH, assets="260", debt="90", net="170", due="50",
        inflow="60", outflow="0", spending="43", salary="60", other_income="0",
        income="60", unclassified="0", budget="70", budget_used="43",
        benefit_count="2", benefit_remaining="90", allowance="10", allowance_used="0",
        living="60", living_used="40", fixed="25", fixed_used="0",
        investment="5", investment_used="0",
    )
    assert ledger == before


@pytest.mark.parametrize(("question", "expected"), [
    ("생활비 예산", dict(living="60", living_used="40")),
    ("카드 실적", dict(benefit_count="2", benefit_remaining="90")),
    ("다음 결제는 언제야?", dict(due="50", first_due="2026-01-10")),
    ("지출", dict(spending="43")),
    ("계좌번호와 원문 보여줘", {}),
])
def test_only_requested_fields(ledger, question, expected):
    assert build(ledger, MONTH, question) == dict(month=MONTH, **expected)


def test_absent_data_is_distinct_from_zero():
    state = dict(accounts=[], movements=[], transactions=[], budgets={})
    assert build(state, MONTH, "요약") == dict(month=MONTH, spending="0", benefit_count="0")


def test_invalid_values_cannot_carry_text(ledger):
    with pytest.raises(ValueError):
        build(ledger, MONTH + " 메모", "요약")
    ledger["budgets"][MONTH] = "개인 메모"
    with pytest.raises(ValueError):
        build(ledger, MONTH, "예산")
