"""권한이 확인된 헤드에 전달할 Claude 내보내기 상태 안내."""
import re


_MESSAGES = {
    "started": "Claude 내보내기 시작 메일로 보이는 미확인 후보가 있습니다.",
    "awaiting_approval": (
        "Claude 내보내기 준비 메일로 보이는 미확인 후보가 있습니다. "
        "가져올 파일을 직접 확인하고 승인해 주세요."
    ),
    "imported": (
        "메일 후보의 발신 시각 이후 Claude 자료가 반영됐습니다. "
        "해당 내보내기와 일치하는지는 확인되지 않았습니다."
    ),
    "expired": "Claude 내보내기 메일 후보의 확인 기한이 만료됐습니다.",
}
_CLAUDE = re.compile(r"(?<![\w@/.-])(?:클로드|claude)(?![a-z0-9_@/.-])")
_STATUS = re.compile(
    r"(?:내보내기|갱신|메일|가져오기|(?<![a-z0-9_])(?:export|refresh|mail))"
    r"(?:은|는|이|가|을|를)?\s*(?:(?:지금|아직|벌써|다)\s*)?"
    r"(?:상태|진행|어떻게\s*됐|어디까지|언제|왔|됐|되었|끝났|확인해|status\b|ready\b|[?？]"
    r"|(?:도착|완료|준비|반영)\s*(?:됐|되었|했|여부|확인|[?？]))"
)


def notice(state: str, query: str) -> str:
    """관련 상태 질문에만 고정 문구를 반환한다."""
    if not isinstance(query, str) or not isinstance(state, str):
        return ""
    for sentence in re.split(r"(?<=[!?？。])|\.(?=\s)|[\r\n]", query.casefold()):
        if _CLAUDE.search(sentence) and _STATUS.search(sentence):
            return _MESSAGES.get(state, "")
    return ""
