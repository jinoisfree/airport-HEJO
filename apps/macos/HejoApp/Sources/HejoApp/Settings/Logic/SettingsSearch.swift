import Foundation

extension SettingsTab {
    var menuTitle: String {
        switch self {
        case .chat, .notifications, .projects, .controlRoom, .headMemory, .vault: title
        case .pet: "데스크톱 펫"
        case .agents, .safety: "에이전트 관리"
        case .general: "실행 및 화면"
        case .connection: "서버 및 계정"
        case .about: "업데이트 및 진단"
        }
    }
}

enum SettingsSearch {
    static let groups: [(title: String, tabs: [SettingsTab])] = [
        ("사용 환경", [.chat, .notifications, .pet]),
        // 금고는 에이전트 관리(안전 포함) 바로 아래에 둔다.
        ("업무 관리", [.agents, .vault, .controlRoom, .headMemory, .projects]),
        ("앱 및 연결", [.general, .connection, .about])
    ]

    static func results(for query: String) -> [SettingsAnchor] {
        let term = normalized(query)
        guard !term.isEmpty else { return [] }
        var direct: [SettingsAnchor] = []
        var related: [SettingsAnchor] = []
        for anchor in SettingsAnchor.allCases {
            if ([anchor.title] + synonyms(for: anchor)).contains(where: { normalized($0).contains(term) }) {
                direct.append(anchor)
            } else if normalized(anchor.tab.menuTitle).contains(term)
                        || (anchor.tab == .agents && normalized("직원 및 승인").contains(term)) {
                related.append(anchor)
            }
        }
        // Return 키는 메뉴 이름보다 실제 조작 이름이 일치하는 행을 우선한다.
        return direct + related
    }

    private static func normalized(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace }
    }

    private static func synonyms(for anchor: SettingsAnchor) -> [String] {
        switch anchor {
        case .employee: ["직원 고용", "에이전트 추가", "프로필", "기본 설정"]
        case .approval: ["작업 승인", "허락", "안전", "허용 정도", "내 Mac 접근", "기기", "작업 공간", "작업 폴더", "허락 철회", "hejo_device"]
        case .timeout: ["시간 제한", "타임아웃"]
        case .model: ["AI 모델", "LLM"]
        case .reasoning: ["추론 강도", "생각"]
        case .tools: ["툴셋", "도구", "공유 라이브러리"]
        case .skills: ["스킬", "기술"]
        case .studioAccounts: ["서비스 연결", "계정 권한"]
        case .studioDevelopment: ["AI 개발실", "새 대화"]
        case .agentFormat: ["직원 서식"]
        case .petName: ["펫 이름", "별명"]
        case .petSize: ["펫 크기", "확대"]
        case .bubble: ["말풍선"]
        case .reply: ["답장"]
        case .preview: ["미리 보기"]
        case .resetPet: ["펫 초기화", "위치 복원"]
        case .folder: ["기본 폴더", "경로", "디렉터리"]
        case .archive: ["주제 복원", "보관함"]
        case .bodySize: ["글자 크기", "폰트", "글꼴", "글씨", "텍스트"]
        case .sendKey: ["전송 키", "Enter", "엔터", "줄바꿈"]
        case .sendMode: ["대기", "끼워 넣기", "전송 방식"]
        case .toolDisplay: ["작업 표시", "요약"]
        case .retry: ["다시 시도", "메시지 버튼"]
        case .formatGuide: ["답변 서식", "포맷"]
        case .permission: ["알림 권한", "알림 허용"]
        case .events: ["질문", "완료", "실패", "허락 대기"]
        case .display: ["시스템 알림", "펫 말풍선"]
        case .sound: ["알림음", "음소거"]
        case .loginItem: ["자동 실행", "시작 프로그램"]
        case .menuBar: ["메뉴바", "상태 막대", "아이콘"]
        case .hotKey: ["단축키", "핫키", "shortcut"]
        case .keyCombo: ["키 조합"]
        case .threeTap: ["트랙패드", "세 손가락", "탭"]
        case .theme: ["다크", "라이트", "색상"]
        case .motion: ["애니메이션", "움직임"]
        case .servers: ["서버 주소", "연결", "서버 추가", "서버 전환"]
        case .status: ["연결 상태", "지연", "새로 고침"]
        case .login: ["로그인", "로그아웃", "인증"]
        case .version: ["앱 정보", "버전"]
        case .update: ["업데이트", "자동 설치"]
        case .logs: ["로그 폴더", "기록"]
        case .diagnostics: ["진단 복사", "문제 해결"]
        case .head: ["헤드", "헤드 에이전트", "관제탑", "주 대화 상대", "default"]
        case .headMemoryProfile: ["정리 담당", "기억 정리", "메모리"]
        case .headScope: ["헤드 관리", "관제탑 관리", "독립 운영", "범위"]
        case .headMemory: ["기억", "메모리", "기록부", "다시 만들기", "정리 시간"]
        case .hireTemplate: ["템플릿", "고용 원본", "복제", "새 직원"]
        case .agentHeadManaged: ["헤드 관리", "관제탑", "독립 운영"]
        case .controlRoomBox: ["관제실 칸", "관제실 표시", "펫 공간"]
        case .vault: ["HEJO Vault", "직원 금고", "비밀번호 관리자", "비밀번호", "카드", "주소",
                      "1Password", "Bitwarden", "보안과 복구", "전체 잠금"]
        // '헤드'·'관제탑'처럼 기존 항목과 겹치는 넓은 말은 넣지 않는다.
        case .headProactive: ["먼저 말 걸기", "조용한 시간", "조용히 할 시간", "방해 금지", "알림 한도", "하루 한도", "하루 최대 횟수", "챙길 일", "능동"]
        case .ratingFeedback: ["답 평가 전달", "피드백"]
        case .macPreview: ["컴퓨터 조작", "맥 화면", "화면 전체", "화면 미리보기"]
        case .headVoice: ["음성 통화", "목소리", "말투", "가벼운 모델", "먼저 인사하기", "통화 이어가기", "자동 끊기", "보이스", "GPT-Live"]
        case .studioDevices: ["개발팀장 등록", "AI 개발실 등록", "승인 기기", "기기 등록", "기기 해제", "푸시 승인", "아이폰 등록"]
        case .studioDefaults: ["개발팀장 기본값", "AI 개발실 기본값", "진행 방식", "단독개발", "병렬개발", "교차개발", "계획 모델", "구현 모델", "검증 모델"]
        }
    }
}
