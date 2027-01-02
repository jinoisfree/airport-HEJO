"""대화 활동의 저장·읽기에 공통으로 쓰는 공개 표시 필드(계약 D225)."""

_TOOLS = {
    "web_search": ("웹 검색", None),
    "web_extract": ("웹페이지 읽기", None),
    "read_file": ("파일 읽기", None),
    "write_file": ("파일 쓰기", None),
    "patch": ("파일 수정", None),
    "search_files": ("파일 검색", None),
    "terminal": ("명령 실행", None),
    "execute_code": ("코드 실행", None),
    "delegate_task": ("작업 위임", None),
    "browser_vault": ("저장된 로그인·카드 입력", None),
    "browser_click": ("브라우저 조작", "화면 요소 누르기"),
    "browser_exec": ("브라우저 조작", "브라우저 명령 실행"),
    "browser_navigate": ("브라우저 조작", "페이지 열기"),
    "browser_snapshot": ("브라우저 조작", "페이지 상태 확인"),
    "browser_type": ("브라우저 조작", "화면에 글 입력"),
    "browser_cdp": ("브라우저 조작", None),
    "computer_use": ("컴퓨터 조작", None),
    "hejo_secure_input": ("보안 입력", None),
    # 헤드 기억은 금고 활동을 저장된 도구 이름으로 구별한다.
    "hejo_vault_request": ("금고 접근 요청", None),
    "hejo_vault_wait": ("금고 확인 대기", None),
}
_SKILLS = {
    "skill_view": "스킬 읽기",
    "skill_manage": "스킬 관리",
    "skills_list": "스킬 목록 확인",
}


def display_fields(kind: str, name: str) -> tuple[str, str, str | None]:
    """알려진 이름으로 고정된 (이름, 라벨, 설명)을 고른다. 과거 원문은 받지 않는다."""
    if kind == "thinking":
        return "thinking", "생각 중", None
    if kind == "skill":
        label = _SKILLS.get(name)
        return (name, label, None) if label is not None else ("skill", "스킬 확인", None)
    if kind == "tool":
        fields = _TOOLS.get(name)
        if fields is not None:
            return name, *fields
    return "tool", "도구 사용", None
