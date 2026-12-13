"""가상 알림과 구조화 거래의 필드 추출 및 검토·거부 경계."""

import pytest

from hejo_app.finance_parser import parse


def test_contract_example():
    assert parse({"event_id": "demo-1", "source": "현대카드", "occurred_at": "2026-01-01T03:00:00Z",
                  "text": "현대카드 승인 8,400원 일시불 구름별문구"}) == {
        "kind": "approve", "merchant": "구름별문구", "amount": "8400", "currency": "KRW",
        "card": "현대카드", "installments": "1",
    }


@pytest.mark.parametrize("issuer", ["KB국민카드", "국민카드", "KB Pay", "kbpay", "KB국민체크카드(12**)"])
def test_kb_aliases(issuer):
    fields = parse({"text": f"[{issuer}] 승인 8,400원 일시불 구름별문구", "source": "KB국민카드"})
    assert fields == {"kind": "approve", "merchant": "구름별문구", "amount": "8400",
                      "currency": "KRW", "card": "KB국민카드", "installments": "1"}


@pytest.mark.parametrize("issuer", ["신한카드", "삼성카드", "하나카드", "우리카드", "롯데카드", "BC카드", "NH농협카드"])
def test_distinct_card_issuers(issuer):
    assert parse({"text": f"{issuer} 승인취소 8400원 3개월 할부 구름별문구"}) == {
        "kind": "cancel", "merchant": "구름별문구", "amount": "8400", "currency": "KRW",
        "card": issuer, "installments": "3",
    }


@pytest.mark.parametrize("label", ["잔액", "잔고", "잔 고"])
def test_source_only_and_balance(label):
    assert parse({"source": "KB Pay", "text": f"승인 8400원 구름별문구 {label} 9000원"}) == {
        "kind": "approve", "merchant": "구름별문구", "amount": "8400", "currency": "KRW", "card": "KB국민카드",
    }


@pytest.mark.parametrize("text", ["삼성카드 승인 8400원 구름별문구", "승인 8400원 계좌 가상",
                                  "승인 8400원 가상 000-0000-0000", "승인 잔액 8400원 구름별문구"])
def test_conflicting_issuer_or_private_details_require_review(text):
    fields = parse({"source": "KB국민카드", "text": text})
    assert fields["reason"] and "merchant" not in fields


def test_installments_total_only():
    text = ("[Web발신]\n현대카드(12**)\n가*나님 90,000원 무이자 03개월 할부 승인\n"
            "01/02 12:30 별빛 상점\n누적 200,000원")
    assert parse({"text": text}) == {
        "kind": "approve", "merchant": "별빛 상점", "amount": "90000", "currency": "KRW",
        "card": "현대카드(12**)", "installments": "3",
    }


def test_amount_immediately_after_issuer_is_not_card_suffix():
    assert parse({"text": "현대카드 8400원 승인 구름별문구"}) == {
        "kind": "approve", "merchant": "구름별문구", "amount": "8400", "currency": "KRW", "card": "현대카드",
    }


@pytest.mark.parametrize("label", ["취소", "승인취소", "부분 취소", "승인 부분취소"])
def test_cancel_amount_is_positive(label):
    assert parse({"text": f"구름별문구 2,000원 {label}", "source": "현대카드"}) == {
        "kind": "cancel", "merchant": "구름별문구", "amount": "2000", "currency": "KRW", "card": "현대카드",
    }


@pytest.mark.parametrize(("payment", "currency", "minor"), [
    ("USD 10.05", "USD", "1005"), ("0.1달러", "USD", "10"), ("1,234.50 EUR", "EUR", "123450"),
    ("JPY1,750", "JPY", "1750"), ("GBP 29", "GBP", "2900"), ("CNY 0.01", "CNY", "1"),
])
def test_foreign_payment(payment, currency, minor):
    assert parse({"text": f"해외승인 {payment} Cloud Store"}) == {
        "kind": "approve", "amount": minor, "currency": currency, "merchant": "Cloud Store",
    }


def test_structured_minor_units_and_whitelist():
    fields = {"kind": "cancel", "merchant": "별빛상점", "amount": "150", "currency": "USD",
              "original_id": "demo", "card": "별카드", "installments": "3"}
    assert parse({**fields, "source": "가상", "event_id": "demo-2"}) == fields
    linked = {"kind": "cancel", "amount": "100", "original_id": "demo"}
    assert parse(linked) == linked


@pytest.mark.parametrize("text", [
    "승인 8,400원", "현대카드 승인 구름별문구 누적 80,000원", "승인 2,000원 3,000원 가상매장",
    "구름별문구 8400원", "승인 거절 8400원 구름별문구", "승인 12,34원 구름별문구",
    "승인 USD 1.234 가상매장", "승인 JPY 0.99 가상매장", "승인 0원 가상매장",
    "승인 1,000원\n가상매장\n추가 문구", "원문만 있는 알림",
    "미승인 2,000원 가상매장", "승인 -2,000원 가상매장", "승인 1,000원 0개월 가상매장",
])
def test_ambiguous_is_not_a_transaction(text):
    fields = parse({"text": text})
    assert fields["reason"] and text not in fields.values()
    assert "80000" not in fields.values()


@pytest.mark.parametrize("body", [
    {"text": "승인 1,000원 가상매장 누적 2,000원\n인증 번호 000000"},
    {"text": "로 그 인 승인 2,000원 가상매장"}, {"text": "ＯＴＰ 000000"},
    {"text": "승인 2,000원 가상매장", "source": "비밀번호 변경"},
    {"merchant": "인증코드 000000"}, {"card": "0000-0000-0000-0000"},
])
def test_sensitive_input_rejected_without_echo(body):
    with pytest.raises(ValueError, match="^민감 알림$"):
        parse(body)


@pytest.mark.parametrize("body", [
    {}, {"text": " "}, {"text": "가상 알림", "amount": "10"}, {"amount": "-500"},
    {"currency": "XXX"}, {"kind": "approve", "original_id": "demo"}, {"installments": "0"},
])
def test_missing_or_conflicting_format(body):
    with pytest.raises(ValueError):
        parse(body)
