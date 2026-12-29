import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("전체와 라이트 사이의 선택과 전송 경계")
@MainActor
struct TerminalModeIntegrationTests {
    private func prepare(_ harness: TerminalHarness) -> TerminalModel {
        let model = harness.model
        model.installPresentation(settings: PetSettings(defaults: harness.settings))
        model.presentation.onSwitch = { _ in true }
        return model
    }

    @Test func t8_returnToEmployeeWithoutSharingDraft() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let initialProject = try #require(model.selectedProjectID)
        let initial = try #require(model.selectedTopicID)
        h.server.plugin("POST", "/topics/\(initial)/attachments", .created(
            #"{"id":"att_a","name":"a.png","mime":"image/png","size":1,"kind":"image"}"#))
        model.setDraftText("직원에게만")
        await model.attach([PendingFile(name: "a.png", mime: "image/png", data: Data([1]))])
        #expect(model.draft.uploadedAttachmentIDs == ["att_a"])
        await model.perform(.switchTerminalMode)
        #expect(model.presentation.mode == .light)
        #expect(!model.lightReady)
        #expect(await waitUntil { model.lightReady && model.selectedTopic?.id == ControlRoomScene.topicID })
        #expect(model.draft.text.isEmpty && model.draft.attachments.isEmpty)
        model.setDraftText("헤드에게만")
        #expect(model.switchTerminalMode())
        #expect(model.selectedProjectID == initialProject)
        #expect(model.selectedTopicID == initial)
        #expect(model.draft.text == "직원에게만")
        #expect(model.draft.uploadedAttachmentIDs == ["att_a"])
        #expect(model.switchTerminalMode())
        #expect(await waitUntil { model.lightReady && model.selectedTopic?.id == ControlRoomScene.topicID })
        #expect(model.draft.text == "헤드에게만")
        #expect(model.ensureFullMode())
        #expect(PetSettings(defaults: h.settings).lastTerminalMode == .light)
        model.presentation.onHide?()
        model.presentation.onWillShow?()
        #expect(model.presentation.mode == .light)
    }

    @Test func queuedActionsBelongToTheScreenThatScheduledThem() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let topic = try #require(model.selectedTopicID)
        var closed = false
        model.closeHandler = { closed = true }
        model.setDraftText("직원 초안")
        model.submit(.setDraftText("이전 화면의 입력"))
        model.submit(.sendDraft(.queue))
        // 예약 작업이 실행되기 전에 닫았다 다시 연다. 모드와 주제 ID는 동일하다.
        model.presentation.onHide?()
        model.presentation.onWillShow?()
        model.submit(.closeTerminal)
        try #require(await waitUntil { closed })
        #expect(model.draft.text == "직원 초안")
        #expect(h.server.sent("POST", "/topics/\(topic)/messages").isEmpty)

        model.submit(.switchTerminalMode)
        model.submit(.switchTerminalMode)
        try #require(await waitUntil { model.lightReady && model.selectedTopic != nil })
        #expect(model.presentation.mode == .light && model.draft.text.isEmpty)
        closed = false
        model.submit(.switchTerminalMode)
        model.presentation.onHide?()
        model.submit(.closeTerminal)
        try #require(await waitUntil { closed })
        #expect(model.presentation.mode == .light && !model.lightReady)
        #expect(PetSettings(defaults: h.settings).lastTerminalMode == .light)
    }

    @Test func t9_pinIsLocalToLight() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        var applied: [Bool] = []
        model.presentation.onPin = { applied.append($0) }
        model.toggleLightPin()
        #expect(applied.isEmpty)
        #expect(model.switchTerminalMode())
        _ = await model.perform(.toggleLightPin)
        #expect(applied == [true])
        #expect(PetSettings(defaults: h.settings).lightPinned)
        model.toggleLightPin()
        #expect(applied == [true, false])
    }

    @Test func failedOrInterruptedSwitchDoesNotCommit() async {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let initial = model.selectedTopicID
        let state = model.presentation
        var rollbacks = 0
        for interrupted in [true, false] {
            state.onSwitch = { [weak state] _ in
                state?.onRollback = { rollbacks += 1 }
                if interrupted { state?.cancelSwitch() }
                return interrupted
            }
            #expect(!model.switchTerminalMode())
            #expect(state.mode == .full)
            #expect(!state.switching)
            #expect(model.selectedTopicID == initial)
            #expect(PetSettings(defaults: h.settings).lastTerminalMode == .full)
        }
        #expect(rollbacks == 2)
    }

    @Test func missingHeadDoesNotOpenSettingsOrSendToEmployee() async {
        let h = await TerminalHarness.make { ControlRoomScene.install($0, assigned: false) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let previous = model.selectedTopicID
        model.setDraftText("저장된 초안")
        #expect(model.switchTerminalMode())
        #expect(await waitUntil { model.lightHeadFailure != nil })
        #expect(!model.lightReady)
        #expect(!model.navigation.showingSettings)
        #expect(await model.sendDraft() == false)
        #expect(model.presentation.mode == .light)
        #expect(PetSettings(defaults: h.settings).lastTerminalMode == .light)
        ControlRoomScene.install(h.server)
        model.retryLightHead()
        #expect(await waitUntil { model.lightReady })
        #expect(model.switchTerminalMode())
        #expect(model.selectedTopicID == previous)
        #expect(model.draft.text == "저장된 초안")
    }

    @Test func keepsSettingsTabWhenHeadProjectCannotBeLoaded() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let context = navigationFixture(h.settings)
        model.navigation.context = context
        model.navigation.openSettings(.agents, target: .studioDevelopment)
        let topic = model.selectedTopicID
        h.server.plugin("GET", "/projects/" + ControlRoomScene.projectID, .error(404, code: "not_found"))
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightHeadFailure != nil })
        #expect(!model.lightReady && model.navigation.showingSettings)
        #expect(context.navigation.selected == .agents)
        ControlRoomScene.install(h.server)
        model.retryLightHead()
        try #require(await waitUntil { model.lightReady })
        try #require(model.switchTerminalMode())
        #expect(model.navigation.showingSettings && context.navigation.selected == .agents)
        #expect(model.selectedTopicID == topic)
    }

    @Test("다시 이어진 서버의 DB 번호가 같으면 쓰던 것과 보던 자리가 남고, 다르면 비워진다", arguments: [true, false])
    func reconnectKeepsWorkOnlyOnTheSameServer(same: Bool) async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        try #require(await waitUntil { model.headProject != nil })
        let topic = try #require(model.selectedTopicID)
        let connection = try #require(model.pluginClient?.connectionID)
        let path = "/projects/" + ControlRoomScene.projectID
        let previous = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        model.setDraftText("이전 연결의 초안")
        model.readingPositions[topic] = .init(id: "msg_old", seq: 2, fraction: 0.25)
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { h.server.sent("GET", path).count > previous })
        let delayed = model.presentation.headLoad
        ControlRoomScene.install(h.server, assigned: false)
        if !same { h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: "b2"))) }
        await model.connectAndLoad()
        try #require(await waitUntil { model.lightHeadUnassigned })
        gate.open()
        await delayed?.value
        #expect(model.pluginClient?.connectionID != connection)
        #expect(model.drafts[topic]?.text == (same ? "이전 연결의 초안" : nil))
        #expect((model.readingPositions[topic] != nil) == same)
        #expect(!model.lightReady && model.selectedTopicID == nil)
        #expect(model.presentation.returnSelection?.topicID == (same ? topic : nil) && !model.navigation.showingSettings)
        try #require(model.switchTerminalMode())
        await h.waitReady()
        #expect(model.selectedTopicID == topic && model.draft.text == (same ? "이전 연결의 초안" : ""))
        model.overlay = .newTopic
        model.setTopicStartText("새 주제의 첫 글")
        model.artifactScreen.create.text = "쓰던 만들기 부탁"
        if !same { h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: "c3"))) }
        await model.connectAndLoad()
        #expect(model.overlay == (same ? .newTopic : nil) && model.topicStart?.text == (same ? "새 주제의 첫 글" : nil))
        #expect(model.artifactScreen.create.text == (same ? "쓰던 만들기 부탁" : "") && model.topicStartWarning == nil)
        #expect(h.server.sent("POST", "/topics/\(topic)/messages").isEmpty)
    }

    /// 쓰던 것을 비워야 하는 두 경우.
    enum Leaving: CaseIterable { case otherServer, signOut }

    @Test("서버가 바뀌거나 연결을 해제하면 쓰던 글·첨부·기다리던 보내기가 새 연결로 가지 않는다", arguments: Leaving.allCases)
    func workNeverLeaksIntoTheNextConnection(leaving: Leaving) async throws {
        let messages = "/topics/topic_a/messages", attachments = "/topics/topic_a/attachments"
        let h = await TerminalHarness.make { server in
            server.plugin("POST", messages, .created(Fixture.sendResult(
                message: Fixture.message("msg_late", seq: 3, user: true, text: "보내던 글"),
                deliveries: [Fixture.delivery("dlv_late", message: "msg_late", state: "queued")])))
            server.plugin("POST", attachments, .created(#"{"id":"att_1","name":"a.png","mime":"image/png","size":1,"kind":"image"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let sending = h.server.gate("POST", messages), uploading = h.server.gate("POST", attachments)
        defer { sending.open(); uploading.open() }
        model.setDraftText("보내던 글")
        let first = Task { await model.sendDraft() }
        try #require(await waitUntil { h.server.sent("POST", messages).count == 1 })
        model.setDraftText("기다리던 글")
        let second = Task { await model.sendDraft() }
        try #require(await waitUntil { model.chatRows.filter(\.isLocal).count == 2 })
        model.setDraftText("쓰던 글")
        let upload = Task {
            await model.attach(["a.png", "b.png"].map { PendingFile(name: $0, mime: "image/png", data: Data([1])) })
        }
        try #require(await waitUntil { h.server.sent("POST", attachments).count == 1 })

        switch leaving {
        case .otherServer: h.server.plugin("GET", "/health", .ok(Fixture.health(epoch: "b2")))
        case .signOut: model.shutdown()
        }
        await model.connectAndLoad()
        await h.waitReady()
        sending.open()
        uploading.open()
        #expect(await first.value == false)
        #expect(await second.value == false)
        await upload.value
        #expect(model.selectedTopicID == "topic_a" && model.drafts.isEmpty && model.notice == nil)
        #expect(!model.chatRows.contains { $0.isLocal })
        // 같은 서버에 다시 로그인했다면 이미 저장된 글은 그 대화의 글이라 보여도 된다.
        if leaving == .otherServer { #expect(!model.chatRows.contains { $0.message.id == "msg_late" }) }
        #expect(h.server.sent("POST", messages).count == 1 && h.server.sent("POST", attachments).count == 1)
    }

    @Test("보내는 중에 같은 서버로 다시 이어져도 글은 한 번씩만 남고 첨부도 끝까지 붙는다")
    func reconnectWhileSendingKeepsEachMessageOnce() async throws {
        let messages = "/topics/topic_a/messages", attachments = "/topics/topic_a/attachments"
        let stored = [Fixture.message("msg_1", seq: 3, user: true, text: "글 1"), Fixture.message("msg_2", seq: 4, user: true, text: "글 2")]
        let h = await TerminalHarness.make { server in
            server.plugin("POST", messages) { request in
                let index = request.json["text"] == .string("글 1") ? 0 : 1
                return .created(Fixture.sendResult(
                    message: stored[index], deliveries: [Fixture.delivery("dlv_\(index)", message: "msg_\(index + 1)", state: "queued")]))
            }
            server.plugin("POST", attachments) { request in
                guard case .string(let name)? = request.json["name"] else { return .error(400, code: "invalid_request") }
                return .created(#"{"id":"att_\#(name)","name":"\#(name)","mime":"image/png","size":1,"kind":"image"}"#)
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let sending = h.server.gate("POST", messages), uploading = h.server.gate("POST", attachments)
        defer { sending.open(); uploading.open() }
        model.setDraftText("글 1")
        let first = Task { await model.sendDraft() }
        try #require(await waitUntil { h.server.sent("POST", messages).count == 1 })
        model.setDraftText("글 2")
        let second = Task { await model.sendDraft() }
        try #require(await waitUntil { model.chatRows.filter(\.isLocal).count == 2 })
        model.setDraftText("쓰던 글")
        let upload = Task {
            await model.attach(["a.png", "b.png"].map { PendingFile(name: $0, mime: "image/png", data: Data([1])) })
        }
        try #require(await waitUntil { h.server.sent("POST", attachments).count == 1 })

        // 첫 글은 서버에 저장됐지만 답을 받기 전에 다시 이어진다.
        h.server.plugin("GET", messages, .ok(Fixture.page([stored[0]])))
        await model.connectAndLoad()
        await h.waitReady()
        #expect(model.draft.text == "쓰던 글" && model.draft.hasUploading)
        sending.open()
        uploading.open()
        #expect(await first.value)
        #expect(await second.value)
        await upload.value
        #expect(h.server.sent("POST", messages).map { $0.json["text"] } == [.string("글 1"), .string("글 2")])
        #expect(await waitUntil { model.chatRows.map(\.message.id) == ["msg_1", "msg_2"] })
        #expect(model.draft.text == "쓰던 글" && model.draft.uploadedAttachmentIDs == ["att_a.png", "att_b.png"])
    }

    @Test("새 주제 카드를 열어 둔 채 다시 이어지면 쓰던 글이 보던 프로젝트로 간다", arguments: ["proj_b", ControlRoomScene.projectID])
    func newTopicGoesWhereItWasWritten(project: String) async throws {
        let path = "/projects/\(project)/topics/start"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("POST", path, .created(
                #"{"topic":\#(Fixture.topic("topic_new", project: project, title: "새 주제", no: 9)),"message":\#(Fixture.message("msg_new", topic: "topic_new", seq: 1, user: true, text: "첫 글")),"deliveries":[],"recipient_rule":"lead"}"#))
            server.plugin("GET", "/topics/topic_new/messages", .ok(Fixture.page([])))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        if project == ControlRoomScene.projectID { #expect(await model.enterHead()) } else { model.selectProject(project) }
        try #require(await waitUntil { model.selectedTopicID != nil && model.topics.hasLoadedInitialPage })
        model.overlay = .newTopic
        model.setTopicStartText(project == "proj_b" ? "@nova 첫 글" : "첫 글")
        h.server.route("GET", "/api/status", .failure(.cannotConnectToHost))
        model.waitBeforePendingRetry = { _ in await Task.yield() }
        await model.connectAndLoad()
        #expect(!model.phase.isConnected && model.selectedProjectID == nil && model.topicStart?.hasContent == true)
        #expect(await model.sendTopicStart() != nil, "이어지기 전에는 보내지 않는다")
        Fixture.installStandard(h.server)
        ControlRoomScene.install(h.server)
        try #require(await waitUntil { model.phase.isConnected && model.selectedProjectID == project && model.canSendTopicStart })
        #expect(await model.sendTopicStart() == nil)
        #expect(h.server.writes.map(\.pluginPath) == [path])
        #expect(model.selectedTopicID == "topic_new")
    }

    @Test("새 로그인 쿠키를 받은 뒤 끊겼다 이어져도 새 쿠키로 요청하고 쓰던 글이 남는다(C-02·C-03)")
    func reconnectUsesTheNewCookieAndKeepsTheDraft() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        #expect(h.server.requests.last?.cookie == "hermes_session_at=tok_example_1")
        h.server.plugin("GET", "/topics/topic_b/messages", .jsonWithHeaders(
            200, Fixture.page([]), ["set-cookie": "hermes_session_at=tok_example_2; Path=/; HttpOnly"]))
        model.selectTopic("topic_b")
        try #require(await waitUntil { model.messages.hasLoadedInitialPage })
        model.setDraftText("쓰던 글")

        h.server.route("GET", "/api/status", .failure(.cannotConnectToHost))
        model.waitBeforePendingRetry = { _ in await Task.yield() }
        await model.connectAndLoad()
        #expect(!model.phase.isConnected)
        let before = h.server.requests.count
        Fixture.installStandard(h.server)
        try #require(await waitUntil { model.phase.isConnected && model.selectedTopicID == "topic_b" && model.messages.hasLoadedInitialPage })
        let cookies = Set(h.server.requests.dropFirst(before).filter { $0.path.hasPrefix(MockHejoServer.mount) }.map(\.cookie))
        #expect(cookies == ["hermes_session_at=tok_example_2"])
        #expect(model.draft.text == "쓰던 글")
    }

    @Test("새 주제 카드를 쓰다 끊겨도 연결 설정을 열 수 있고, 다시 이어지면 쓰던 글이 그대로 있다")
    func hiddenCardDoesNotBlockTheConnectionSettings() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        try #require(await waitUntil { model.headProject != nil })
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady })
        model.overlay = .newTopic
        model.setTopicStartText("첫 글")
        #expect(!model.ensureFullMode(), "보이는 카드는 창 전환으로 덮지 않는다")

        h.server.route("GET", "/api/status", .failure(.cannotConnectToHost))
        model.waitBeforePendingRetry = { _ in await Task.yield() }
        await model.connectAndLoad()
        #expect(!model.phase.isConnected)
        #expect(model.ensureFullMode())
        Fixture.installStandard(h.server)
        ControlRoomScene.install(h.server)
        try #require(await waitUntil { model.phase.isConnected })
        #expect(model.overlay == .newTopic && model.topicStart?.text == "첫 글")
    }

    @Test("보던 프로젝트가 서버에서 사라졌으면 다시 이어진 뒤 첫 프로젝트로 간다")
    func missingProjectFallsBackToTheFirst() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        model.selectProject("proj_b")
        try #require(await waitUntil { model.selectedTopicID == "topic_z" })
        h.server.plugin("GET", "/projects", .ok(Fixture.page([Fixture.project("proj_a", "랜딩 페이지")])))
        h.server.plugin("GET", "/projects/proj_b", .error(404, code: "project_not_found"))
        h.server.plugin("GET", "/projects/proj_b/topics", .error(404, code: "project_not_found"))
        await model.connectAndLoad()
        #expect(await waitUntil { model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_a" })
        #expect(h.server.sent("GET", "/projects/proj_b").count == 1)
    }

    @Test("가계부를 보다 끊기면 다시 이어진 뒤 가계부에 들어가기 전 자리로 간다")
    func reconnectFromFinanceReturnsToTheGeneralPlace() async throws {
        let h = await TerminalHarness.make { FinanceScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        model.selectTopic("topic_b")
        #expect(await model.enterFinance(projectID: FinanceScene.projectID))
        try #require(await waitUntil { model.isFinanceSelected && model.selectedTopicID == FinanceScene.topicID })
        await model.connectAndLoad()
        await h.waitReady()
        #expect(model.selectedProjectID == "proj_a" && model.selectedTopicID == "topic_b")
    }

    @Test("가계부에서 쓰던 새 주제는 다시 이어진 뒤 일반 프로젝트로 보내지 않고, 가계부로 돌아가면 이어서 보낸다")
    func financeNewTopicIsNotSentToTheGeneralProject() async throws {
        let h = await TerminalHarness.make { FinanceScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        #expect(await model.enterFinance(projectID: FinanceScene.projectID))
        try #require(await waitUntil { model.isFinanceSelected && model.selectedTopicID == FinanceScene.topicID })
        model.overlay = .newTopic
        model.setTopicStartText("이번 달 내역을 정리해 줘")
        #expect(model.canSendTopicStart)
        await model.connectAndLoad()
        await h.waitReady()
        #expect(model.selectedProjectID == "proj_a" && model.topicStart?.text == "이번 달 내역을 정리해 줘")
        #expect(!model.canSendTopicStart)
        #expect(await model.sendTopicStart() == TopicStartText.otherProject)
        #expect(!h.server.writes.contains { $0.path.hasSuffix("/topics/start") })
        #expect(await model.enterFinance(projectID: FinanceScene.projectID))
        #expect(model.topicStartWarning == nil && model.canSendTopicStart)
    }

    @Test func oldRetryCannotPopulateANewConnectionsDraft() async throws {
        let path = "/deliveries/dlv_previous/retry"
        let h = await TerminalHarness.make { server in
            server.plugin("POST", path, .created(Fixture.sendResult(
                message: Fixture.message("msg_previous", seq: 1, user: true, text: "이전 계정"),
                deliveries: [Fixture.delivery("dlv_old", message: "msg_previous", state: "queued")], rule: "retry")))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let topic = try #require(model.selectedTopicID)
        let gate = h.server.gate("POST", path)
        defer { gate.open() }
        let retry = Task { await model.retryDelivery(deliveryID: "dlv_previous") }
        try #require(await waitUntil { h.server.sent("POST", path).count == 1 })
        await model.connectAndLoad()
        await h.waitReady()
        try #require(model.selectedTopicID == topic)
        model.setDraftText("새 계정")
        gate.open()
        #expect(await retry.value == false)
        #expect(!model.retriedDeliveries.contains("dlv_previous"))
        #expect(model.draft.text == "새 계정" && model.draft.deliveries.isEmpty)
    }

    @Test func pendingEmployeeUploadFinishesInTheOriginalDraft() async throws {
        let path = "/topics/topic_a/attachments"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("POST", path, .created(#"{"id":"original_chip","name":"first.png","mime":"image/png","size":1,"kind":"image"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        try #require(model.selectedTopicID == "topic_a")
        let gate = h.server.gate("POST", path)
        defer { gate.open() }
        let upload = Task { await model.attach([PendingFile(name: "first.png", mime: "image/png", data: Data([1]))]) }
        try #require(await waitUntil { h.server.sent("POST", path).count == 1 })
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == ControlRoomScene.topicID })
        model.setDraftText("헤드 초안")
        gate.open()
        await upload.value
        #expect(model.draft.text == "헤드 초안" && model.draft.attachments.isEmpty)
        #expect(h.server.sent("POST", "/topics/\(ControlRoomScene.topicID)/attachments").isEmpty)
        try #require(model.switchTerminalMode())
        #expect(model.selectedTopicID == "topic_a" && model.draft.uploadedAttachmentIDs == ["original_chip"])
    }

    @Test func clearingHeadDuringLookupKeepsTheLateResultFromEnablingInput() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        try #require(await waitUntil { model.headProject != nil })
        let path = "/projects/" + ControlRoomScene.projectID
        let count = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { h.server.sent("GET", path).count > count })
        let staleLoad = model.presentation.headLoad
        ControlRoomScene.install(h.server, assigned: false, keepsSpace: true)
        model.retryLightHead()
        try #require(await waitUntil { model.lightHeadUnassigned })
        gate.open()
        await staleLoad?.value
        #expect(!model.lightReady && !model.canSendDraft && model.head?.isAssigned == false)
        #expect(!model.navigation.showingSettings && model.presentation.mode == .light)
        #expect(h.server.writes.isEmpty)
    }

    @Test func changedHeadCannotReceiveOldDraftWithoutAnExplicitMention() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let id = ControlRoomScene.topicID
        let project = ControlRoomScene.projectID
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopic?.id == id })
        model.setDraftText("이전 담당자에게")
        model.startLightTopic()
        model.setTopicStartText("첫 요청 초안")
        model.presentation.onHide?()
        h.server.plugin("GET", "/head", .ok(ControlRoomScene.head().replacingOccurrences(of: "default", with: "next")))
        h.server.plugin("GET", "/projects/\(project)", .ok(
            ControlRoomScene.project.replacingOccurrences(of: "default", with: "next")))
        h.server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
            Fixture.topic(id, project: project, title: "담당 변경", no: 1, recipient: "next")
        ])))
        model.presentation.onWillShow?()
        try #require(await waitUntil { model.lightReady && model.composerRecipient.primaryProfile == "next" })
        #expect(model.draftHeadWarning != nil && model.topicStartWarning != nil)
        #expect(!model.canSendDraft && !model.canSendTopicStart)
        #expect(await model.sendDraft() == false)
        #expect(await model.sendTopicStart() != nil)
        #expect(h.server.writes.isEmpty)
        model.setTopicStartText("@next 첫 요청 초안")
        #expect(model.canSendTopicStart)
        model.overlay = nil
        #expect(model.draft.text == "이전 담당자에게")
        model.setDraftText("@next 변경된 업무")
        #expect(model.draftHeadWarning == nil && model.canSendDraft)
    }

    @Test func onlyPetCanRespondToItsOwnNoticeAfterHidingLight() async throws {
        let path = "/pending/pet_request/respond"
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pet_request", topic: "topic_a")])))
            server.plugin("POST", path, .ok(#"{"id":"pet_request","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        try #require(await waitUntil { model.pending.items.count == 1 })
        let employee = try #require(model.pending.items.first)
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == ControlRoomScene.topicID })
        await model.perform(.respondApproval(employee, .allowOnce))
        model.presentation.onHide?()
        await model.perform(.respondApproval(employee, .allowOnce))
        #expect(h.server.sent("POST", path).isEmpty)
        #expect(await TerminalModelPetActions(model: model).respond(pendingID: employee.id, choice: .deny))
        #expect(h.server.sent("POST", path).map(\.json) == [["choice": .string("deny")]])
        #expect(model.pending.items.isEmpty)
    }

    @Test func fullConnectionSettingsOpensTheRequestedTabWithoutChangingPreference() async throws {
        let h = await TerminalHarness.make(credential: nil, ready: false)
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let context = navigationFixture(h.settings)
        model.navigation.context = context
        try #require(await waitUntil { model.phase != .connecting })
        try #require(model.switchTerminalMode())
        #expect(model.presentation.mode == .light && !model.lightReady)
        model.openFullForSettings()
        #expect(model.presentation.mode == .full && model.navigation.showingSettings)
        #expect(context.navigation.selected == .connection)
        #expect(PetSettings(defaults: h.settings).lastTerminalMode == .light)
    }

    @Test func lateProjectResponseDoesNotReplaceFullSelection() async {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        #expect(await waitUntil { model.headProject != nil })
        let path = "/projects/" + ControlRoomScene.projectID
        let count = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        let previous = model.selectedTopicID
        #expect(model.switchTerminalMode())
        #expect(await waitUntil { h.server.sent("GET", path).count > count })
        let old = model.presentation.headLoad
        #expect(model.switchTerminalMode())
        gate.open()
        await old?.value
        #expect(model.presentation.mode == .full)
        #expect(model.selectedTopicID == previous)
        #expect(!model.lightReady)
    }

    @Test("빈 프로젝트 목록이 늦게 와도 먼저 고른 주제가 남는다")
    func lateEmptyProjectListKeepsTheChosenTopic() async throws {
        var late: MockGate?
        let h = await TerminalHarness.make(ready: false) { server in
            server.plugin("GET", "/projects", .ok(Fixture.page([])))
            late = server.gate("GET", "/projects")
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = prepare(h)
        let gate = try #require(late)
        // 프로젝트 목록을 기다리는 동안 주제를 먼저 고른다(펫 알림으로 여는 주제가 이 순서다).
        try #require(await waitUntil { h.server.sent("GET", "/projects").count == 1 })
        model.selectTopic("topic_a")
        try #require(await waitUntil { model.messages.items.count == 2 })
        gate.open()
        try #require(await waitUntil { model.projects.hasLoadedInitialPage })
        #expect(model.projects.items.isEmpty && model.selectedProjectID == nil)
        #expect(model.selectedTopicID == "topic_a")
        #expect(model.messages.items.count == 2)
    }
}
