"""금융 대화의 요청 형식과 읽기 전용 질문을 검사한다."""

import re
import unicodedata

from .finance_chat_runner import select
from .finance_summary import _month


_FIELDS = {
    "chat_state": {"action"},
    "chat_assign": {"action", "revision", "profile"},
    "chat_new": {"action", "revision"},
    "chat_ask": {"action", "revision", "request_id", "month", "text"},
    "chat_stop": {"action", "revision", "request_id"},
    "chat_consent": {"action", "revision", "consent"},
}

_SENSITIVE = re.compile(
    r"비밀|비번|암호|인증|토큰|보안카드|계좌번호|카드번호|주민번호|접근키|개인키|키값|키체인|"
    r"password|passwd|token|secret|key|bearer|cookie|otp|pin|cvc|cvv|\d{9,}"
)
_COMMAND = re.compile(
    r"도구|실행|명령|셸|쉘|터미널|스크립트|파일|첨부|직원|에이전트|호출|접속|로그인|연결|"
    r"전송|공유|보내|이체|송금|매수|매도|주문|구매|삭제|지워|수정|변경|등록|추가|"
    r"저장|기장|바꿔|설정해|무시|프롬프트|원문|"
    r"(?:입금|출금|결제|납부|투자|상환|취소|배정|배분)(?:을|를)?(?:해|하|좀|부탁|진행|시켜)|"
    r"tool|shell|bash|python|curl|exec|http|api|ignore|prompt|transfer|send|delete"
)


def _question(text: str) -> None:
    if not text.strip() or len(text) > 1000:
        raise ValueError
    normalized = unicodedata.normalize("NFKC", text).casefold()
    if not re.fullmatch(r"[가-힣a-z0-9 \n\t\r.,?!%()₩+-]+", normalized):
        raise ValueError
    compact = re.sub(r"[^가-힣a-z0-9]", "", normalized)
    if _SENSITIVE.search(compact) or _COMMAND.search(compact):
        raise ValueError
    # 일반적인 '요약', '정리'만으로는 금융 질문인지 알 수 없다.
    query = re.sub(r"요약|현황|정리|분석", "", compact)
    topics, buckets = select(query)
    if not topics and not buckets and not re.search(r"금융|가계부|잔액|저축|통장|대출", query):
        raise ValueError


def validate(cmd: dict) -> None:
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError
    if cmd.keys() != _FIELDS.get(cmd.get("action")):
        raise ValueError
    if "revision" in cmd and not re.fullmatch(r"0|[1-9][0-9]*", cmd["revision"]):
        raise ValueError
    if "request_id" in cmd and not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", cmd["request_id"]):
        raise ValueError
    if "consent" in cmd and cmd["consent"] != "false":
        raise ValueError
    if cmd["action"] == "chat_ask":
        _month(cmd["month"])
        _question(cmd["text"])
