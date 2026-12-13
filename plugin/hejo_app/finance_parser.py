"""휴대폰 거래 알림에서 계약 17절의 거래 필드만 추린다."""

import re
import unicodedata


_FIELDS = {"kind", "merchant", "amount", "currency", "card", "installments", "original_id"}
_SENSITIVE = re.compile(
    r"인증|로그인|비밀번호|보안코드|일회용|본인확인|카드번호|비번|"
    r"otp|password|passcode|login|signin|verification|securitycode|cvc|cvv",
    re.I,
)
MINOR_DIGITS = {"KRW": 0, "JPY": 0, "USD": 2, "EUR": 2, "GBP": 2, "CNY": 2}
_CODES = "|".join(MINOR_DIGITS)
_NUMBER = r"(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?"
_MONEY = re.compile(
    rf"(?<![A-Za-z])({_CODES}|₩)\s*({_NUMBER})(?![\d.,])"
    rf"|(?<![\d.,])({_NUMBER})\s*({_CODES}|원|엔|달러|유로)(?![A-Za-z])",
    re.I,
)
_KIND = re.compile(r"(?:승인\s*)?(?:부분\s*)?취소|승인")
_INSTALLMENT = re.compile(r"(?:무이자\s*)?([0-9]+)\s*개월(?:\s*할부)?|일시불")
_ISSUER = re.compile(r"현대\s*카드(?:\s*(?:\([0-9*]{4}\)|[0-9*]{4}(?![\d.,]|\s*원)))?")
_LABELS = re.compile(
    r"\[Web발신\]|국내|해외|체크카드|신용카드|[가-힣*]{1,6}님|"
    r"(?:[0-9]{4}[-./])?[0-9]{1,2}[-./][0-9]{1,2}\s+[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?|"
    r"(?:가맹점|이용처|결제금액)\s*[:：]?",
    re.I,
)


def _amount(match: re.Match[str]) -> dict[str, str]:
    unit = (match[1] or match[4]).upper()
    currency = {"원": "KRW", "₩": "KRW", "엔": "JPY", "달러": "USD", "유로": "EUR"}.get(unit, unit)
    whole, _, fraction = (match[2] or match[3]).replace(",", "").partition(".")
    scale = MINOR_DIGITS[currency]
    if len(fraction) > scale:
        return {}
    minor = (whole + fraction.ljust(scale, "0")).lstrip("0")
    return {"amount": minor, "currency": currency} if minor else {}


def _notification(text: str, source: str) -> dict[str, str]:
    fields = {}
    # 누적액·잔액을 거래액 후보로 사용하지 않는다.
    text = re.split(r"누적|잔액|이용가능|잔여한도|합계", text, maxsplit=1)[0]
    issuer = _ISSUER.search(text) or _ISSUER.search(source)
    if issuer:
        fields["card"] = re.sub(r"\s", "", issuer[0])
    if re.search(r"거절|실패|예정|요청|보류|불가|대기|차단|미승인|한도초과", text):
        return fields
    kinds = _KIND.findall(text)
    if len(kinds) == 1:
        fields["kind"] = "cancel" if "취소" in kinds[0] else "approve"
    payments = list(_MONEY.finditer(text))
    if len(payments) != 1:
        return fields
    if fields.get("kind") == "approve" and text[:payments[0].start()].rstrip().endswith("-"):
        return fields
    fields.update(_amount(payments[0]))
    terms = _INSTALLMENT.findall(text)
    if len(terms) > 1:
        return fields
    if terms:
        fields["installments"] = (terms[0] or "1").lstrip("0")

    # 금액 앞이나 뒤 한 구간에만 가맹점이 있어야 한다. 부가 문구는 저장하지 않는다.
    if "kind" in fields and "amount" in fields:
        remainder = text
        for pattern in (_ISSUER, _LABELS, _KIND, _MONEY, _INSTALLMENT):
            remainder = pattern.sub("\n", remainder)
        parts = [part.strip(" \t[]:") for part in remainder.splitlines()]
        names = [part for part in parts if part]
        if len(names) == 1 and len(names[0]) <= 60 and re.search("[가-힣a-zA-Z]", names[0]):
            if re.fullmatch(r"[\w&().'-]+(?: +[\w&().'-]+){0,4}", names[0]):
                fields["merchant"] = names[0]
    return fields


def parse(body: dict[str, str]) -> dict[str, str]:
    """민감 알림은 거부하고, 거래로 확정하기 어려우면 검토 사유를 반환한다."""
    for key, value in body.items():
        normalized = unicodedata.normalize("NFKC", value)
        if _SENSITIVE.search(re.sub(r"[\W_]", "", normalized)):
            raise ValueError("민감 알림")
        if key in {"text", "source", "merchant", "card"} and re.search(r"(?:\d[ -]?){13}", normalized):
            raise ValueError("민감 알림")

    if "text" in body:
        if not body["text"].strip() or _FIELDS.intersection(body):
            raise ValueError("알림 형식")
        fields = _notification(unicodedata.normalize("NFKC", body["text"]), body.get("source", ""))
    else:
        fields = {k: v.strip() for k, v in body.items() if k in _FIELDS and v.strip()}
        if not fields:
            raise ValueError("거래 필드 누락")
        if ("kind" in fields and fields["kind"] not in {"approve", "cancel"}
                or "currency" in fields and fields["currency"] not in MINOR_DIGITS
                or "original_id" in fields and fields.get("kind") != "cancel"):
            raise ValueError("거래 형식")
        for key in ("amount", "installments"):
            if key in fields and not re.fullmatch(r"0*[1-9][0-9]*", fields[key]):
                raise ValueError("거래 수치")
    if (not fields.get("kind") or not fields.get("amount") or fields.get("installments") == ""
            or not fields.get("original_id") and not (fields.get("merchant") and fields.get("currency"))):
        fields["reason"] = "거래 정보를 확인해 주세요."
    return fields
