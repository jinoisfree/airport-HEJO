import Testing

@testable import HejoApp

@Suite struct SettingsSearchTests {
    @Test func groupsAndOrder() {
        let groups = SettingsSearch.groups
        #expect(groups.map(\.title) == ["사용 환경", "업무 관리", "앱 및 연결"])
        #expect(groups.map { $0.tabs.map(\.menuTitle) } == [
            ["채팅", "알림", "데스크톱 펫"],
            ["에이전트 관리", "금고", "관제실", "관제 기록부", "프로젝트"],
            ["실행 및 화면", "서버 및 계정", "업데이트 및 진단"]
        ])
    }

    @Test func vaultTabFollowsSafety() throws {
        let tabs = SettingsTab.allCases
        let safety = try #require(tabs.firstIndex(of: .safety))
        #expect(tabs[safety + 1] == .vault)
        #expect(SettingsTab.vault.title == "금고")
        #expect(SettingsTab.vault.menuTitle == "금고")
        #expect(SettingsTab.vault.symbol == "lock.shield")
        #expect(SettingsTab(rawValue: "vault") == .vault)
        // 왼쪽 목록에서는 안전이 들어간 '에이전트 관리' 바로 아래에 보인다.
        let work = try #require(SettingsSearch.groups.first { $0.title == "업무 관리" })
        let agents = try #require(work.tabs.firstIndex(of: .agents))
        #expect(work.tabs[agents + 1] == .vault)
        #expect(SettingsSearch.groups.flatMap(\.tabs).filter { $0 == .vault }.count == 1)
    }

    @MainActor @Test func searchFindsVault() throws {
        for term in ["금고", "HEJO Vault", "vault", "비밀번호", "1password", "전체 잠금"] {
            #expect(SettingsSearch.results(for: term).first == .vault, "\(term)")
        }
        #expect(SettingsAnchor.vault.tab == .vault)
        let navigation = SettingsNavigation()
        navigation.select(.vault, target: .vault)
        #expect(navigation.selected == .vault && navigation.target == .vault)
        // 기존 검색 결과는 그대로다.
        #expect(SettingsSearch.results(for: "안전").first == .approval)
        #expect(SettingsSearch.results(for: "서버 주소").first == .servers)
    }

    @MainActor @Test func firstResultTargetsTheControlAndManualNavigationResetsIt() throws {
        let navigation = SettingsNavigation()
        let examples: [(String, SettingsTab, SettingsAnchor)] = [
            ("승인", .agents, .approval),
            ("직원 및 승인", .agents, .employee),
            ("에이전트 관리", .agents, .employee),
            ("에이전트 추가", .agents, .employee),
            ("공유 라이브러리", .agents, .tools),
            ("툴셋", .agents, .tools),
            ("계정 연결", .agents, .studioAccounts),
            ("AI 개발실", .agents, .studioDevelopment),
            ("개발팀장", .agents, .studioDevelopment),
            ("헤드 지정", .controlRoom, .head),
            ("정리 담당", .controlRoom, .headMemoryProfile),
            ("관제 기록부", .headMemory, .headMemory),
            ("평가 전달", .controlRoom, .ratingFeedback),
            ("고용 템플릿", .agents, .hireTemplate),
            ("관제탑 관리", .controlRoom, .headScope),
            ("관제실 칸", .pet, .controlRoomBox),
            ("글자", .chat, .bodySize),
            ("단축키", .general, .hotKey)
        ]
        for (term, tab, expected) in examples {
            navigation.query = term
            let result = try #require(SettingsSearch.results(for: navigation.query).first)
            navigation.select(result.tab, target: result)
            #expect(navigation.selected == tab)
            #expect(navigation.target == expected)
            #expect(navigation.query.isEmpty)
            navigation.select(tab)
            #expect(navigation.target == nil)
        }
    }

    /// 먼저 말 걸기(V7.8, REQ-B6DB-07 AC-05): 새 항목이 찾아지고, 기존 헤드·관제탑 검색어의 첫 결과는 그대로다.
    @Test func proactiveAnchorIsFoundWithoutChangingExistingFirstResults() {
        #expect(SettingsAnchor.headProactive.tab == .controlRoom)
        #expect(SettingsAnchor.headProactive.title == "먼저 말 걸기")
        for term in ["먼저 말 걸기", "먼저말걸기", "조용한 시간", "방해 금지", "알림 한도", "하루 한도", "챙길 일", "능동"] {
            #expect(SettingsSearch.results(for: term).first == .headProactive, "\(term)")
        }
        let fixed: [(String, SettingsAnchor)] = [
            ("헤드", .head), ("헤드 지정", .head), ("관제탑", .head), ("관제탑 관리", .headScope), ("헤드 관리", .headScope),
            ("정리 담당", .headMemoryProfile), ("관제 기록부", .headMemory), ("기억", .headMemoryProfile),
            ("관제실 칸", .controlRoomBox), ("관제실", .controlRoomBox), ("알림", .permission), ("시간", .timeout),
        ]
        for (term, expected) in fixed {
            #expect(SettingsSearch.results(for: term).first == expected, "\(term)")
        }
        // 넓은 말(헤드·관제탑)로는 새 항목이 직접 일치하지 않는다.
        #expect(!SettingsSearch.results(for: "관제탑").contains(.headProactive))
        #expect(SettingsSearch.results(for: "관제실").contains(.headProactive), "관제실 탭 항목으로는 함께 보인다")
    }

    /// 서버가 안내하는 "설정의 개발팀장"과 등록에 관한 말로 등록 화면을 찾는다. 기존 검색어의 첫 결과는 그대로다.
    @Test func deviceEnrollmentIsFound() {
        #expect(SettingsAnchor.studioDevices.tab == .agents)
        for term in ["이 Mac 승인 등록", "기기 등록", "승인 기기", "푸시 승인", "아이폰 등록"] {
            #expect(SettingsSearch.results(for: term).first == .studioDevices, "\(term)")
        }
        #expect(SettingsSearch.results(for: "AI 개발실").prefix(3) == [.studioDevelopment, .studioDevices, .studioDefaults])
        #expect(SettingsSearch.results(for: "개발팀장").prefix(3) == [.studioDevelopment, .studioDevices, .studioDefaults])
        #expect(SettingsSearch.results(for: "승인").first == .approval)
        #expect(SettingsSearch.results(for: "기기").first == .approval)
    }

    @Test func developmentDefaultsAreFound() {
        #expect(SettingsAnchor.studioDefaults.tab == .agents)
        for term in ["개발 기본값", "진행 방식", "병렬개발", "구현 모델", "검증 모델"] {
            #expect(SettingsSearch.results(for: term).first == .studioDefaults, "\(term)")
        }
        #expect(SettingsSearch.results(for: "모델").first == .model)
    }

    @Test func synonymsAndSpacing() {
        #expect(SettingsSearch.results(for: "  글 꼴 ").first == .bodySize)
        #expect(SettingsSearch.results(for: "SHORTCUT").first == .hotKey)
        #expect(SettingsSearch.results(for: "안전").first == .approval)
        #expect(SettingsSearch.results(for: "데스크톱펫").contains(.petName))
    }

    @Test func emptyAndMissing() {
        #expect(SettingsSearch.results(for: "없는 설정 이름").isEmpty)
        #expect(SettingsSearch.results(for: "  ").isEmpty)
        #expect(SettingsSearch.results(for: "").isEmpty)
    }
}
