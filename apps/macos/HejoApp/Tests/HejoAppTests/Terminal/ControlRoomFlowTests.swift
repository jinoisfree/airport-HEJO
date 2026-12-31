// head-control-room(앱): 관제실(헤드 전용 내장 프로젝트, 계약 V7.6)을 일반 채팅 모델(`TerminalModel`)이 고르는 경로.
// 기대값의 원본은 docs/changes/head-control-room/brainstorm.md와 docs/api-contract.md 5절 `Head.project_id`·6절 **관제실**이다.
// 모의 서버(`MockHejoServer`)에 실제로 나간 요청과 모델 값만 본다. 실제 키체인·`~/.hermes`·서버를 쓰지 않는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 관제실 장면: `GET /head`가 알리는 관제실(`proj_twr`, `kind: head`, 헤드 default가 유일한 구성원)과 그 주제 하나.
enum ControlRoomScene {
    static let projectID = "proj_twr"
    static let topicID = "topic_twr"

    /// `keepsSpace`: 헤드를 해제했지만 관제실 행은 남은 상태(해제 뒤에도 `project_id`가 온다, 예시 head-put-clear).
    static func head(assigned: Bool = true, keepsSpace: Bool = false) -> String {
        let profile = assigned ? "default" : ""
        let project = assigned || keepsSpace ? "\"\(projectID)\"" : "null"
        return #"{"profile":"\#(profile)","memory_profile":"","revision":\#(assigned ? 1 : 0),"tool":"ready","memory":{"items":3,"queued":0,"failed":0,"last_summary_at":null,"last_consolidated_at":null,"gen":1,"paused":false,"pause_reason":null},"project_id":\#(project)}"#
    }

    static let project: String = {
        let base = Fixture.project(projectID, "관제실", lead: "default", members: [Fixture.member("default", "Hermes", role: "head")], topics: 1)
        return #"{"kind":"head","# + base.dropFirst()
    }()

    /// 해제 뒤 남은 관제실(담당·구성원 없음).
    static let clearedProject: String = {
        let base = Fixture.project(projectID, "관제실", lead: nil, members: [], topics: 1)
        return #"{"kind":"head","# + base.dropFirst()
    }()

    static func install(_ server: MockHejoServer, assigned: Bool = true, keepsSpace: Bool = false) {
        server.plugin("GET", "/head", .ok(head(assigned: assigned, keepsSpace: keepsSpace)))
        server.plugin("GET", "/projects/\(projectID)", .ok(assigned ? project : clearedProject))
        server.plugin("GET", "/projects/\(projectID)/topics", .ok(Fixture.page(
            [Fixture.topic(topicID, project: projectID, title: "오늘 할 일", no: 1, recipient: "default")],
            counts: #"{"all":1,"active":0,"done":1}"#)))
        server.plugin("GET", "/topics/\(topicID)/messages", .ok(Fixture.page([])))
        server.plugin("GET", "/topics/\(topicID)", .ok(Fixture.topic(topicID, project: projectID, title: "오늘 할 일", no: 1, recipient: "default")))
    }
}

@MainActor
@Suite("관제실 선택 흐름(head-control-room)")
struct ControlRoomFlowTests {
    private func twoTopics(user: String = "user_example_1") async -> TerminalHarness {
        let room = ControlRoomScene.projectID
        let first = Fixture.topic("newer", project: room, title: "최근", no: 2)
        let earlier = Fixture.topic(ControlRoomScene.topicID, project: room, title: "이전", no: 1)
        return await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            FinanceScene.install(server)
            server.route("GET", "/api/auth/me", .ok(#"{"user_id":"\#(user)"}"#))
            server.plugin("GET", "/projects/\(room)/topics", .ok(Fixture.page([first, earlier])))
            server.plugin("GET", "/topics/newer/messages", .ok(Fixture.page([])))
            server.plugin("GET", "/topics/newer", .ok(first))
        }
    }

    @Test("관제실 칸·바로가기·금융·라이트 복귀와 명시한 대화의 우선순위")
    func returnsToLastHeadTopic() async throws {
        let h = await twoTopics()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.installPresentation(settings: PetSettings(defaults: h.settings))
        m.presentation.onSwitch = { _ in true }
        try #require(await m.enterHead())
        try #require(await waitUntil { m.selectedTopicID == "newer" })
        m.selectTopic(ControlRoomScene.topicID)
        m.selectProject("proj_b")
        await m.openControlRoom()
        try #require(await waitUntil { m.selectedTopicID != nil })
        #expect(m.selectedTopicID == ControlRoomScene.topicID)
        m.selectProject("proj_a")
        await m.perform(.chat)
        #expect(await waitUntil { m.selectedTopicID == ControlRoomScene.topicID })
        try #require(await m.enterFinance(projectID: FinanceScene.projectID))
        m.leaveFinance()
        #expect(await waitUntil { m.selectedTopicID == ControlRoomScene.topicID })
        m.selectProject("proj_a")
        try #require(await waitUntil { m.selectedTopicID != nil })
        try #require(m.switchTerminalMode())
        #expect(await waitUntil { m.lightReady && m.selectedTopicID == ControlRoomScene.topicID })
        try #require(m.switchTerminalMode())
        #expect(m.selectedProjectID == "proj_a")
        try #require(await m.enterHead(topic: "newer"))
        #expect(m.selectedTopicID == "newer")
        #expect(await waitUntil { m.topics.hasLoadedInitialPage })
        #expect(m.selectedTopicID == "newer")
    }

    @Test("첫 쪽 밖 주제의 보관·접근 거부를 확인하고, 늦은 목록이 알림을 덮지 않는다")
    func verifiesUnlistedHeadTopic() async throws {
        let h = await twoTopics()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let room = ControlRoomScene.projectID
        let path = "/projects/\(room)/topics"
        let id = ControlRoomScene.topicID
        try #require(await m.enterHead())
        try #require(await waitUntil { m.selectedTopicID == "newer" })
        m.selectTopic(id)
        m.selectProject("proj_a")
        let first = Fixture.topic("newer", project: room, title: "최근", no: 2)
        h.server.plugin("GET", path, .ok(Fixture.page([first], after: "next")))
        try #require(await m.enterHead())
        #expect(await waitUntil { m.selectedTopicID == id })
        m.selectProject("proj_a")
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        try #require(await m.enterHead())
        try #require(await m.openTopic(id: "newer"))
        gate.open()
        try #require(await waitUntil { m.topics.hasLoadedInitialPage })
        #expect(m.selectedTopicID == "newer")
        let archived = Fixture.topic(id, project: room, title: "보관", no: 1, archived: true)
        for reply in [MockReply.ok(archived), .error(403, code: "forbidden")] {
            h.server.plugin("GET", "/topics/\(id)", .ok(Fixture.topic(id, project: room, title: "이전", no: 1)))
            try #require(await m.openTopic(id: id))
            m.selectProject("proj_a")
            h.server.plugin("GET", "/topics/\(id)", reply)
            try #require(await m.enterHead())
            #expect(await waitUntil { m.selectedTopicID == "newer" })
        }
    }

    @Test("새 창은 같은 사용자만 복원하고 시크릿·삭제된 주제를 건너뛴다")
    func reopensForSameAccount() async throws {
        let h = await twoTopics()
        defer { h.model.shutdown(); h.cleanup() }
        try #require(await h.model.enterHead())
        try #require(await waitUntil { h.model.selectedTopicID == "newer" })
        h.model.selectTopic(ControlRoomScene.topicID)
        let prefs = h.settings.dictionaryRepresentation().filter { $0.key.hasPrefix("hejo.controlRoom.") }
        for user in ["user_example_2", "user_example_1"] {
            let next = await twoTopics(user: user)
            defer { next.model.shutdown(); next.cleanup() }
            for (key, value) in prefs { next.settings.set(value, forKey: key) }
            try #require(await next.model.enterHead())
            try #require(await waitUntil { next.model.selectedTopicID != nil })
            #expect(next.model.selectedTopicID == (user == "user_example_1" ? ControlRoomScene.topicID : "newer"))
        }
        let room = ControlRoomScene.projectID
        let first = Fixture.topic("newer", project: room, title: "최근", no: 2)
        let secret = #"{"secret":true,"# + Fixture.topic("hidden", project: room, title: "비공개", no: 3).dropFirst()
        h.server.plugin("GET", "/projects/\(room)/topics", .ok(Fixture.page([first, secret])))
        h.server.plugin("GET", "/topics/hidden/messages", .ok(Fixture.page([])))
        h.model.selectProject("proj_a")
        try #require(await h.model.enterHead())
        #expect(await waitUntil { h.model.selectedTopicID == "newer" })
        h.model.selectTopic("hidden")
        h.model.selectProject("proj_a")
        try #require(await h.model.enterHead())
        #expect(await waitUntil { h.model.selectedTopicID == "newer" })
    }

    @Test("연결하면 헤드와 관제실을 읽고, 관제실은 GATES 목록에 나오지 않는다")
    func loadsHeadAndHidesSpace() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.headProject != nil })
        #expect(model.head?.isAssigned == true && model.head?.projectID == ControlRoomScene.projectID)
        #expect(model.headProject?.kind == .head)
        #expect(!model.visibleProjects.contains { $0.id == ControlRoomScene.projectID })
        #expect(model.selectedProjectID == "proj_a", "처음 자동 선택은 일반 프로젝트")
    }

    @Test("관제실을 열면 관제실을 고르고 TWR로 표시하며, 게이트를 고르면 빠져나온다")
    func entersAndLeaves() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        model.openHeadMemory()
        #expect(model.navigation.showingSettings && context.navigation.selected == .headMemory)
        #expect(await model.enterHead())
        #expect(!model.navigation.showingSettings, "관제실을 열면 기록부는 닫힌다")
        #expect(model.isHeadSelected && model.selectedProject?.id == ControlRoomScene.projectID)
        #expect(model.gateLabel(of: ControlRoomScene.projectID) == "TWR")
        #expect(model.gateLabel(of: "proj_a") == "G1")
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        model.selectProject("proj_b")
        #expect(!model.isHeadSelected && model.selectedProjectID == "proj_b")
    }

    @Test("헤드가 지정되지 않았으면 관제실을 열지 못하고 선택은 그대로다")
    func unassignedHeadDoesNotEnter() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.head != nil })
        #expect(model.headProject == nil)
        #expect(await model.enterHead() == false)
        #expect(model.selectedProjectID == "proj_a" && !model.isHeadSelected)
    }

    @Test("환승 띠의 원래 대화: 관제실 주제면 관제실로, 다른 주제면 그 프로젝트로 간다")
    func routeOriginNavigates() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.headProject != nil })
        await model.openRouteOrigin(MessageRoute(headProfile: "default", originTopicID: ControlRoomScene.topicID, originMessageID: "msg_1"))
        #expect(model.isHeadSelected)
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        await model.openRouteOrigin(MessageRoute(headProfile: "default", originTopicID: "topic_z", originMessageID: "msg_2"))
        #expect(model.selectedProjectID == "proj_b")
        #expect(await waitUntil { model.selectedTopicID == "topic_z" })
    }

    @Test("헤드를 해제해 관제실만 남았으면 우클릭·환승 띠로 읽기 전용으로 열리고, 칸 누르기는 관제실 설정으로 간다")
    func clearedHeadOpensLeftoverSpaceReadOnly() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false, keepsSpace: true) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        #expect(await waitUntil { model.headProject != nil }, "해제 뒤에도 관제실 행은 알고 있다")
        #expect(model.head?.isAssigned == false)

        await model.openControlRoom()  // 칸 누르기: 헤드가 없으면 설정
        #expect(model.navigation.showingSettings && context.navigation.selected == .controlRoom && !model.isHeadSelected)
        model.navigation.showChat()

        await model.perform(.chat)  // 우클릭 '관제실 대화': 지난 대화를 읽기 전용으로
        #expect(model.isHeadSelected && model.isHeadSpaceReadOnly)
        #expect(await waitUntil { model.selectedTopicID == ControlRoomScene.topicID })
        model.setDraftText("헤드 없이 보내 보기")
        #expect(!model.canSendDraft, "받을 헤드가 없으니 보내지 않는다")
        #expect(CenterView.headerLine(model.headProject!) == "헤드가 지정되지 않았어요 · 지난 대화만 볼 수 있어요")

        model.selectProject("proj_b")
        #expect(!model.isHeadSpaceReadOnly)
        await model.openRouteOrigin(MessageRoute(headProfile: "default", originTopicID: ControlRoomScene.topicID, originMessageID: "msg_1"))
        #expect(model.isHeadSelected && model.isHeadSpaceReadOnly, "환승 띠의 원래 대화도 읽기 전용으로 연다")
    }

    // MARK: 관제실 칸 누르기·우클릭·숨기기(REQ-TWR-02 AC-04~06, T-APP-03~05)

    @Test("칸 누르기: 헤드 미지정이면 관제실 설정을 열고 선택은 그대로다")
    func boxOpensSettingsWhenUnassigned() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        #expect(await waitUntil { model.head != nil })
        await model.openControlRoom()
        #expect(model.navigation.showingSettings && context.navigation.selected == .controlRoom)
        #expect(model.selectedProjectID == "proj_a" && !model.isHeadSelected)
    }

    @Test("기록부 상세의 출처: 설정(기록부 탭)을 닫고 그 주제 채팅을 보인다. 읽지 못하면 기록부에 남는다")
    func memorySourceClosesSettings() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        #expect(await waitUntil { model.headProject != nil })
        for (topic, project) in [("topic_z", "proj_b"), (ControlRoomScene.topicID, ControlRoomScene.projectID)] {
            model.openHeadMemory()
            #expect(model.navigation.showingSettings && context.navigation.selected == .headMemory)
            #expect(await model.openTopic(id: topic))
            #expect(!model.navigation.showingSettings && model.selectedProjectID == project)
            #expect(await waitUntil { model.selectedTopicID == topic })
        }
        model.openHeadMemory()
        harness.server.plugin("GET", "/topics/topic_z", .error(404, code: "not_found"))
        #expect(await model.openTopic(id: "topic_z") == false)
        #expect(model.navigation.showingSettings && context.navigation.selected == .headMemory)
    }

    @Test("관제실 머리줄과 기록부 화면에 옛 열기·닫기 버튼이 없다")
    func oldMemoryButtonsAreGone() throws {
        #expect(try !SourceFiles.terminalView("CenterView.swift").contains("controlRoom.memory"))
        #expect(try !SourceFiles.terminalView("HeadMemory/HeadMemoryPanel.swift").contains("headMemory.close"))
    }

    @Test("칸 누르기: 갈 곳이 대화면 관제실, 기록부면 관제 기록부(설정 변경 알림으로 바로 바뀐다)")
    func boxFollowsClickTarget() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        #expect(await waitUntil { model.head?.isAssigned == true })
        #expect(model.controlRoomClickTarget == .chat, "기본은 관제실 대화")
        await model.openControlRoom()
        #expect(model.isHeadSelected && !model.navigation.showingSettings)
        harness.change(ControlRoomPreferences.clickTargetKey, to: ControlRoomClickTarget.memory.rawValue)
        #expect(model.controlRoomClickTarget == .memory)
        await model.openControlRoom()
        #expect(model.navigation.showingSettings && context.navigation.selected == .headMemory)
    }

    @Test("칸 우클릭: 네 항목이 각각 관제실·기록부·관제실 설정·펫 탭의 칸 설정으로 간다")
    func contextMenuItems() async {
        #expect(ControlRoomMenuItem.allCases.map(\.title) == ["관제실 대화", "관제 기록부", "관제실 설정…", "칸 화면 설정…"])
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let context = navigationFixture(defaults)
        model.navigation.context = context
        #expect(await waitUntil { model.headProject != nil })
        await model.perform(.memory)
        #expect(model.navigation.showingSettings && context.navigation.selected == .headMemory && !model.isHeadSelected)
        await model.perform(.chat)
        #expect(model.isHeadSelected && !model.navigation.showingSettings)
        await model.perform(.settings)
        #expect(model.navigation.showingSettings && context.navigation.selected == .controlRoom)
        model.navigation.showChat()
        await model.perform(.boxSettings)
        #expect(model.navigation.showingSettings && context.navigation.selected == .pet && context.navigation.target == .controlRoomBox)
    }

    @Test("칸 숨기기: 기본은 보이고, 펫 탭에서 끄면 알림을 받자마자 숨고 다시 켜면 보인다")
    func visibilityFollowsSettings() async {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(model.controlRoomVisible)
        harness.change(ControlRoomPreferences.visibleKey, to: false)
        #expect(!model.controlRoomVisible)
        harness.change(ControlRoomPreferences.visibleKey, to: true)
        #expect(model.controlRoomVisible)
    }

    // MARK: 관제실 머리줄·환승 띠(REQ-TWR-03 AC-02, REQ-TWR-04 AC-02, T-APP-09·11)

    @Test("관제실 머리줄: 헤드 이름과 안내, 미지정 문구, 구성원은 고정. 일반 프로젝트는 설명·담당 그대로")
    func headerLineAndFixedCrew() async throws {
        let harness = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.headProject != nil })
        let space = try #require(model.headProject)
        #expect(CenterView.headerLine(space) == "헤드 Hermes · 모든 게이트의 대화를 기억해요")
        #expect(CenterView.hasFixedCrew(space))
        let cleared = #"{"kind":"head","# + Fixture.project("proj_twr", "관제실", lead: nil, members: [], topics: 1).dropFirst()
        let unassigned = try JSONDecoder().decode(Project.self, from: Data(cleared.utf8))
        #expect(CenterView.headerLine(unassigned) == "헤드가 지정되지 않았어요 · 지난 대화만 볼 수 있어요")
        let general = try #require(model.projects.items.first)
        #expect(!CenterView.hasFixedCrew(general))
        #expect(CenterView.headerLine(general) == "담당 Atlas")
    }

    @Test("환승 띠: route가 있는 사용자 글에만 붙는다")
    func ribbonOnlyOnRoutedUserMessages() throws {
        func decode(_ json: String) throws -> Message { try JSONDecoder().decode(Message.self, from: Data(json.utf8)) }
        let route = #","route":{"head_profile":"default","origin_topic_id":"topic_twr","origin_message_id":"msg_1"}}"#
        let routedUser = try decode(String(Fixture.message("msg_r", seq: 1, user: true, text: "연결한 글").dropLast()) + route)
        let plainUser = try decode(Fixture.message("msg_u", seq: 2, user: true, text: "그냥 글"))
        let agent = try decode(String(Fixture.message("msg_a", seq: 3, text: "답").dropLast()) + route)
        #expect(RouteRibbon.route(for: routedUser)?.originTopicID == "topic_twr")
        #expect(RouteRibbon.route(for: plainUser) == nil)
        #expect(RouteRibbon.route(for: agent) == nil)
    }
}
