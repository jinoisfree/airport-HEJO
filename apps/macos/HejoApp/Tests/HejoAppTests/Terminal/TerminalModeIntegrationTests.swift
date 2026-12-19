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

    @Test func connectionReplacementDiscardsOldDraftOverlayAndPendingLoad() async throws {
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
        await model.connectAndLoad()
        try #require(await waitUntil { model.lightHeadUnassigned })
        gate.open()
        await delayed?.value
        #expect(model.pluginClient?.connectionID != connection)
        #expect(model.drafts.isEmpty && model.readingPositions[topic] == nil)
        #expect(!model.lightReady && model.selectedTopicID == nil)
        #expect(model.presentation.returnSelection == nil && !model.navigation.showingSettings)
        try #require(model.switchTerminalMode())
        await h.waitReady()
        #expect(model.selectedTopicID == topic && model.draft.text.isEmpty)
        model.overlay = .newTopic
        model.setTopicStartText("연결을 바꾸면 전송할 수 없는 첫 글")
        await model.connectAndLoad()
        #expect(model.overlay == nil && model.topicStart == nil)
        #expect(h.server.sent("POST", "/topics/\(topic)/messages").isEmpty)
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
        #expect(model.draftHeadWarning != nil && model.newTopicHeadWarning != nil)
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
}
