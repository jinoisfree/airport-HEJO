/// 검색 색인과 화면이 공유하는 고정 식별자. 개인 설정값은 포함하지 않는다.
enum SettingsAnchor: String, CaseIterable, Sendable {
    case bodySize, sendKey, sendMode, toolDisplay, retry, formatGuide
    case permission, events, display, sound
    case petName, petSize, bubble, reply, threeTap, preview, resetPet
    case employee, approval, timeout, model, reasoning, tools, skills, agentFormat
    case studioAccounts, studioDevelopment
    case folder, archive
    case loginItem, menuBar, hotKey, keyCombo, theme, motion
    case servers, status, login
    case version, update, logs, diagnostics
    case head, headMemoryProfile, headScope, headMemory, hireTemplate, agentHeadManaged, controlRoomBox
    case vault
    // 검색 결과는 이 순서로 정렬되므로 새 항목은 기존 헤드·관제탑 항목 뒤에 둔다(기존 검색어의 첫 결과 보존).
    case headProactive
    case ratingFeedback
    case headVoice
    case studioDevices, studioDefaults
    case macPreview

    var tab: SettingsTab { entry.0 }
    var title: String { entry.1 }

    private var entry: (SettingsTab, String) {
        switch self {
        case .bodySize: (.chat, "본문 글자 크기")
        case .sendKey: (.chat, "보내기 키")
        case .sendMode: (.chat, "답하는 중에 보내면")
        case .toolDisplay: (.chat, "도구·스킬 표시")
        case .retry: (.chat, "다시 시도 버튼")
        case .formatGuide: (.chat, "직원 답 서식 안내")
        case .permission: (.notifications, "시스템 알림 권한")
        case .events: (.notifications, "알려 줄 일")
        case .display: (.notifications, "알림 표시 방식")
        case .sound: (.notifications, "알림 소리")
        case .petName: (.pet, "펫 이름")
        case .petSize: (.pet, "펫 크기")
        case .bubble: (.pet, "말풍선 항상 보이기")
        case .reply: (.pet, "말풍선에서 바로 답하기")
        case .threeTap: (.pet, "세 손가락 탭")
        case .preview: (.pet, "동작 미리보기")
        case .resetPet: (.pet, "펫 위치 초기화")
        case .employee: (.agents, "직원 선택 및 고용")
        case .approval: (.agents, "승인 방식")
        case .timeout: (.agents, "승인 시간 제한")
        case .model: (.agents, "기본 모델")
        case .reasoning: (.agents, "기본 추론")
        case .tools: (.agents, "툴셋")
        case .skills: (.agents, "스킬")
        case .agentFormat: (.agents, "직원별 답 서식")
        case .studioAccounts: (.agents, "계정 연결")
        case .studioDevelopment: (.agents, "AI 개발실")
        case .folder: (.projects, "새 프로젝트 기본 폴더")
        case .archive: (.projects, "보관한 주제")
        case .loginItem: (.general, "로그인할 때 HEJO 열기")
        case .menuBar: (.general, "메뉴 막대 아이콘")
        case .hotKey: (.general, "전역 단축키")
        case .keyCombo: (.general, "키 조합")
        case .theme: (.general, "테마")
        case .motion: (.general, "동작 줄이기")
        case .servers: (.connection, "서버 주소")
        case .status: (.connection, "연결 상태")
        case .login: (.connection, "로그인 및 로그아웃")
        case .version: (.about, "버전")
        case .update: (.about, "업데이트 확인")
        case .logs: (.about, "로그 폴더 열기")
        case .diagnostics: (.about, "진단 정보 복사")
        case .head: (.controlRoom, "헤드 지정")
        case .headMemoryProfile: (.controlRoom, "기억 정리 담당")
        case .headScope: (.controlRoom, "직원별 헤드 관리")
        case .headMemory: (.headMemory, "관제 기록부")
        case .hireTemplate: (.agents, "고용 템플릿")
        case .agentHeadManaged: (.agents, "관제탑 관리")
        case .controlRoomBox: (.pet, "관제실 칸")
        case .vault: (.vault, "직원별 금고")
        case .headProactive: (.controlRoom, "먼저 말 걸기")
        case .ratingFeedback: (.controlRoom, "답 평가 전달")
        case .macPreview: (.controlRoom, "서버 맥 미니 모니터")
        case .headVoice: (.controlRoom, "음성대화")
        case .studioDevices: (.agents, "이 Mac 승인 등록")
        case .studioDefaults: (.agents, "개발 기본값")
        }
    }
}
