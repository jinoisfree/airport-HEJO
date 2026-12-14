"""금융 대화의 요청 형식과 읽기 전용 질문을 검사한다."""

import re
import unicodedata

from . import finance_ai_context
from .finance_chat_runner import select
from .finance_summary import _month


_QUESTION_FIELDS = {"action", "revision", "request_id", "month", "text"}
_TOPIC_FIELDS = {"action", "revision", "topic_id"}
_OPTIONAL_TOPIC = {"chat_ask", "chat_stop", "chat_preview", "chat_analyze"}
_FIELDS = {
    "chat_state": {"action"},
    "chat_assign": {"action", "revision", "profile"},
    "chat_new": {"action", "revision"},
    "chat_topics": {"action", "revision"},
    "chat_select": _TOPIC_FIELDS,
    "chat_complete": _TOPIC_FIELDS,
    "chat_reopen": _TOPIC_FIELDS,
    "chat_entry_preview": _QUESTION_FIELDS | {"topic_id"},
    "chat_entry_confirm": _TOPIC_FIELDS | {"request_id", "digest", "confirm"},
    "chat_entry_cancel": _TOPIC_FIELDS | {"request_id", "digest"},
    "chat_ask": _QUESTION_FIELDS,
    "chat_capabilities": {"action", "revision"},
    "chat_preview": _QUESTION_FIELDS,
    "chat_analyze": _QUESTION_FIELDS | {"consent", "digest"},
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
_SPENDING_QUERY = re.compile(
    r"가맹점|상점별|사용처|구독|반복거래|거래내역|거래별|분류별|카테고리|항목별|(?:정기|반복)결제|"
    r"(?:전월|지난달|이번달|월별)(?:과|대비|이랑|에비해)?비교"
)


def _spending(query: str) -> bool:
    return bool(_SPENDING_QUERY.search(query)) or finance_ai_context.mentions_merchant(query)


def local_question(text: str) -> str:
    # 상세 분석을 할 수 없는 경우에도 같은 달의 확정 소비액은 함께 보여 준다.
    if _spending("".join(text.split())):
        return text + " 지출"
    return text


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
    if not (topics or buckets or _spending(query) or
            re.search(r"금융|가계부|잔액|저축|통장|대출", query)):
        raise ValueError


def validate(cmd: dict) -> None:
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError
    action = cmd.get("action")
    fields = _FIELDS.get(action)
    if action in _OPTIONAL_TOPIC and "topic_id" in cmd:
        fields = fields | {"topic_id"}
    if cmd.keys() != fields:
        raise ValueError
    if "revision" in cmd and not re.fullmatch(r"0|[1-9][0-9]*", cmd["revision"]):
        raise ValueError
    for key in ("request_id", "topic_id"):
        if key in cmd and not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", cmd[key]):
            raise ValueError
    if "digest" in cmd and not re.fullmatch(r"[0-9a-f]{64}", cmd["digest"]):
        raise ValueError
    if action == "chat_entry_confirm" and cmd["confirm"] != "true":
        raise ValueError
    if action == "chat_consent" and cmd["consent"] != "false":
        raise ValueError
    if action == "chat_analyze" and cmd["consent"] != "true":
        raise ValueError
    if "text" in cmd:
        _month(cmd["month"])
        if action == "chat_entry_preview":
            if len(cmd["text"]) > 1000 or not cmd["text"].strip():
                raise ValueError
        else:
            _question(cmd["text"])
