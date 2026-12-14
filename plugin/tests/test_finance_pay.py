import pytest

from hejo_app import finance_pay


def test_pay_source_requires_a_provider_name():
    assert finance_pay.is_pay("네이버 페이")
    assert finance_pay.is_pay("카카오페이")
    assert not finance_pay.is_pay("카카오뱅크")
    assert not finance_pay.is_pay("네이버페이 광고")


@pytest.mark.parametrize("text,kind,funding,amount", [
    ("카카오페이머니 충전 10,000원 잔액 21,000원", "topup", "wallet", "10000"),
    ("[네이버페이] 머니 900원 결제 완료", "purchase", "wallet", "900"),
    ("카카오페이머니 결제 취소 1,200원", "refund", "wallet", "1200"),
    ("네이버페이 포인트 450원 적립", "earn", "points", "450"),
    ("네이버페이 500P 사용", "redeem", "points", "500"),
    ("카카오페이포인트 소멸 10포인트", "expire", "points", "10"),
])
def test_pay_events(text, kind, funding, amount):
    assert finance_pay.parse({"text": text}) == {
        "kind": kind, "currency": "KRW", "funding": funding, "amount": amount,
    }


def test_card_payment_keeps_only_paid_amount_and_separate_points():
    fields = finance_pay.parse({"text": "네이버페이 국민카드(1234) 결제 8,400원 가맹점: 서점\n포인트 400P 사용"})
    assert fields == {"kind": "purchase", "amount": "8400", "points_amount": "400",
                      "currency": "KRW", "funding": "card", "card": "KB국민카드", "merchant": "서점"}


@pytest.mark.parametrize("text", [
    "네이버페이 결제 500원", "머니 결제 잔액 500원", "머니 500원 결제 실패",
    "머니 결제 500원 400원", "신한카드 머니 결제 500원", "포인트 500P 소멸 예정",
    "머니 결제 500원 주문번호 1234", "머니 결제 3,50원", "머니 결제 0원",
    "머니 결제 500원 포인트 300P 적립", "머니 결제 500원 미확인 문구",
])
def test_ambiguous_messages_are_never_posted_or_echoed(text):
    result = finance_pay.parse({"text": text})
    assert result.keys() == {"reason"} and result["reason"] and text not in result["reason"]


def test_sensitive_text_after_balance_is_rejected_before_extraction():
    with pytest.raises(ValueError):
        finance_pay.parse({"text": "머니 충전 500원 잔액 1,000원 인 증 번 호"})
