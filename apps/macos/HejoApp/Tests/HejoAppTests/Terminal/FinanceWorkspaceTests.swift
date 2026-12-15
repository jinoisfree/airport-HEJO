// finance-agent-turn T6: 금융 창 머리말 아래 탭 줄(AC-1.1~1.4, AC-6.2의 여덟 번째 탭). 기대값의 원본은
// docs/changes/finance-agent-turn/handoff.md 2절이다. 탭 줄은 뷰가 그리는 순수 값(`FinanceTabBar`, `FinanceModel.page`)으로 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

struct FinanceWorkspaceTests {
    private struct EmptyKeys: AgentPhotoKeys {
        func read(account: String) async throws -> Data? { nil }
        func insert(_ key: Data, account: String) async throws { Issue.record("사진 키 생성 시도") }
    }

    @MainActor private func ledger(rows: String = "[]") async -> FinanceModel {
        let server = PetScriptedServer()
        server.override { _ in (200, #"{"rows":\#(rows)}"#) }
        let model = FinanceModel(client: petPluginClient(server), profiles: ["nova"])
        await model.run()
        return model
    }

    // AC-1.1·AC-6.2: 탭은 여덟 개이고 순서가 고정이며 여덟 번째가 변경 기록이다.
    @Test func tabsAreTheEightScreensInOrderEndingWithChanges() {
        let titles = ["금융 홈", "가계부", "자산 · 부채", "목표 · 결산", "받은편지함", "계좌 · 카드 관리", "데이터 연결", "변경 기록"]
        #expect(FinancePage.allCases.map(\.rawValue) == titles)
        let bar = FinanceTabBar(selected: .home, questions: 0)
        #expect(bar.tabs.count == 8)
        #expect(bar.tabs.map(\.title) == titles)
        #expect(bar.tabs.last?.page == .changes)
        // 금융 주제로 보내는 글에 싣는 탭 식별자(계약 6절 finance_context.page)와 한 탭씩 맞는다.
        #expect(FinancePage.allCases.map(\.contextPage.rawValue) ==
                ["home", "ledger", "assets", "goals", "inbox", "accounts", "connections", "changes"])
    }

    // AC-1.1: 탭을 한 번 고르면 그 화면으로 바뀌고 그 탭만 강조된다.
    @MainActor @Test func selectingATabSwitchesTheScreenAndHighlightsOnlyThatTab() async {
        let model = await ledger()
        #expect(model.page == .home)
        #expect(model.tabBar.tabs.filter(\.selected).map(\.page) == [.home])
        for page in FinancePage.allCases {
            model.page = page
            #expect(model.section == page.rawValue)
            #expect(model.page == page)
            #expect(model.tabBar.tabs.filter(\.selected).map(\.page) == [page])
        }
        // 화면 안의 바로가기(금융 홈의 결제 일정 등)가 넣는 값도 같은 탭으로 읽힌다.
        model.section = FinancePage.ledger.rawValue
        #expect(model.tabBar.tabs.filter(\.selected).map(\.page) == [.ledger])
        model.section = "없는 화면"
        #expect(model.page == .home)
    }

    // AC-1.3: 받은편지함 탭에만, 확인할 질문이 있을 때만 그 수가 배지로 붙는다.
    @MainActor @Test func inboxBadgeShowsQuestionCountOnlyWhenThereAreQuestions() async {
        let none = await ledger()
        #expect(none.tabBar.tabs.allSatisfy { $0.badge == nil })

        let two = await ledger(rows: #"[{"type":"question","id":"q1","account_id":"a","amount":"1000"},{"type":"question","id":"q2","account_id":"a","amount":"2000"},{"type":"inbox","id":"in-1"}]"#)
        #expect(two.items("question").count == 2)
        for page in FinancePage.allCases {
            two.page = page
            let badges = two.tabBar.tabs.filter { $0.badge != nil }
            #expect(badges.map(\.page) == [.inbox])
            #expect(badges.first?.badge == 2)
        }
        #expect(FinanceTabBar(selected: .inbox, questions: 0).tabs.allSatisfy { $0.badge == nil })
    }

    // AC-1.4: 팝오버 메뉴·메뉴 검색·메뉴 속 결제 일정 바로가기가 남지 않는다. AC-3.4: 금융 창의 만들기 단추만 New Topic이다.
    @Test func popoverMenuSearchAndMenuShortcutAreGone() throws {
        let source = try SourceFiles.terminalView("FinanceWorkspace/FinanceWorkspace.swift")
        for removed in ["메뉴 검색", "금융 메뉴", "sidebar.left", ".popover(", "바로가기", "func matches", "Label(\"결제 일정\""] {
            #expect(!source.contains(removed), "\(removed) 남아 있음")
        }
        #expect(source.contains("ScrollView(.horizontal, showsIndicators: false)"))
        // 금융 홈 화면 안의 결제 일정 바로가기(메뉴 밖)는 그대로다.
        #expect(source.contains("FinanceOverview(model: model, openBilling: openBilling)"))
        #expect(FinanceDeskText.newTopic == "＋ New Topic")
        let other = TopicSelection(rows: [], selectedID: nil, search: .constant(""), filter: .constant(.all),
                                   select: { _ in }, create: {}, toggleCompletion: {})
        #expect(other.createTitle == "＋ New Project")
    }

    // AC-5.3: 금융 브리핑은 금융 홈 화면에 있고 옛 금융 채팅·기기 내 AI 토글은 없다.
    @Test func briefingLivesOnTheHomeScreenAndOldChatIsGone() throws {
        #expect(try SourceFiles.terminalView("FinanceWorkspace/FinanceOverview.swift").contains("FinanceMoaView(model: model)"))
        let views = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal")
        var text = ""
        for case let url as URL in FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil) ?? .init()
        where url.pathExtension == "swift" {
            text += try String(contentsOf: url, encoding: .utf8)
        }
        for removed in ["FinanceChatModel", "FinanceChatView", "FinanceChatComposer", "FinanceAnalysis", "기기 내 AI", "FoundationModels"] {
            #expect(!text.contains(removed), "\(removed) 남아 있음")
        }
    }

    @MainActor @Test(arguments: [1024, 1520])
    func workspaceFitsWindow(width: Int) async throws {
        let harness = await TerminalHarness.make { FinanceScene.install($0) }
        defer { harness.cleanup() }
        let client = try #require(harness.model.pluginClient)
        let desk = FinanceDesk(ledger: FinanceModel(client: client, profiles: ["nova"]), terminal: harness.model)
        await desk.ledger.run()
        await desk.open()
        #expect(desk.chatReady)
        let model = harness.model
        #expect(await waitUntil { model.selectedTopicID == FinanceScene.topicID && model.messages.hasLoadedInitialPage })
        let view = FinanceWorkspace(desk: desk, terminal: harness.model, hire: nil)
            .environment(\.agentPhotoStore, AgentPhotoStore(keys: EmptyKeys()))
            .environment(\.agentAvatars, harness.model.avatars)
            .environment(\.colorScheme, .dark)
            .frame(height: 720)
        let host = ViewProbe.host(view, width: CGFloat(width))
        #expect(host.fittingSize.width == CGFloat(width))
        #expect(host.fittingSize.height == 720)
        if let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"] {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("finance-\(width).png"))
        }
        desk.close()
    }

    @Test func flexibleBudgetExcludesFixedInvestmentAndUnassignedAndRetainsDeficit() {
        let rows = [
            ["type": "allocation", "month": "2026-02", "living": "200", "allowance": "50",
             "living_used": "240", "allowance_used": "25", "fixed_used": "300",
             "investment_used": "500", "unassigned": "42"]
        ]
        let current = FinanceOverviewData(rows: rows, month: "2026-02")
        #expect(current.remaining == -15)
        #expect(FinanceOverviewData(rows: rows, month: "2026-03").remaining == nil)
    }

    @Test func projectionUsesEachBanksOwnLinkedCardsAndOnlySelectedMonthsInstallments() {
        let rows = [
            ["type": "account", "id": "a", "name": "예금", "kind": "bank", "balance": "100"],
            ["type": "account", "id": "b", "name": "통장", "kind": "bank", "balance": "300"],
            ["type": "account", "id": "x", "kind": "credit", "linked_id": "a"],
            ["type": "account", "id": "y", "kind": "credit", "linked_id": "a"],
            ["type": "account", "id": "z", "kind": "credit", "linked_id": "b"],
            ["type": "due", "account_id": "x", "date": "2026-02-01", "amount": "80"],
            ["type": "due", "account_id": "y", "date": "2026-02-02", "amount": "50"],
            ["type": "due", "account_id": "z", "date": "2026-02-02", "amount": "100"],
            ["type": "due", "account_id": "x", "date": "2026-03-01", "amount": "80"]
        ]
        let result = FinanceOverviewData(rows: rows, month: "2026-02")
        #expect(result.projections.map(\.name) == ["예금", "통장"])
        #expect(result.projections.map(\.balance) == [-30, 200])
    }
}
