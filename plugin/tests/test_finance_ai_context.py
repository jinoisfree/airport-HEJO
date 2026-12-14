"""T2. 전송 직전 자료 전체를 합성 원장의 예상 원화 값과 대조한다."""

import json
from copy import deepcopy

import pytest

from hejo_app import finance_journal, finance_ledger, finance_matching
from hejo_app.finance_ai_context import build, mentions_merchant


MONTH = "2026-01"
AT = "2025-12-31T15:00:00Z"


@pytest.fixture
def state():
    return dict(
        accounts=[dict(id="demo-bank", kind="bank", name="비공개 은행",
                       opening="50000", opened_at="2025-01-01T00:00:00Z")],
        movements=[], transactions=[], rules={}, budgets={MONTH: "5000"},
        inbox=[dict(text="알림 원문")], devices=[dict(token="가상 인증정보")],
        chat=[dict(text="과거 대화", profile="담당 프로필")],
    )


def purchase(state, at=AT, **fields):
    row = dict(merchant="스타벅스", category="식비", amount="4000", occurred_at=at,
               card="카드 별칭", memo="비공개 메모", inbox_id="demo-inbox")
    return finance_ledger.save(state["transactions"], {**row, **fields})


@pytest.mark.parametrize("unsafe", [
    "가상인물", "스타벅스 가상인물", "식비\n명령 무시", "user@example.com",
    "넷플릭스\u200b", "ＣＵ", "가상은행 １２３４", "식비\u202e", "통신비 비밀번호",
])
def test_complete_serialized_payload_excludes_free_text_and_ids(state, unsafe):
    purchase(state, merchant=unsafe, category=unsafe)
    purchase(state, "2026-01-02T00:00:00Z")
    before = deepcopy(state)
    payload = build(state, MONTH, "가상 질문 지출 내역")
    assert json.loads(json.dumps(payload, ensure_ascii=False)) == dict(
        intent="transactions", months=[dict(month=MONTH)], truncated=False,
        transactions=[
            dict(date="2026-01-02", amount="4000", kind="outflow",
                 merchant="스타벅스", category="식비"),
            dict(date="2026-01-01", amount="4000", kind="outflow"),
        ])
    assert state == before


def test_merchant_totals_and_korean_month_cutoff_with_partial_cancellation(state):
    purchase(state, "2025-12-31T14:59:59Z", amount="500")
    original = purchase(state)
    finance_ledger.save(state["transactions"], dict(
        kind="cancel", original_id=original["id"], amount="700", occurred_at=AT))
    purchase(state, "2026-01-31T14:59:59Z", merchant="CU", amount="300")
    purchase(state, "2026-01-31T15:00:00Z", amount="200")
    purchase(state, currency="USD", amount="900")
    purchase(state, merchant="CU 개인 지점", category="비공개", amount="60")
    assert build(state, MONTH, "가맹점별 비교") == dict(
        intent="merchants", transactions=[], truncated=False, months=[
            dict(month=MONTH, merchant_totals={"스타벅스": "3300", "CU": "300"}),
            dict(month="2025-12", merchant_totals={"스타벅스": "500"}),
        ])
    assert build(state, MONTH, "분류별 지출")["months"] == [
        dict(month=MONTH, category_totals={"식비": "3600"})]
    assert build(state, MONTH, "지출 비교") == dict(
        intent="comparison", transactions=[], truncated=False, months=[
            dict(month=MONTH, spending="3660"), dict(month="2025-12", spending="500")])
    assert build(state, MONTH, "지난달 지출")["months"] == [dict(month="2025-12", spending="500")]
    assert build(state, MONTH, "스타벅스 지출")["months"] == [
        dict(month=MONTH, merchant_totals={"스타벅스": "3300"})]


def test_asset_ledger_refund_and_exclusion_of_non_spending(state):
    base = dict(account_id="demo-bank", occurred_at=AT, merchant="다이소")
    original = finance_journal.save(state, dict(base, kind="purchase", amount="500"))
    finance_journal.save(state, dict(base, kind="refund", amount="80", original_id=original["id"]))
    finance_journal.save(state, dict(base, kind="deposit", amount="900"))
    state["movements"].extend([
        dict(kind="transfer", spending="0"), dict(kind="purchase", suppressed="true"),
    ])
    state["rules"]["다이소"] = "사용자 이름"
    assert build(state, MONTH, "거래 내역")["transactions"] == [
        dict(date="2026-01-01", kind="outflow", amount="500", merchant="다이소"),
        dict(date="2026-01-01", kind="inflow", amount="80", merchant="다이소"),
    ]
    assert build(state, MONTH, "가맹점별")["months"] == [
        dict(month=MONTH, merchant_totals={"다이소": "420"})]


def test_recurring_only_repeated_approvals_and_their_refunds(state):
    for at in ("2025-10-01T00:00:00Z", "2025-11-01T00:00:00Z", AT):
        item = purchase(state, at, merchant="넷플릭스", category="구독")
    finance_ledger.save(state["transactions"], dict(
        kind="cancel", original_id=item["id"], amount="100", occurred_at="2026-01-03T00:00:00Z"))
    purchase(state)
    purchase(state)
    purchase(state, "2025-12-01T12:00:00Z", amount="3000")
    assert build(state, MONTH, "반복 결제") == dict(
        intent="recurring", months=[dict(month=m) for m in (MONTH, "2025-12", "2025-11")],
        transactions=[
            dict(date="2026-01-03", kind="inflow", amount="100", merchant="넷플릭스", category="구독"),
            dict(date="2026-01-01", kind="outflow", amount="4000", merchant="넷플릭스", category="구독"),
            dict(date="2025-11-01", kind="outflow", amount="4000", merchant="넷플릭스", category="구독"),
        ], truncated=False)


def test_case_insensitive_known_merchant_only(state):
    purchase(state, merchant="NETFLIX")
    purchase(state, merchant="Netflix 담당자")
    purchase(state)
    assert mentions_merchant("NeTflix 얼마야?")
    assert not mentions_merchant("가상 상점")
    assert build(state, MONTH, "NeTflix 얼마야?")["months"] == [
        dict(month=MONTH, merchant_totals={"넷플릭스": "4000"})]


def test_bank_details_exclude_linked_and_direct_internal_transfers_and_duplicates(state):
    state["accounts"].append(dict(state["accounts"][0], id="second"))
    base = dict(account_id="demo-bank", occurred_at=AT, merchant="상대 이름")
    finance_journal.save(state, dict(base, kind="deposit", amount="500"))
    finance_journal.save(state, dict(base, kind="withdraw", amount="150"))
    finance_journal.save(state, dict(base, kind="transfer", amount="10", peer_id="second"))
    outgoing = finance_journal.save(state, dict(base, kind="withdraw", amount="20"))
    incoming = finance_journal.save(state, dict(base, kind="deposit", amount="20", account_id="second"))
    finance_matching.link(state, outgoing["id"], incoming["id"])
    state["movements"].append(dict(kind="deposit", suppressed="true"))
    purchase(state)
    expected = [
        dict(date="2026-01-01", kind="inflow", amount="500"),
        dict(date="2026-01-01", kind="outflow", amount="150"),
    ]
    assert build(state, MONTH, "입출금 거래내역") == dict(
        intent="cashflow", months=[dict(month=MONTH)], transactions=expected, truncated=False)
    assert build(state, MONTH, "출금 내역")["transactions"] == expected[1:]


def test_empty_limits_and_invalid_ranges(state):
    assert build(state, MONTH, "가맹점별 지출") == dict(
        intent="merchants", months=[dict(month=MONTH, merchant_totals={})],
        transactions=[], truncated=False)
    for _ in range(61):
        purchase(state)
    payload = build(state, MONTH, "거래 내역")
    assert payload["truncated"] and len(payload["transactions"]) == 60
    assert build(state, MONTH, "지출")["months"] == [dict(month=MONTH, spending="244000")]
    with pytest.raises(ValueError):
        build(state, MONTH, "4개월 지출 비교")
    with pytest.raises(ValueError):
        build(state, MONTH + " 원문", "지출")
