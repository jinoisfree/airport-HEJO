import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 헤드 채팅 뒷면에 넣은 개발실 채팅(hosted). AC-12: 숨길 조작과 담당 설정 분리, AC-21: 가장 좁은 채팅 칸(448)의 배치.
@MainActor
@Suite(.serialized, .oneWindow) struct HostedStudioChatTests {
    typealias F = StudioFixture
    typealias Item = StudioDevTimelineItem

    static let narrow = TerminalColumnLayout.chatMinimum

    /// 발주까지 끝난 팀장 작업: 팀장 탭과 세션 탭들, 시작 선택 전의 흐름.
    static func leadJob(tabs: [[String: Any]] = StudioWorkspaceTabTests.threeTabs) -> StudioDevJob {
        F.amend(F.leadJob("L", title: "답 복사 버튼 추가", capabilities: F.leadCapabilities + ["archive", "tab_create", "complete"],
                          session: "ses-1"),
                archived: false, tabs: tabs)
    }

    /// 채팅 칸 하나만 실제 창에 띄운다. AI 개발실의 담당은 팀장(dev)이 아닌 helper로 정해 둔다.
    @MainActor
    final class Host {
        let window: NSWindow
        let settings: AgentSettingsModel
        let workspace: StudioWorkspaceModel
        let fake = FakeStudioSessionClient()
        private let host: NSView

        init(hosted: Bool, job: StudioDevJob = HostedStudioChatTests.leadJob(), width: CGFloat = HostedStudioChatTests.narrow,
             leadName: String? = nil, push: any PushReviewClient = FakePushReviewClient(),
             prepare: (FakeStudioSessionClient) async -> Void = { _ in }) async {
            if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
            let api = FakeSettingsAPI(configs: ["dev": FakeSettingsAPI.sampleConfig(), "helper": FakeSettingsAPI.sampleConfig()])
            if let leadName {
                api.agentListOverride = {
                    [SettingsAgentSummary(profile: "dev", displayName: leadName),
                     SettingsAgentSummary(profile: "helper", displayName: "Helper")]
                }
            }
            settings = AgentSettingsModel(api: api, confirmation: MockConfirmation())
            await settings.loadAgents()
            settings.studioAssignment.reconcile(serverID: "server-1", profiles: ["dev", "helper"], preferred: "helper")
            await fake.setJobs([job])
            await prepare(fake)
            workspace = StudioWorkspaceModel(client: fake)
            await workspace.configure(developer: "dev", server: "server-1")
            let view = StudioWorkspaceChat(model: settings, workspace: workspace, push: push, hire: nil,
                                           leadProfile: "dev", hosted: hosted)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, true)
            let hosting = NSHostingView(rootView: view)
            host = hosting
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 720),
                              styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = UUID().uuidString
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.makeKeyAndOrderFront(nil)
            let shown = await settle { self.has("studio.topic.completion") }
            if !shown { Issue.record("채팅 칸이 그려지지 않음") }
        }

        func close() { window.close() }

        var nodes: [StudioViewLabels.Node] { StudioViewLabels.nodes(window) }
        func has(_ identifier: String) -> Bool { nodes.contains { $0.identifier == identifier } }
        func frame(_ identifier: String) -> CGRect? {
            nodes.first { $0.identifier == identifier }.flatMap { StudioViewLabels.frame($0.element) }
        }

        @discardableResult
        func settle(_ condition: @MainActor () -> Bool) async -> Bool {
            for _ in 0..<200 {
                host.layoutSubtreeIfNeeded()
                if condition() { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            try? await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
            return condition()
        }
    }

    // MARK: AC-12 숨길 것과 남길 것

    @Test func hostedHidesOwnerControlsAndKeepsTheRest() async throws {
        let chat = await Host(hosted: true)
        defer { chat.close() }
        let nodes = chat.nodes
        #expect(!nodes.contains { $0.identifier == "studio.topic.archive" })
        // 담당 자리는 메뉴(바꾸기·팀장 고정)가 아니라 이름 글 하나다.
        #expect(nodes.filter { $0.identifier == "studio.developer" }.map(\.label) == [F.leadPerson.displayName])
        let push = nodes.filter { $0.identifier == "studio.push" }
        #expect(push.count == 1 && push.first?.enabled == true)
        for id in ["studio.tabs", "studio.tab.new", "studio.topic.completion", "composer.permission", "composer.send"] {
            #expect(nodes.contains { $0.identifier == id }, "\(id) 없음")
        }

        // 다른 탭에는 개발실처럼 Push가 없다.
        await chat.workspace.selectTab("s2")
        await chat.settle { !chat.has("studio.push") }
        #expect(!chat.has("studio.push") && chat.has("studio.tabs"))
    }

    @Test func hostedOffKeepsDevelopmentRoomControls() async throws {
        let chat = await Host(hosted: false)
        defer { chat.close() }
        let nodes = chat.nodes
        for id in ["studio.topic.archive", "studio.developer", "studio.push", "studio.tabs", "studio.topic.completion"] {
            #expect(nodes.contains { $0.identifier == id }, "\(id) 없음")
        }
        #expect(!nodes.contains { $0.identifier == "studio.developer" && $0.label == F.leadPerson.displayName })
        #expect(!nodes.contains { $0.identifier == "studio.developer.pinned" })     // 담당(helper)이 팀장이 아니다
        let plain = StudioWorkspaceChat(model: chat.settings, workspace: chat.workspace, push: FakePushReviewClient())
        #expect(!plain.hosted)
    }

    /// 시트가 떠 있는 동안에는 설정 화면이 열리지 않는다. 검토 창을 닫은 뒤에 연다.
    @Test func registrationOpensAfterTheReviewSheetCloses() async throws {
        let job = Self.leadJob()
        let review = StudioPushReview(job: job, push: PushFixtures.push(), enrollment: .notRegistered, serverID: "server-1")
        let chat = await Host(hosted: true, job: job, push: StaticPushClient(review: review))
        defer { chat.close() }
        var sheetWhenOpened: [Bool] = []
        chat.settings.openStudioDevices = { [weak window = chat.window] in sheetWhenOpened.append(window?.attachedSheet != nil) }
        chat.workspace.openPushReview()
        try #require(await waitUntil(timeout: .seconds(10)) { chat.has("studio.enrollment.open") })
        // 시험이 시트 창을 붙잡고 있으면 닫혀도 내용이 사라지지 않는다. 누르는 동안에만 갖는다.
        func press() async throws {
            let sheet = try #require(chat.window.attachedSheet)
            await RowInteraction.click(sheet, try #require(RowInteraction.find(chat.window, identifier: "studio.enrollment.open").first))
        }
        for _ in 0..<3 where chat.workspace.reviewing != nil {
            // 시트가 다 내려온 뒤 누른다.
            try await Task.sleep(for: .milliseconds(400))
            try await press()
            _ = await waitUntil(timeout: .seconds(3)) { chat.workspace.reviewing == nil }
        }
        #expect(await waitUntil(timeout: .seconds(10)) { !sheetWhenOpened.isEmpty })
        #expect(sheetWhenOpened == [false])
    }

    @Test func manyReasonsDoNotPushTheButtonsOutOfTheReviewSheet() async throws {
        let job = Self.leadJob(), reason = PushFixtures.object(try PushFixtures.reason("remote_moved"))
        let push = PushFixtures.push(approval: nil, conflicts: ["remote_moved"], reasons: Array(repeating: reason, count: 8))
        let review = StudioPushReview(job: job, push: push, enrollment: .ready, serverID: "server-1")
        let chat = await Host(hosted: true, job: job, push: StaticPushClient(review: review, delay: .milliseconds(800)))
        defer { chat.close() }
        chat.workspace.openPushReview()
        // 작은 창이 먼저 뜬 뒤 내용이 온다.
        try #require(await waitUntil(timeout: .seconds(10)) { chat.window.attachedSheet != nil })
        #expect(!chat.has("studio.push.copy"))
        try #require(await waitUntil(timeout: .seconds(10)) { chat.has("studio.push.copy") })
        try await Task.sleep(for: .milliseconds(400))
        let sheet = try #require(chat.window.attachedSheet)
        #expect((400...700).contains(sheet.frame.height), "\(sheet.frame)")
        for id in ["studio.push.close", "studio.push.approve"] {
            let button = try #require(RowInteraction.find(chat.window, identifier: id).first)
            #expect(sheet.frame.contains(button.frame), "\(id) \(button.frame) \(sheet.frame)")
        }
    }

    @Test(arguments: [true, false])
    func draftAndLeadSetupControlsAreOnlyInDevelopmentRoom(hosted: Bool) async throws {
        // 준비됐는데 팀장이 없는 응답이면 개발실은 고용을 권한다.
        let chat = await Host(hosted: hosted) { fake in
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { chat.close() }
        #expect(chat.workspace.leadSetup == .offer)
        #expect(chat.has("studio.lead.offer") == !hosted)
        #expect(chat.has("studio.lead.hire") == !hosted)

        chat.workspace.newProject()
        await chat.settle { chat.nodes.first { $0.identifier == "studio.topic.completion" }?.enabled == false }
        #expect(chat.has("studio.beneficiary") == !hosted)
        #expect(chat.has("studio.target") == !hosted)
    }

    // MARK: T-10 안내가 없는 화면(AC-2.4)

    /// 준비 상태가 없는 이전 서버와, 준비 상태와 관계없이 헤드 채팅 안의 화면에는 팀장 안내가 없다.
    @Test(arguments: [(false, nil), (true, nil), (true, "ready"), (true, "paseo_denied")] as [(Bool, String?)])
    func noLeadSetupForOldServerOrHosted(hosted: Bool, state: String?) async throws {
        let chat = await Host(hosted: hosted) { fake in
            await fake.setReadiness(state.map { F.readiness($0, guide: nil) })
        }
        defer { chat.close() }
        #expect(chat.workspace.leadSetup == (state == nil ? .hidden : .offer))
        #expect(!chat.nodes.contains { $0.identifier.hasPrefix("studio.lead.") })
    }

    // MARK: T-9 팀장 담당 표시(AC-2.3)

    /// 담당이 팀장일 때만 이름 옆에 핀과 "개발팀장" 글자가 선다. 헤드 채팅 안에서는 핀만 있다.
    @Test func leadMarkShowsWordOnlyForLeadInDevelopmentRoom() async throws {
        let word = ViewProbe.naturalWidth(of: Text("개발팀장").font(.caption))
        let width: CGFloat = 380
        let chat = await Host(hosted: false, width: width)
        defer { chat.close() }
        #expect(!chat.has("studio.developer.pinned"))                             // 담당(helper)이 팀장이 아니다
        chat.settings.studioAssignment.assign("dev")
        await chat.settle { chat.has("studio.developer.pinned") }
        #expect(chat.nodes.first { $0.identifier == "studio.developer.pinned" }?.label == "개발팀장 고정")
        #expect(try #require(chat.frame("studio.developer.pinned")).width > word)
        let left = chat.window.frame.minX
        _ = try expectRow(chat, ["studio.developer", "studio.developer.pinned", "studio.push"], left: left, right: left + width)
        chat.settings.studioAssignment.assign("helper")
        await chat.settle { !chat.has("studio.developer.pinned") }
        #expect(!chat.has("studio.developer.pinned"))

        let hosted = await Host(hosted: true)
        defer { hosted.close() }
        #expect(try #require(hosted.frame("studio.developer.pinned")).width < word)
    }

    /// 이름이 길어 글자 자리가 없으면 핀만 남고, Push는 제 크기로 칸 안에 있다.
    @Test func longLeadNameKeepsPinAndPushInside() async throws {
        let word = ViewProbe.naturalWidth(of: Text("개발팀장").font(.caption))
        let width: CGFloat = 380
        var pushWidths: [CGFloat] = []
        for (name, showsWord) in [("Dev", true), ("가나다라마바사아자차카타파하", false)] {
            let chat = await Host(hosted: false, width: width, leadName: name)
            defer { chat.close() }
            chat.settings.studioAssignment.assign("dev")
            await chat.settle { chat.has("studio.developer.pinned") }
            #expect((try #require(chat.frame("studio.developer.pinned")).width > word) == showsWord, "\(name)")
            let left = chat.window.frame.minX
            pushWidths.append(try expectRow(chat, ["studio.developer", "studio.developer.pinned", "studio.push"],
                                            left: left, right: left + width).width)
        }
        #expect(abs(pushWidths[0] - pushWidths[1]) < 0.5, "\(pushWidths)")
    }

    // MARK: AC-12 담당 설정과 분리

    @Test func leadNameComesFromLinkNotFromAssignment() async throws {
        let chat = await Host(hosted: true)
        defer { chat.close() }
        #expect(chat.settings.studioAssignment.profile == "helper")
        let name = try #require(chat.nodes.first { $0.identifier == "studio.developer" })
        #expect(name.label == F.leadPerson.displayName)
        #expect(chat.has("studio.developer.pinned"))
        #expect(!chat.nodes.contains { $0.label == "Helper" })

        chat.settings.studioAssignment.assign("dev")
        chat.settings.studioAssignment.assign("helper")
        await chat.settle { chat.has("studio.developer") }
        #expect(chat.nodes.first { $0.identifier == "studio.developer" }?.label == F.leadPerson.displayName)
    }

    @Test func leadNameFallsBackToProfile() async throws {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([Self.leadJob()])
        let model = StudioWorkspaceModel(client: fake)
        #expect(model.leadName("dev") == "dev")                                   // 아직 아무것도 받지 않았다
        await model.configure(developer: "dev", server: "server-1")
        #expect(model.leadName("dev") == F.leadPerson.displayName)                // 작업에 실린 팀장
        #expect(model.leadName("other") == "other")
        model.agents = F.agents
        #expect(model.leadName("dev") == "개발자")                                 // 직원 목록이 먼저다
    }

    /// 팀장 고정이 성공하면 개발실은 담당을 새 팀장으로 옮긴다. 헤드 채팅 안에서는 옮기지 않는다.
    @Test(arguments: [true, false])
    func assignmentMovesOnlyInDevelopmentRoom(hosted: Bool) async throws {
        let chat = await Host(hosted: hosted) { fake in
            await fake.scriptLead(.success(F.leadPerson))
            await fake.script("message", .success(Self.leadJob()))
        }
        defer { chat.close() }
        let before = chat.settings.studioAssignment
        chat.workspace.agents = F.agents
        chat.workspace.text = "진행 상황 알려 줘"
        await chat.workspace.send()
        #expect(await chat.fake.count("message") == 1)
        await chat.workspace.selectTab("s2")
        await chat.workspace.selectTab(StudioWorkspaceModel.leadTabID)
        #expect(chat.settings.studioAssignment.generation == before.generation)

        _ = await chat.workspace.confirmPin("dev")
        #expect(chat.workspace.pinned?.lead == F.leadPerson)
        await chat.settle { hosted || chat.settings.studioAssignment.profile == "dev" }
        #expect(chat.settings.studioAssignment.profile == (hosted ? "helper" : "dev"))
        #expect((chat.settings.studioAssignment.generation == before.generation) == hosted)
    }

    // MARK: AC-21 가장 좁은 채팅 칸

    /// 제안한 너비보다 넓게 답하면 줄일 수 없는 내용이 넘친다는 뜻이다(`ViewProbe.reportedSize`).
    @Test func narrowColumnDoesNotOverflow() async throws {
        let long = String(repeating: "아주 긴 세션 제목 ", count: 6)
        for tabs in [StudioWorkspaceTabTests.threeTabs, [F.tab("m", title: long, main: true), F.tab("s2", title: long, state: "running")]] {
            let fake = FakeStudioSessionClient()
            await fake.setJobs([Self.leadJob(tabs: tabs)])
            let workspace = StudioWorkspaceModel(client: fake)
            await workspace.configure(developer: "dev", server: "server-1")
            workspace.agents = [SettingsAgentSummary(profile: "dev", displayName: long)]
            let settings = AgentSettingsModel(api: FakeSettingsAPI(), confirmation: MockConfirmation())
            let chat = StudioWorkspaceChat(model: settings, workspace: workspace, push: FakePushReviewClient(), hire: nil,
                                           leadProfile: "dev", hosted: true)
            #expect(ViewProbe.reportedSize(of: chat, proposedWidth: Self.narrow, height: 720).width <= Self.narrow + 0.5)
            // 기록 안쪽(좌우 여백 14)의 시작 선택 카드.
            let job = try #require(workspace.selectedJob)
            let card = StudioFlowStartCard(job: job, actions: workspace)
            let inner = Self.narrow - 28
            #expect(ViewProbe.reportedSize(of: card, proposedWidth: inner, height: 900).width <= inner + 0.5)
        }
    }

    @Test func narrowColumnKeepsControlsInsideAndApart() async throws {
        let job = Self.leadJob()
        let chat = await Host(hosted: true, job: job) { fake in
            await fake.scriptStatus("L", .success(F.richStatus(job, [
                Item(seq: 1, kind: "card", actor: "system", summary: "시작 선택", card: F.card("mode-picker"))
            ])))
        }
        defer { chat.close() }
        await chat.settle { chat.has("studio.flow.start.begin") }
        let left = chat.window.frame.minX, right = left + Self.narrow

        // 시작 선택 카드의 상자와 칩이 모두 칸 안에 있다.
        let start = chat.nodes.filter { $0.identifier.hasPrefix("studio.flow.start") }
        for id in ["studio.flow.start.method.solo", "studio.flow.start.method.cross", "studio.flow.start.begin"] {
            #expect(start.contains { $0.identifier == id }, "\(id) 없음")
        }
        for node in start {
            guard let frame = StudioViewLabels.frame(node.element), frame.width > 0 else { continue }
            #expect(frame.minX >= left - 0.5 && frame.maxX <= right + 0.5, "\(node.identifier) \(frame)")
        }

        // 탭 줄: 탭들과 새 탭 버튼, 그 오른쪽에 Push. 팀장 이름은 그 윗줄이다.
        let tabs = ["studio.tab." + StudioWorkspaceModel.leadTabID, "studio.tab.m", "studio.tab.s2", "studio.tab.s3", "studio.tab.new"]
        let push = try expectRow(chat, tabs + ["studio.push"], left: left, right: right)
        let name = try #require(chat.frame("studio.developer"))
        #expect(name.maxY <= push.minY + 0.5, "이름 \(name) / Push \(push)")

        // 입력창 아랫줄: 첨부·모델·추론·받는 쪽·사용량·보내기.
        _ = try expectRow(chat, ["composer.attach", "composer.model", "composer.reasoning", "composer.permission",
                                 "composer.context", "composer.send"], left: left, right: right)
    }

    /// 왼쪽부터 차례로 겹치지 않고 칸 안에 있는지 보고 마지막 것의 자리를 돌려준다.
    private func expectRow(_ chat: Host, _ identifiers: [String], left: CGFloat, right: CGFloat) throws -> CGRect {
        var last = CGRect(x: left, y: 0, width: 0, height: 0)
        for id in identifiers {
            let frame = try #require(chat.frame(id), "\(id) 없음")
            #expect(frame.width > 0 && frame.minX >= last.maxX - 0.5, "\(id) \(frame) / 앞 \(last)")
            last = frame
        }
        #expect(last.maxX <= right + 0.5, "\(last)")
        return last
    }
}
