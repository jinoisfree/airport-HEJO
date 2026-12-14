"""은행 알림에서 거래액과 기장에 필요한 분류만 추출한다."""

import re
import unicodedata

from . import finance_parser


_BANK_APPS = {"kb스타뱅킹", "스타뱅킹", "카카오뱅크", "토스뱅크", "케이뱅크", "토스"}
_BANK_PREFIX = re.compile(
    r"^\s*\[?([A-Za-z가-힣]{1,12}은행|토스뱅크|카카오뱅크|케이뱅크)\]?\s+"
    r"(?=(?:급여\s*)?(?:입금|출금|이체|자동이체|[₩0-9]))"
)
_DIRECTION = re.compile(r"입금|출금|이체")
_EXCLUDE = re.compile(
    r"광고|이벤트|혜택|계좌번호|거절|실패|취소|예정|예약|요청|보류|불가|대기|차단|한도|"
    r"입출금|대출금|미입금|미출금|미이체|(?:입금|출금|이체)(?:가능|수수료|시|하면)"
)


def is_bank(source: str) -> bool:
    name = "".join(source.split()).lower()
    return name.endswith("은행") or name in _BANK_APPS


def metadata(body: dict[str, str], parsed: dict[str, str]) -> dict[str, str]:
    """파싱이 끝난 거래의 출처와 실제 은행을 구분한다."""
    text = unicodedata.normalize("NFKC", body["text"])
    source = body["source"].strip()
    toss = "".join(source.split()) == "토스"
    if toss:
        prefix = _BANK_PREFIX.match(text)
        bank = prefix[1] if prefix else ""
    elif "".join(source.split()).lower() in {"kb스타뱅킹", "스타뱅킹"}:
        bank = "KB국민은행"
    else:
        bank = source
    direction = {"입금": "deposit", "출금": "withdraw"}.get(parsed["reason"].split()[0], "")
    income = ""
    if direction == "deposit":
        income = "salary" if re.search(r"(?<!\w)급여\s*입금", text) else "unclassified"
    return {
        "bank": bank, "direction": direction, "income_kind": income,
        "indirect": "true" if toss and bank != "토스뱅크" else "false",
    }


def parse(body: dict[str, str]) -> dict[str, str]:
    if "text" not in body or body.keys() - {"text", "event_id", "source", "occurred_at"}:
        raise ValueError("알림 형식")
    finance_parser.validate_sensitive(body)
    text = unicodedata.normalize("NFKC", body["text"])
    directions = list(_DIRECTION.finditer(text))
    if len(directions) != 1 or _EXCLUDE.search(re.sub(r"[\W_]", "", text)):
        raise ValueError("은행 거래 불명확")

    # 잔액 앞에서만 찾고, 방향과 바로 연결된 단일 금액만 거래액으로 인정한다.
    trade = re.split(r"잔\s*액|잔\s*고|누적|합계", text, maxsplit=1)[0]
    payments = list(finance_parser._MONEY.finditer(trade))
    if len(payments) != 1:
        raise ValueError("은행 거래 금액 불명확")
    direction, payment = directions[0], payments[0]
    if direction.end() <= payment.start():
        linked = re.fullmatch(r"\s*(?:금액|액|완료)?\s*[:\]]?\s*", trade[direction.end():payment.start()])
    else:
        linked = re.fullmatch(r"\s*[이가을를]?\s*", text[payment.end():direction.start()])
    fields = finance_parser._amount(payment)
    if not linked or fields.get("currency") != "KRW":
        raise ValueError("은행 거래 금액 불명확")
    # 출금 알림에 카드사와 대금 납부라는 용도가 모두 명시된 경우만 연결 단서로 쓴다.
    issuers = list(finance_parser._ISSUER.finditer(trade))
    if (direction[0] == "출금" and len(issuers) == 1
            and re.match(r"\s*(?:결제\s*)?대금", trade[issuers[0].end():])):
        issuer = finance_parser._notification(issuers[0][0], "").get("card")
        if issuer:
            fields["card"] = issuer
    return {**fields, "reason": f"{direction[0]} · 자동 합산 제외"}
