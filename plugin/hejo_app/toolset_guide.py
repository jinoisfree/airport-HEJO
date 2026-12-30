"""툴셋 한국어 설명 표(계약 1.4절 **툴셋**, 6절 **직원 정보**).

툴셋 줄의 `description`은 이 표 하나에서만 온다. Hermes의 툴셋 설명은 쓰지 않는다.
`GET /agents/{profile}`·`GET·PUT /agents/{profile}/config`의 `toolsets`와 `PUT /agents/{profile}/toolsets/{name}` 응답이
모두 `describe`를 부른다. 값은 1~120자 한국어 문장이고, 표에 없는 이름은 `""`이다.
"""

from __future__ import annotations

TOOLSET_GUIDE: dict[str, str] = {
    "web": "웹 검색과 웹페이지 본문 가져오기",
    "browser": "공유 브라우저에서 일반 웹페이지를 열고 클릭·입력·스크롤하기",
    "terminal": "셸 명령 실행과 오래 도는 프로세스 관리",
    "file": "파일 읽기·쓰기·부분 수정·검색",
    "code_execution": "코드 조각을 바로 실행해 계산이나 데이터 처리하기",
    "vision": "사진·스크린샷 같은 이미지 내용 분석",
    "image_gen": "이미지 생성",
    "tts": "글을 음성으로 바꾸기",
    "stt": "음성 메시지를 글로 받아쓰기",
    "skills": "저장된 작업 절차(스킬) 목록 보기·읽기·만들기·고치기",
    "todo": "긴 작업을 할 일 목록으로 나눠 진행 관리",
    "memory": "대화가 끝나도 남는 장기 기억 저장·조회",
    "session_search": "예전 대화 기록 검색",
    "connections": "외부 서비스 연결(커넥터) 관리와 계정 권한 부여",
    "clarify": "애매할 때 사용자에게 선택지를 주고 되묻기",
    "delegation": "하위 에이전트를 만들어 일을 나눠 맡기기",
    "cronjob": "예약 작업 만들기·목록·수정·일시정지·실행(예: 매일 아침 보고)",
    "computer_use": "Mac 화면을 백그라운드에서 마우스·키보드로 조작",
    "mobile_device": "짝지은 휴대폰의 캘린더·미리알림·건강·연락처·위치·알람 사용과 푸시 알림(휴대폰 짝짓기 필요)",
    "kanban": "작업 보드의 카드 만들기·진행·완료 관리",
    "video": "영상 내용 분석",
    "video_gen": "영상 생성",
    "x_search": "X(트위터) 글 검색",
    "a2a": "다른 에이전트와 A2A 규약으로 일을 주고받기",
    "team-kit": "직원 사이 맥락 전달·도구 사용 규칙·되돌릴 수 있는 학습과 기억·다른 직원에게 일 넘기기·읽기 전용 진단",
    "team-delegation": "Google·Apple 업무 도구와 공동 업무·위키 처리. Gmail·캘린더·메모·메시지 도구는 개인 업무 담당 직원만 쓸 수 있습니다.",
    "hejo_head": "헤드 직원용: 프로젝트·주제·직원 목차와 기억 검색, 요청을 담당 직원에게 배분",
    "hejo_secure_input": "같은 화면에서 도움을 요청하면 미리보기가 확대됩니다. ‘AI에게 권한 넘기기’를 누르면 AI가 즉시 결과 확인을 재개합니다. 외부 인증 대기와 사용자가 명시한 기존 문자·숫자판 카드도 지원합니다.",
    "hejo_devroom": "개발팀장용: 요청서를 정리해 개발 세션에 발주하고 진행 상태 확인",
    "hejo_finance": "금융 담당용: 가계부·자산 장부 조회와 거래·분류 규칙·예산 처리",
    "hejo_studio": "개발실에서 이 직원에게 배정된 스킬을 읽거나 도구를 실행",
    "hejo_device": "HEJO 앱이 연결된 기기의 기능 사용",
    "hejo_choice": "대화에 고르기 카드를 올리고 해당 전달에서 사용자의 선택 확인",
    "hejo_vault_request": "본인 외부 비밀번호 관리자의 잠금을 헤드에 요청",
}


def describe(name: str) -> str:
    """툴셋 이름의 한국어 설명. 표에 없으면 `""`."""
    return TOOLSET_GUIDE.get(name, "")
