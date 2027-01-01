import HejoCore
import Testing
@testable import HejoApp

@Suite("관제실 후속 주제") @MainActor
struct TopicContinuationTests {
    private func room() async -> TerminalHarness {
        await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/topics/next/messages", .ok(Fixture.page([])))
        }
    }

    private func emit(_ h: TerminalHarness, id: String, source: String = ControlRoomScene.topicID) {
        let base = Fixture.topic(id, project: ControlRoomScene.projectID, title: "이어가기", no: 2)
        let json = #"{"continued_from":"\#(source)","# + base.dropFirst()
        h.server.emit("topic.updated", id: "create-\(id)", data:
            #"{"topic":\#(json),"previous_status":null,"reason":"created","takeoff":false}"#)
    }

    @Test("후속 대화 조회나 관제실 갱신을 기다리는 중 직접 고른 대화와 초안을 유지한다",
          arguments: ["/topics/next", "/head"])
    func manualSelectionWhileOpening(_ path: String) async throws {
        let h = await room()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let roomID = ControlRoomScene.projectID
        let other = Fixture.topic("other", project: roomID, title: "직접 선택", no: 3)
        h.server.plugin("GET", "/topics/next", .ok(Fixture.topic("next", project: roomID, title: "이어가기", no: 2)))
        h.server.plugin("GET", "/topics/other", .ok(other))
        h.server.plugin("GET", "/topics/other/messages", .ok(Fixture.page([])))
        try #require(await model.enterHead())
        try #require(await waitUntil { model.selectedTopic?.id == ControlRoomScene.topicID })
        let before = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        let opening = Task { await model.openTopic(id: "next") }
        try #require(await waitUntil { h.server.sent("GET", path).count > before })
        model.selectTopic("other")
        model.setDraftText("다른 대화에 쓰던 글")
        gate.open()
        let opened = await opening.value
        #expect(!opened)
        #expect(model.selectedTopicID == "other")
        #expect(model.draft.text == "다른 대화에 쓰던 글")
    }

    @Test("화면에 보이는 원본에서만 이어지고, 원본으로 돌아와도 재생 이벤트는 넘긴다")
    func onlyOnce() async throws {
        let h = await room()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(await model.enterHead())
        try #require(await waitUntil { model.selectedTopic?.id == ControlRoomScene.topicID })
        let card = DevFlipModel()
        defer { withExtendedLifetime(card) {} }
        model.visibleTower = card
        emit(h, id: "next")
        try #require(await waitUntil { model.selectedTopicID == "next" })
        model.selectTopic(ControlRoomScene.topicID)
        emit(h, id: "next")
        emit(h, id: "other", source: "unrelated")
        try #require(await waitUntil { model.takeoff.knownStatus["other"] != nil })
        #expect(model.selectedTopicID == ControlRoomScene.topicID)
    }

    @Test("숨은 창과 설정 화면, 입력 중인 초안은 유지한다")
    func otherScreensAndDraft() async throws {
        let h = await room()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(await model.enterHead())
        try #require(await waitUntil { model.selectedTopic?.id == ControlRoomScene.topicID })
        emit(h, id: "hidden")
        try #require(await waitUntil { model.takeoff.knownStatus["hidden"] != nil })
        #expect(model.selectedTopicID == ControlRoomScene.topicID)
        let card = DevFlipModel()
        defer { withExtendedLifetime(card) {} }
        model.visibleTower = card
        model.navigation.show(.settings)
        emit(h, id: "covered")
        try #require(await waitUntil { model.takeoff.knownStatus["covered"] != nil })
        #expect(model.selectedTopicID == ControlRoomScene.topicID)
        model.navigation.showChat()
        model.setDraftText("쓰던 글")
        emit(h, id: "draft")
        try #require(await waitUntil { model.takeoff.knownStatus["draft"] != nil })
        #expect(model.selectedTopicID == ControlRoomScene.topicID)
        #expect(model.draft.text == "쓰던 글")
    }
}
