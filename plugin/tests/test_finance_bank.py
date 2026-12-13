"""은행 알림에서 검토에 필요한 원화 거래액과 방향만 남긴다."""

import pytest

from hejo_app.finance_bank import is_bank, metadata, parse


@pytest.mark.parametrize("source", [
    "KB국민은행", " 가상 은행 ", "kb 스타뱅킹", "스타뱅킹", "카카오뱅크", "토스뱅크", "케이뱅크", "토스",
])
def test_bank_sources(source):
    assert is_bank(source)


@pytest.mark.parametrize("source", ["KB국민카드", "은행카드", "스타뱅킹알림", ""])
def test_other_sources(source):
    assert not is_bank(source)


@pytest.mark.parametrize("source,text,bank,direction,income,indirect", [
    ("토스", "신한은행 급여 입금 300,000원", "신한은행", "deposit", "salary", "true"),
    ("토스", "토스뱅크 입금 500원", "토스뱅크", "deposit", "unclassified", "false"),
    ("토스", "입금 500원 토스뱅크", "", "deposit", "unclassified", "true"),
    ("토스", "토스뱅크 신한은행 출금 500원", "", "withdraw", "", "true"),
    ("토스", "카카오뱅크 500원이 출금", "카카오뱅크", "withdraw", "", "true"),
    ("신한은행", "급여입금 300,000원", "신한은행", "deposit", "salary", "false"),
    ("신한은행", "비급여 입금 500원", "신한은행", "deposit", "unclassified", "false"),
    ("KB스타뱅킹", "자동이체 500원", "KB국민은행", "", "", "false"),
])
def test_bank_metadata(source, text, bank, direction, income, indirect):
    body = {"source": source, "text": text}
    assert metadata(body, parse(body)) == {
        "bank": bank, "direction": direction, "income_kind": income, "indirect": indirect,
    }


@pytest.mark.parametrize(("text", "direction"), [
    ("[Web발신] KB국민은행\n가상*님 입금 12,300원\n잔액 93,000원", "입금"),
    ("12,300원이 출금되었습니다. 잔액: 900원", "출금"),
    ("자동이체 금액: ₩12300 가상상점", "이체"),
])
def test_review_fields_only(text, direction):
    assert parse({"source": "KB국민은행", "text": text}) == {
        "reason": f"{direction} · 자동 합산 제외", "amount": "12300", "currency": "KRW",
    }


@pytest.mark.parametrize("body", [
    {"amount": "1000", "currency": "KRW"},
    {"text": "입금 1,000원", "kind": "approve"},
    {"text": "출금 1,000원", "merchant": "가상상점"},
])
def test_structured_or_mixed_fields_rejected(body):
    with pytest.raises(ValueError):
        parse({"source": "가상은행", **body})


@pytest.mark.parametrize("text", [
    "입금 1,000원 잔액 2,000원 인 증 번호", "출금 1,000원 ＯＴＰ",
    "이체 1,000원 " + "0" * 13, "(광고) 입금 1,000원", "잔액 1,000원",
    "출금 가능 잔액 1,000원", "출금가능금액 1,000원", "이체한도 1,000원",
    "이체 1,000원 실패", "입금 1,000원 예정", "입금 1,000원 출금 1,000원",
    "출금 1,000원 수수료 500원", "출금 USD 100 잔액 1,000원", "입금 12,34원",
    "계좌번호 000-000 입금 1,000원", "1,000원 입금 시 증정", "1,000원 이체 수수료",
    "입출금 1,000원", "대출금 1,000원", "승인 1,000원", "이체 0원", "출금 1.5원", "",
])
def test_no_unsafe_or_ambiguous_amount(text):
    with pytest.raises(ValueError) as error:
        parse({"source": "가상은행", "text": text})
    assert not text or text not in str(error.value)
