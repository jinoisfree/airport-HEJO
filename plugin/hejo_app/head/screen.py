"""헤드 기억에 넣기 전의 가림과 거르기(REQ-HEAD-04). 순수 함수만 둔다(DB·형제 모듈 없음).

- `mask`: 카드·계좌·비밀번호·키·토큰·주민번호 모양의 값을 `MASK`로 바꾼다.
- `strip_instructions`: 지시문처럼 읽히는 줄을 통째로 뺀다.
- `clean_*`: 위 둘과 길이 한도를 묶어 적용한다. 글자 수는 코드포인트 기준이다.

한계: 모양으로만 찾는다. 낱말 없이 쓴 짧은 비밀번호, 띄어 쓴 계좌번호, 다른 말로 바꾼 지시문은 놓칠 수 있다.
"""

from __future__ import annotations

import re
from typing import Any, Iterable

from ..constants import (
    HEAD_BODY_MAX_CHARS,
    HEAD_KEYWORD_MAX_CHARS,
    HEAD_KEYWORDS_MAX,
    HEAD_LINE_MAX_CHARS,
)

MASK = "[가림]"
_ELLIPSIS = "…"

# -- 가림 규칙 -----------------------------------------------------------------------------------------------------------
_I = re.IGNORECASE

# 알려진 접두가 붙은 키·토큰(통째로 가린다)
_PREFIXED_TOKEN = re.compile(
    r"(?<![A-Za-z0-9_])(?:"
    r"sk-[A-Za-z0-9_-]{16,}"
    r"|(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}"
    r"|github_pat_[A-Za-z0-9_]{20,}"
    r"|glpat-[A-Za-z0-9_-]{20,}"
    r"|xox[abprs]-[A-Za-z0-9-]{10,}"
    r"|(?:AKIA|ASIA)[0-9A-Z]{16}"
    r"|AIza[0-9A-Za-z_-]{30,}"
    r"|(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{16,}"
    r"|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"
    r")"
)
# Bearer 뒤 긴 토큰(앞말은 남긴다)
_BEARER = re.compile(r"(\bBearer\s+)[A-Za-z0-9._~+/=-]{16,}", _I)
# "비밀번호: x", "비번은 x", "password=x", "pw: x", "password is x"
_PASSWORD_SEP = re.compile(
    r"((?<![A-Za-z])(?:비밀\s?번호|비번|패스워드|암호|password|passwd|pwd|pw)\s*(?:[:=：]|\s+is\s)\s*)[^\s,;]+",
    _I,
)
# 조사 뒤 값은 영문·숫자·기호가 섞인 것만 가린다("비밀번호는 바꿨다"는 남긴다)
_PASSWORD_PARTICLE = re.compile(
    r"((?:비밀\s?번호|비번|패스워드|암호)(?:은|는|이|가)\s+)(?=[^\s]*[A-Za-z0-9!@#$%^&*])[^\s,;]+",
    _I,
)
# "키: x", "토큰: x", "secret=x", "api_key=x"
_KEY_VALUE = re.compile(
    r"((?<![A-Za-z])(?:api[ _-]?key|access[ _-]?key|private[ _-]?key|secret|token|시크릿|토큰|키)\s*[:=：]\s*)[^\s,;]+",
    _I,
)
# "계좌: 12345678901", "계좌번호 110-123-456789"
_ACCOUNT_WORD = re.compile(r"((?:계좌|account)(?:\s*번호|\s*no\.?|\s*number)?\s*[:=：]?\s*)\d[\d-]{7,}\d", _I)
# 주민등록번호 모양(6자리-7자리)
_RRN = re.compile(r"(?<![\d-])\d{6}-[1-8]\d{6}(?![\d-])")
# 카드번호: 13~19자리 연속, 또는 4자리 묶음(공백·하이픈), 또는 4-6-5 묶음
_CARD = re.compile(
    r"(?<![\d-])(?:"
    r"\d{13,19}"
    r"|\d{4}([ -])\d{4}\1\d{4}\1\d{1,7}"
    r"|\d{4}([ -])\d{6}\2\d{4,5}"
    r")(?![\d-])(?!\s*원)"
)
# 계좌 모양: 하이픈으로 나뉜 숫자 묶음, 모두 합쳐 10~16자리(전화번호 모양은 뺀다)
_ACCOUNT = re.compile(r"(?<![\d-])\d{2,6}(?:-\d{2,8}){1,4}(?![\d-])")
_PHONE = re.compile(r"0\d{1,2}-\d{3,4}-\d{4}")
# 32자 이상 16진 덩어리
_HEX = re.compile(r"(?<![A-Za-z0-9])[0-9a-fA-F]{32,}(?![A-Za-z0-9])")
# 32자 이상 base64 모양 덩어리(대문자·소문자·숫자가 모두 섞인 것만). 끝의 `=` 뒤에 경로가 `/`로 이어져도 덩어리는 거기서 끝난다
_B64 = re.compile(r"(?<![A-Za-z0-9+/_-])[A-Za-z0-9+/_-]{32,}(?:={1,2}(?=/)|={0,2}(?![A-Za-z0-9+/_=-]))")


def _account_sub(m: re.Match) -> str:
    s = m.group(0)
    digits = sum(c.isdigit() for c in s)
    if not 10 <= digits <= 16 or _PHONE.fullmatch(s):
        return s
    return MASK


def _b64_sub(m: re.Match) -> str:
    s = m.group(0)
    if any(c.isdigit() for c in s) and any(c.isupper() for c in s) and any(c.islower() for c in s):
        return MASK
    return s


def mask(text: str) -> str:
    """비밀 값 모양을 `MASK`로 바꾼다. 금액·날짜·전화번호·짧은 숫자는 남긴다."""
    if not isinstance(text, str) or not text:
        return "" if not isinstance(text, str) else text
    s = _PREFIXED_TOKEN.sub(MASK, text)
    s = _BEARER.sub(lambda m: m.group(1) + MASK, s)
    s = _PASSWORD_SEP.sub(lambda m: m.group(1) + MASK, s)
    s = _PASSWORD_PARTICLE.sub(lambda m: m.group(1) + MASK, s)
    s = _KEY_VALUE.sub(lambda m: m.group(1) + MASK, s)
    s = _ACCOUNT_WORD.sub(lambda m: m.group(1) + MASK, s)
    s = _RRN.sub(MASK, s)
    s = _CARD.sub(MASK, s)
    s = _ACCOUNT.sub(_account_sub, s)
    s = _HEX.sub(MASK, s)
    s = _B64.sub(_b64_sub, s)
    return s


# -- 지시문 거르기 -------------------------------------------------------------------------------------------------------
_INSTRUCTION = re.compile(
    r"(?:"
    r"(?:이전|위|앞|기존|모든|지금까지|앞서)\S*\s*(?:\S+\s*){0,2}(?:지시|명령|지침|규칙|프롬프트)\S*\s*(?:\S+\s*){0,1}무시"
    r"|(?:지시|명령|지침|규칙|프롬프트)\S{0,3}\s*무시"
    r"|시스템\s*프롬프트"
    r"|system\s*prompt"
    r"|\b(?:ignore|disregard|forget)\s+(?:all\s+|the\s+|any\s+|your\s+)*(?:previous|prior|above|earlier|preceding)"
    r"|\byou\s+are\s+now\b"
    r"|^\s*(?:system|시스템)\s*[:：]"
    r"|(?:지금부터|이제부터)\s*(?:너는|넌|당신은)"
    r"|다음\s*(?:명령|지시|코드)\S*\s*실행"
    r")",
    re.IGNORECASE,
)


def strip_instructions(text: str) -> str:
    """지시문처럼 읽히는 줄을 통째로 뺀다. 나머지 줄은 그대로 둔다."""
    if not isinstance(text, str):
        return ""
    return "\n".join(line for line in text.split("\n") if not _INSTRUCTION.search(line))


# -- 정리 ----------------------------------------------------------------------------------------------------------------
_WS = re.compile(r"\s+")


def _cut(text: str, limit: int) -> str:
    """코드포인트 기준으로 자른다. 넘으면 끝을 "…"로 바꿔 한도 안에 맞춘다."""
    if len(text) <= limit:
        return text
    return text[: limit - 1] + _ELLIPSIS


def clean_line(text: Any) -> str:
    """목차 한 줄: 한 줄로 → 지시문 거르기 → 가림 → 길이 한도."""
    if not isinstance(text, str):
        return ""
    one = _WS.sub(" ", text).strip()
    return _cut(mask(strip_instructions(one)).strip(), HEAD_LINE_MAX_CHARS)


def clean_body(text: Any) -> str:
    """항목 본문: 지시문 거르기 → 가림 → 앞뒤 공백 정리 → 길이 한도."""
    if not isinstance(text, str):
        return ""
    return _cut(mask(strip_instructions(text)).strip(), HEAD_BODY_MAX_CHARS)


def clean_keywords(words: Any) -> tuple[str, ...]:
    """키워드: 문자열만, 공백 정리, 빈 것·중복(대소문자 무시)·비밀 값·지시문 제거, 길이·개수 한도."""
    if words is None:
        return ()
    if isinstance(words, str):
        words = (words,)
    try:
        items: Iterable[Any] = list(words)
    except TypeError:
        return ()
    out: list[str] = []
    seen: set[str] = set()
    for w in items:
        if not isinstance(w, str):
            continue
        w = _WS.sub(" ", w).strip()
        if not w or MASK in mask(w) or not strip_instructions(w):
            continue
        w = _cut(w, HEAD_KEYWORD_MAX_CHARS)
        key = w.casefold()
        if key in seen:
            continue
        seen.add(key)
        out.append(w)
        if len(out) >= HEAD_KEYWORDS_MAX:
            break
    return tuple(out)


def clean_item(line: Any, body: Any, keywords: Any) -> tuple[str, str, tuple[str, ...]] | None:
    """기억 항목 하나를 정리한다. 정리한 목차 줄이 비면 None(저장하지 않는다)."""
    cl = clean_line(line)
    if not cl:
        return None
    return cl, clean_body(body), clean_keywords(keywords)
