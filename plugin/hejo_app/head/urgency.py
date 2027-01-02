"""확인된 사용자 글에서 우선 정리 후보 문형을 찾는다."""

from __future__ import annotations

import re
import unicodedata
from collections.abc import Iterator

_DECISION_LABEL = r"(?:(?:최종\s*)?(?:결정|확정)|(?i:decision))"
_CORRECTION_LABEL = r"(?:정정|취소|철회|(?i:correction))"
_DECISION_HEADING = re.compile(rf"^\s*{_DECISION_LABEL}[ \t]*[:：]")
_CORRECTION_HEADING = re.compile(rf"^\s*{_CORRECTION_LABEL}[ \t]*[:：]")
_PENDING = r"(?:아직|미정|보류|없음|아님)"
_QUOTED = re.compile(
    r"(?P<block>^[ \t]{0,3}(?P<fence>`{3,}|~{3,})[^\n]*(?:\n|\Z)[\s\S]*?"
    r"(?:^[ \t]{0,3}(?P=fence)[`~]*[ \t]*$|\Z)|^[ \t]*>[^\n]*)"
    r"|(?P<value>`+[^`\n]+`+|\"[^\"]*\"|(?<!\w)'[^']*'|“[^”]*”|‘[^’]*’|「[^」]*」|『[^』]*』)"
    r"|[“‘「『\"][\s\S]*\Z",
    re.MULTILINE,
)
_QUOTED_VALUE = "\ufffc"
_AMBIGUOUS_QUOTE = "\ufffd"
_QUOTED_TIME = "\ufffb"
_CLAUSE = re.compile(r"(?:[^.!?;。！？\n]|(?<=\d)\.(?=\d))+[?？]?")
_QUESTION = re.compile(
    r"(?:[?？]|나요|(?<!아)까(?:요)?|가요|인가|습니까|맞니|맞죠|맞지(?:요)?|도\s*돼(?:요)?"
    r"|(?:인지|는지)\s*(?:확인|알려)[^\n]*)$"
)
_REPORTED = re.compile(
    r"(?:다고|라고|자고|냐고)\s*(?:했|하더|하지|말했|들었|적혀|써\s*있)"
    r"|(?:라고|라는|다고|다는)\s*(?:말했|예문|인용|문구|발언)"
)
_CLAUSE_COMMA = re.compile(
    r"((?:주세요|주십시오|줘요?|마세요|두세요|습니다|합니다|했어요|입니다|이에요|예요))"
    r"[ \t]*[,，](?![ \t]*(?:라고|라는|다고|다는|냐고|자고))[ \t]*"
)
_HYPOTHETICAL = re.compile(r"^(?:만약(?:에)?\s|가정\s*[:：]|예시\s*[:：]|(?i:if\b|example\s*:))")

_END = r"(?=$|[\s,:：])"
_REQUEST = (
    r"(?:\s*(?:줘요?|주세요|주십시오)|요|라)?"
    r"(?!\s*(?:두지|주지|(?:둘|줄|볼)\s*필요))"
)
_DECLARED = r"(?:합니다|한다|했(?:습니다|어요|어|다)|할게요?|하자)"
_CHANGE = (
    rf"(?:바꿔{_REQUEST}|바꿉니다|바꿨(?:어요|다)|"
    rf"(?:변경|전환|조정|수정)(?:{_DECLARED}|\s*해{_REQUEST}))"
)
_QUOTE_MARK = rf"[{_QUOTED_VALUE}{_AMBIGUOUS_QUOTE}{_QUOTED_TIME}]"
_QUOTED_EDIT = re.compile(rf"{_QUOTE_MARK}\s*[을를](?:\s*{_QUOTE_MARK}\s*(?:으)?로)?\s*{_CHANGE}{_END}")
_DEVELOPMENT = r"(?:개발|구현|설계|프로젝트)\s*(?:의\s*)?(?:방향|우선\s*순위|계획|범위|순서|방식|전략)"
_APPOINTMENT = (
    r"(?<![가-힣])(?:일정|마감(?:일|\s*시간)?|기한|회의|미팅|예약)"
    r"(?=$|[\s은는이가을를에:：])"
    r"(?!\s*(?:자료|문서|기록|노트|내용|요약))"
)
_TIME = (
    r"(?:"
    r"(?<![가-힣])(?:오늘|내일|모레|이번\s*주|다음\s*주|[월화수목금토일]요일|정오|자정)"
    r"|\d{1,2}\s*(?:월\s*\d{1,2}\s*일|시(?:\s*\d{1,2}\s*분)?)"
    r"|(?<!\d)\d{1,2}:\d{2}(?!\d)|(?<!\d)\d{4}[-.]\d{1,2}[-.]\d{1,2}(?!\d)"
    r"|(?:하루|이틀|사흘|나흘|닷새|엿새|이레|여드레|아흐레|열흘|\d+\s*일)\s*(?:뒤|후)"
    r")"
)
_SCHEDULE_TIME = rf"(?:{_TIME}|{_QUOTED_TIME})"
# 시간과 일정 표지가 가까이 있거나 일정 변경 또는 시한이 붙은 직접 요청이어야 한다.
_SCHEDULE = re.compile(
    rf"{_APPOINTMENT}.{{0,60}}(?:{_SCHEDULE_TIME}|{_CHANGE}{_END}|잡아{_REQUEST}{_END}|"
    rf"옮겨{_REQUEST}{_END}|미뤄{_REQUEST}{_END}|앞당겨{_REQUEST}{_END})"
    rf"|{_SCHEDULE_TIME}.{{0,60}}{_APPOINTMENT}"
    rf"|{_SCHEDULE_TIME}\s*까지\s*(?:[가-힣]+[을를]\s+)?"
    rf"(?:(?:제출|완료|마무리)\s*해{_REQUEST}|(?:끝내|보내|마쳐){_REQUEST}){_END}"
)
_UNSET_SCHEDULE = re.compile(
    r"(?:이|가)\s*아니(?:야|에요|예요|다|라서)|아님|"
    r"(?:정하|잡|미루|변경하|확정하|확정되)\s*지\s*(?:않|말|마)|안\s*(?:잡|정해|정했)|"
    r"미정|보류|고민\s*중|인지\s*(?:확인|알려)"
)
_COPULA = r"(?:입니다|이에요|예요|이다|이야)"
_FINAL_DECISION = re.compile(rf"(?<![가-힣])최종\s*결정[은이가]\s+(?P<value>\S.*?)\s*{_COPULA}$")
_NOUN_ENDING = re.compile(rf"\s*{_COPULA}$")
_CONTRAST_CORRECTION = re.compile(
    rf"^(?:앞서|앞에서|아까|이전(?:에)?|전에)\s+(?:말한|적은|안내한|알린|정한|기록한)\s+"
    rf".+?[이가]\s*아니라\s+(?P<value>\S.*?)\s*{_COPULA}$"
)
_PENDING_DECISION = re.compile(
    rf"^{_PENDING}|(?:(?:검토|논의|협의)\s*중|(?:내릴|정할|확정할)\s*예정)"
    r"(?:입니다|이에요|예요|이다|이야)?$"
)
_STATUS_SUBJECT = re.compile(r"(?:승인|허락|결재|인계|위임)\s*(?:카드|요청|상태|기록|건)?\s*(?:의|에\s*대한)?\s*$")
_STATUS_ACTION = r"(?:(?:결재|요청|카드)\s*)?(?:승인|허락|거절|결재|인계|위임)"
_STATUS_VALUE = re.compile(
    r"(?:(?:결재|요청|카드)\s*)?(?:승인|허락|거절|대기|만료|인계|위임)"
    r"(?:\s*(?:대기|완료|접수|실패|보류|상태))*"
    rf"|{_STATUS_ACTION}"
    r"(?:[이가]?\s*(?:완료|접수|보류))?\s*(?:됐|되었|되겠)(?:습니다|어요|다)"
    rf"|{_STATUS_ACTION}[이가]?\s*(?:완료|접수|보류)된\s*상태"
    r"|(?:한\s*번|계속)\s*허락|보냄|보고\s*(?:중|끝|안\s*함)"
)
_REVIEW_STATUS = re.compile(
    r"^(?:승인|허락|거절|결재|인계|위임|기한|마감)\s*[:：]\s*\S"
    rf"|(?<![가-힣])(?:승인|허락|거절|결재|인계|위임)\s*"
    rf"(?:{_DECLARED}|해{_REQUEST}|완료(?:했(?:습니다|어요|다)|입니다)?){_END}"
)
_PATTERNS = (
    ("remember", re.compile(
        rf"(?<![가-힣])(?:기억|메모)\s*(?:해{_REQUEST}|해\s*둬{_REQUEST}|해\s*두세요){_END}"
        rf"|(?<![가-힣])기억에\s*(?:남겨|저장해){_REQUEST}{_END}"
        rf"|(?<![가-힣])잊지\s*(?:마요?|마세요|말아{_REQUEST}){_END}"
        r"|^(?i:(?:please\s+)?remember\s+(?:this|that|to)\b)"
    )),
    ("decision", re.compile(
        rf"(?<![가-힣])(?:결정|확정)\s*{_DECLARED}{_END}"
        rf"|기로\s*(?:했(?:어(?:요)?|습니다|다)|합니다|하자){_END}"
        r"|^(?i:(?:i|we)\s+(?:have\s+)?decided\s+(?:that|to)\b)"
    )),
    ("correction", re.compile(
        rf"(?<![가-힣])(?:정정|취소|철회)\s*(?:{_DECLARED}|해{_REQUEST}){_END}"
        r"|^(?:지난|앞의|앞서\s+쓴|아까\s+쓴)\s+(?:글|문장|기록|요청)을\s+(?:지웁니다|철회합니다)$"
    )),
    ("direction", re.compile(
        rf"{_DEVELOPMENT}.{{0,80}}{_CHANGE}{_END}"
        rf"|(?:앞으로|이제부터)(?:는)?\s+.{{0,80}}(?:개발|구현|설계)\s*(?:해{_REQUEST}|{_DECLARED}){_END}"
    )),
)
_ORDER = tuple(kind for kind, _ in _PATTERNS) + ("schedule",)


def _is_asserted_value(value: str) -> bool:
    core = _NOUN_ENDING.sub("", value).strip()
    return bool(core) and not (
        _AMBIGUOUS_QUOTE in core or _PENDING_DECISION.search(core) or _STATUS_VALUE.fullmatch(core)
        or _QUESTION.search(core) or _REPORTED.search(core) or _HYPOTHETICAL.search(core)
    )


def _mask_quotation(match: re.Match[str]) -> str:
    if match["block"] is not None:
        return "\n"
    quoted = match["value"]
    if quoted is None:
        return _AMBIGUOUS_QUOTE
    value = quoted[1:-1].strip("`").strip().rstrip(".。!！").strip()
    if re.search(r"[?？]", value) or not _is_asserted_value(value):
        return _AMBIGUOUS_QUOTE
    if re.fullmatch(_TIME, value):
        return _QUOTED_TIME
    # 인용된 값의 존재만 문장에 남긴다. 인용 속의 동사와 문장부호는 후보를 만들지 않는다.
    return _QUOTED_VALUE


def _has_final_decision(clause: str) -> bool:
    match = _FINAL_DECISION.search(clause)
    return (match is not None and _is_asserted_value(match["value"])
            and not _STATUS_SUBJECT.search(clause, 0, match.start()))


def _has_correction(clause: str) -> bool:
    if _QUOTED_EDIT.search(clause):
        return True
    match = _CONTRAST_CORRECTION.match(clause)
    return match is not None and _is_asserted_value(match["value"])


def classify_user_message(text: str, *, author_kind: str, written_by: str | None,
                          in_scope: bool) -> tuple[str, ...]:
    """범위 안에서 사용자가 직접 쓴 글의 문형만 긴급 후보로 해석한다."""
    if in_scope and author_kind == "user" and written_by == "user":
        return classify(text)
    return ()


def _direct_clauses(text: str) -> Iterator[str]:
    visible = _QUOTED.sub(_mask_quotation, unicodedata.normalize("NFC", text))
    for part in _CLAUSE.finditer(visible):
        sentence = part[0].strip()
        if _HYPOTHETICAL.search(sentence):
            continue
        for clause in _CLAUSE_COMMA.sub(r"\1;", sentence).split(";"):
            clause = clause.strip()
            if _QUESTION.search(clause) or _REPORTED.search(clause) or _HYPOTHETICAL.search(clause):
                continue
            yield clause


def _classify_clauses(clauses: tuple[str, ...]) -> tuple[str, ...]:
    found: set[str] = set()
    for clause in clauses:
        for heading, kind in ((_DECISION_HEADING, "decision"), (_CORRECTION_HEADING, "correction")):
            match = heading.match(clause)
            if match is not None:
                if _is_asserted_value(clause[match.end():].strip()):
                    found.add(kind)
                break
        found.update(kind for kind, pattern in _PATTERNS if pattern.search(clause))
        if _has_final_decision(clause):
            found.add("decision")
        if _has_correction(clause):
            found.add("correction")
        if _SCHEDULE.search(clause) and not _UNSET_SCHEDULE.search(clause):
            found.add("schedule")
    return tuple(kind for kind in _ORDER if kind in found)


def classify(text: str) -> tuple[str, ...]:
    """명시적인 문형을 찾아 기억 요청, 결정, 정정, 개발 방향, 일정 순으로 한 번씩 반환한다."""
    return _classify_clauses(tuple(_direct_clauses(text)))


def needs_priority_review(text: str) -> bool:
    """정리 순서만 정한다. 승인·인계·기한의 진위나 효력은 판정하지 않는다."""
    clauses = tuple(_direct_clauses(text))
    return any(_REVIEW_STATUS.search(clause) for clause in clauses) or bool(_classify_clauses(clauses))
