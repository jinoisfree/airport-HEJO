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
_CLAUDE = re.compile(r"클로드|(?<![a-z])claude(?![a-z])")
_STATUS = re.compile(
    r"(?:내보내기|갱신|메일|가져오기|export|refresh|mail)"
    r"(?:은|는|이|가|을|를)?(?:지금|아직|벌써|다)?"
    r"(?:상태|진행|어떻게됐|어디까지|언제|왔|도착|됐|되었|완료|끝났|준비|확인해|반영|status|ready|[?？])"
)


def notice(state: str, query: str) -> str:
    """관련 상태 질문에만 고정 문구를 반환한다."""
    text = query.casefold()
    if not _CLAUDE.search(text) or not _STATUS.search("".join(text.split())):
        return ""
    return _MESSAGES.get(state, "")
