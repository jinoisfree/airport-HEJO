"""Hermes 카드 입력 확인을 일반 허락과 구분하는 차단 신호."""

import re
import unicodedata

from ..approval_text import mcp_request


# 공개 승인 프레임에서 일부 필드가 빠질 수 있다. browser_vault만 남아도
# 카드 입력을 배제할 수 없으므로 일반 허락과 주제 허용을 모두 막는다.
_PAYMENT_ID = re.compile(r"browser[_ -]vault|vault[_ -]payment|payment(?:[._-](?:use|fill|execute))?")
_CARD_FILL = re.compile(r"\bfill\s+(?:a\s+)?(?:payment|credit|debit)\s+card\b")
_PAYMENT_HINT = re.compile(
    _CARD_FILL.pattern
    + r"|\benter\s+your\s+saved\s+card\s+details\s+into\s+this\s+checkout\s+page\b"
    r"|\b(?:approve|confirm|execute|make|submit)\s+(?:a\s+|the\s+)?payment\b"
    r"|결제\s*(?:수단|정보|승인|진행|실행|확인)|카드\s*입력",
)


def requires_payment_confirmation(payload: dict) -> bool:
    """차단 전용 신호다. 일치 여부는 거래 원본이나 실행 권한을 증명하지 않는다."""
    for field in ("surface", "tool_name", "description", "pattern_key", "action"):
        text = _folded(payload.get(field))
        if _PAYMENT_ID.fullmatch(text) or _PAYMENT_HINT.search(text):
            return True
    return mcp_request(payload) is None and _asks_card_fill(_folded(payload.get("command")))


def _asks_card_fill(command: str) -> bool:
    """`command`에는 터미널 명령과 도구 인자의 본문이 섞이므로 Hermes 카드 입력 문구로 시작할 때만 본다.

    출처는 Hermes `tools/browser_vault_tool.py`의 `_confirm_payment_fill`이다. 앞에 붙은 공백과 보이지 않는 글자는 건너뛴다.
    """
    found = _CARD_FILL.search(command)
    return found is not None and not any(c.isprintable() and not c.isspace() for c in command[:found.start()])


def _folded(value: object) -> str:
    return unicodedata.normalize("NFKC", value).strip().casefold() if isinstance(value, str) else ""
