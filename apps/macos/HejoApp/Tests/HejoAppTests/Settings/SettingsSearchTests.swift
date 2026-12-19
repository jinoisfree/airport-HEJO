import Testing

@testable import HejoApp

@Suite struct SettingsSearchTests {
    @Test func groupsAndOrder() {
        let groups = SettingsSearch.groups
        #expect(groups.map(\.title) == ["사용 환경", "업무 관리", "앱 및 연결"])
        #expect(groups.map { $0.tabs.map(\.menuTitle) } == [
            ["채팅", "알림", "데스크톱 펫"],
            ["에이전트 관리", "금고", "관제실", "프로젝트"],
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
            ("헤드 지정", .controlRoom, .head),
            ("정리 담당", .controlRoom, .headMemoryProfile),
            ("관제 기록부", .controlRoom, .headMemory),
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
