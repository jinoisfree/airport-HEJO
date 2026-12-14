"""페이 알림의 결제 수단과 유상 결제액, 포인트 변동을 분리한다."""

import re
import unicodedata

from . import finance_parser


_PAY = re.compile(r"네이버페이|카카오페이|NPay|KakaoPay", re.I)
_VALUE = re.compile(r"(?<![\d.,-])([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)\s*(원|포인트|P)", re.I)
_ACTION = re.compile(r"(?:결제|승인)?\s*(?:취소|환불)|결제\s*승인|결제|승인|충전|적립|소멸|사용")
_REVIEW = "결제 수단과 금액을 확인해 주세요."


def is_pay(source: str) -> bool:
    return bool(_PAY.fullmatch("".join(source.split())))


def parse(body: dict[str, str]) -> dict[str, str]:
    finance_parser.validate_sensitive(body)
    if not body.get("text", "").strip() or body.keys() - {"text", "event_id", "source", "occurred_at"}:
        raise ValueError("알림 형식")
    text = unicodedata.normalize("NFKC", body["text"])
    if re.search(r"광고|이벤트|예정|예상|실패|보류|대기|거절|요청|예약|한도|계좌|송금|이체|"
                 r"입금|출금|할부|가능|불가|미승인|전화|연락처|주문번호|님|합계|총액|총결제|실명|비밀",
                 re.sub(r"[\W_]", "", text)):
        return {"reason": _REVIEW}
    text = re.split(r"잔\s*[액고]|잔여|누적", text, maxsplit=1)[0]
    text = _PAY.sub(" ", text).replace("결제수단", " ")
    wallet = "머니" in text
    issuers = list(finance_parser._ISSUER.finditer(text))
    if len(issuers) > 1 or wallet and issuers:
        return {"reason": _REVIEW}
    fields = {"currency": "KRW"}
    if issuers:
        issuer = issuers[0]
        card = finance_parser._notification(issuer[0], "").get("card")
        if not card:
            return {"reason": _REVIEW}
        fields["card"] = card
        suffix = finance_parser._SUFFIX.match(text, issuer.end())
        text = text[:issuer.start()] + " " + text[(suffix or issuer).end():]
    if "카드" in text:
        return {"reason": _REVIEW}

    # 포인트만 사용한 거래와 결제액에 별도 포인트 사용액이 붙은 거래를 구분한다.
    values = list(_VALUE.finditer(text))
    if not 1 <= len(values) <= 2:
        return {"reason": _REVIEW}
    amounts = {}
    for value in values:
        amount = value[1].replace(",", "").lstrip("0")
        unit = "won" if value[2] == "원" else "points"
        if not amount or len(amount) > 18 or unit in amounts:
            return {"reason": _REVIEW}
        amounts[unit] = amount
    actions = [a.strip() for a in _ACTION.findall(text)]
    if len(values) == 2 and "사용" in actions:
        actions.remove("사용")
    if len(actions) != 1:
        return {"reason": _REVIEW}
    action = actions[0]
    if not wallet and not issuers and ("포인트" in text or "points" in amounts):
        kind = {"적립": "earn", "사용": "redeem", "소멸": "expire", "결제": "redeem"}.get(action)
        if not kind or len(values) != 1:
            return {"reason": _REVIEW}
        fields.update(kind=kind, funding="points", amount=next(iter(amounts.values())))
    else:
        if ("won" not in amounts or action in {"적립", "소멸"}
                or "포인트" in text and "points" not in amounts):
            return {"reason": _REVIEW}
        if action == "충전":
            if issuers or len(values) != 1:
                return {"reason": _REVIEW}
            kind = "topup"
        elif wallet or issuers:
            kind = "refund" if re.search("취소|환불", action) else "purchase"
        else:
            return {"reason": _REVIEW}
        fields.update(kind=kind, funding="card" if issuers else "wallet", amount=amounts["won"])
        if "points" in amounts:
            fields["points_amount"] = amounts["points"]

    rest = _ACTION.sub("\n", _VALUE.sub("\n", text))
    rest = re.sub(r"페이머니|머니|포인트|완료|일시불|가맹점|이용처|금액", "\n", rest)
    names = [part.strip(" []():+\t") for part in rest.splitlines()]
    names = [name for name in names if name]
    if names:
        if (fields["kind"] not in {"purchase", "refund", "redeem"} or len(names) != 1
                or not re.fullmatch(r"[가-힣A-Za-z][가-힣A-Za-z&'-]{0,39}", names[0])):
            return {"reason": _REVIEW}
        fields["merchant"] = names[0]
    return fields
