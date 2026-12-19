"""일반 허락 제한과 주문 제출 직전의 독립된 검증."""

import hashlib
import re
import unicodedata
from dataclasses import dataclass

from ..vault_types import _https_origin, signing_data_v2


# 공개 승인 프레임에서 일부 필드가 빠질 수 있다. browser_vault만 남아도
# 카드 입력을 배제할 수 없으므로 일반 허락과 주제 허용을 모두 막는다.
_PAYMENT_ID = re.compile(r"browser[_ -]vault|vault[_ -]payment|payment(?:[._-](?:use|fill|execute))?")
_PAYMENT_HINT = re.compile(
    r"\bfill\s+(?:a\s+)?(?:payment|credit|debit)\s+card\b"
    r"|\benter\s+your\s+saved\s+card\s+details\s+into\s+this\s+checkout\s+page\b"
    r"|\b(?:approve|confirm|execute|make|submit)\s+(?:a\s+|the\s+)?payment\b"
    r"|결제\s*(?:수단|정보|승인|진행|실행|확인)|카드\s*입력",
)


def requires_payment_confirmation(payload: dict) -> bool:
    """차단 전용 신호다. 일치 여부는 거래 원본이나 실행 권한을 증명하지 않는다."""
    for field in ("surface", "tool_name", "command", "description", "pattern_key", "action"):
        value = payload.get(field)
        if not isinstance(value, str):
            continue
        text = unicodedata.normalize("NFKC", value).strip().casefold()
        if _PAYMENT_ID.fullmatch(text) or _PAYMENT_HINT.search(text):
            return True
    return False


@dataclass(frozen=True, repr=False)
class PaymentTarget:
    """실행기가 관측한 브라우저 대상. URL 원문은 메모리에서만 사용한다."""

    profile: str
    window: str
    tab: str
    document: str
    navigation: int
    url: str
    field: str

    def digest(self, origin: str) -> str:
        if (not _https_origin(origin) or not isinstance(self.url, str)
                or not self.url.startswith(origin + "/") or "\\" in self.url
                or type(self.navigation) is not int or not 0 < self.navigation < 2**53):
            raise ValueError
        digest = hashlib.sha256()
        for part in (self.profile, self.window, self.tab, self.document, str(self.navigation), self.url, self.field):
            if (not isinstance(part, str) or not part.strip() or not part.isprintable()
                    or not unicodedata.is_normalized("NFC", part)):
                raise ValueError
            data = part.encode("utf-8")
            digest.update(len(data).to_bytes(4, "big"))
            digest.update(data)
        return digest.hexdigest()


def matches_execution(item: dict, *, target: PaymentTarget, current: dict, pending_ref: str,
                      source: dict, now: float, devices, signature: str) -> bool:
    """이미 서명 검증·일회 선점한 요청과 독립적으로 재조회한 실행 조건을 대조한다.

    pending_ref는 제공자의 현재 주문 ID와 버전까지 결속해 다시 계산한 값이다.
    호출자는 기기 등록 잠금 안에서 검사하고 제공자에게 동일 조건으로만 제출한다.
    """
    if not isinstance(item, dict) or item.get("action") != "payment.use" or item.get("operation") != "execute":
        return False
    if not isinstance(current, dict) or not isinstance(source, dict) or not isinstance(target, PaymentTarget):
        return False
    try:
        signed = signing_data_v2(item, "approve")
        if (type(current["expires"]) is not int or type(now) not in (int, float)
                or not 0 < now < item["expires"] <= current["expires"] or item["expires"] - now > 60):
            return False
        if (not isinstance(current["order_id"], str) or not current["order_id"].strip()
                or type(current["version"]) is not int or current["version"] <= 0
                or item["pendingRef"] != pending_ref or item["profile"] != target.profile
                or item["targetDigest"] != target.digest(item["origin"])):
            return False
        trade = ("origin", "instrumentRef", "last4", "targetDigest", "payee", "product", "currency", "amountMinor")
        identity = ("head", "profile", "session", "requester", "topicRef", "deliveryRef",
                    "generation", "sourceRef", "manager")
        return (all(item[k] == current[k] for k in trade)
                and type(source["generation"]) is int and all(item[k] == source[k] for k in identity)
                and devices.verify(item["device"], signed, signature))
    except (KeyError, ValueError):
        return False
