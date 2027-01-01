import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor struct HubRefreshTests {
    private func item(_ stamp: String = "t") throws -> HubItem {
        let json = #"{"server_id":"demo","agent_id":"a","state":"waiting","name":"개발","permissions":2,"questions":0,"updated_at":"\#(stamp)"}"#
        return try JSONDecoder().decode(HubItem.self, from: Data(json.utf8))
    }

    private func page(_ detail: String = #"{"name":"Bash","input":{"command":"date"}}"#) throws -> String {
        let questions = ["first", "next"].map { id -> [String: Any] in
            ["id": id, "fingerprint": id, "kind": "tool", "title": "도구", "detail": detail,
             "masked": false, "blocked": "", "questions": [],
             "actions": [["id": "accept", "label": "허용", "behavior": "allow"]]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["state":"connected", "questions":questions, "timeline":[]])
        return String(decoding: data, as: UTF8.self)
    }

    @Test func refreshKeepsPageAndClearsOnlyReadError() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let details = HubDetails(), a = try item(), b = try item("new")
        h.server.plugin("POST", "/studio/jobs", .error(503, code: "hermes_unavailable"))
        await details.read(a, client: client)
        #expect(details.notices[a.id] != nil && details.canRetry(a))
        h.server.plugin("POST", "/studio/jobs", .ok(try page()))
        await details.read(a, client: client)
        #expect(details.notices[a.id] == nil && !details.canRetry(a))
        #expect(details.page(b)?.questions.count == 2)
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"disconnected","questions":[],"timeline":[]}"#))
        await details.read(b, client: client)
        h.server.plugin("POST", "/studio/jobs", .ok(try page()))
        await details.read(b, client: client)
        #expect(details.page(b)?.state == "connected")
        #expect(h.server.sent("POST", "/studio/jobs").count == 4)
    }

    @Test func forbiddenDropsCachedHubPage() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let details = HubDetails(), a = try item()
        h.server.plugin("POST", "/studio/jobs", .ok(try page()))
        await details.read(a, client: client)
        #expect(details.page(a) != nil)
        h.server.plugin("POST", "/studio/jobs", .error(403, code: "forbidden"))
        await details.read(a, client: client, force: true)
        #expect(details.page(a) == nil && details.notices[a.id] != nil)
    }

    @Test func nextApprovalCannotReceiveSecondClick() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let details = HubDetails(), a = try item()
        h.server.plugin("POST", "/studio/jobs", .ok(try page()))
        await details.read(a, client: client)
        let cards = try #require(details.page(a)?.questions)
        h.server.plugin("POST", "/studio/jobs") { request in
            if request.json["command"] == .string("hub_answer") { return .ok(#"{"state":"accepted"}"#) }
            return .ok(#"{"state":"connected","questions":[],"timeline":[]}"#)
        }
        details.answer(cards[1], item: a, client: client, action: "accept")
        #expect(details.busy(cards[0]))
        try await Task.sleep(for: .milliseconds(600))
        #expect(details.result(cards[1])?.contains("전달했어요") == true)
        #expect(details.page(a)?.questions.count == 2)
        details.answer(cards[0], item: a, client: client, action: "accept")
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.server.sent("POST", "/studio/jobs").filter { $0.json["command"] == .string("hub_answer") }.count == 1)
        try #require(await waitUntil { details.placement != nil })
        details.pressing = { true }
        let unlock = Task { await details.placed() }
        try await Task.sleep(for: .milliseconds(1100))
        #expect(details.busy(cards[0]))
        details.pressing = { false }
        await unlock.value
        #expect(!details.busy(cards[0]))
        #expect(details.busy(cards[1]))
    }

    @Test func monitorShowsActionInsteadOfJSON() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub(), a = try item()
        let plain = try JSONDecoder().decode(HubDetail.self, from: Data(try page().utf8))
        let card = try #require(plain.questions.first)
        #expect(HubPermission(card).body == "Bash\n명령  date")
        for (detail, expected) in [
            (#"{"name":"Bash","input":{"command":"date\npwd"}}"#, "Bash\ndate\npwd"),
            (#"{"name":"Edit","input":{"file_path":"sample.txt"}}"#, "Edit\nsample.txt"),
            (#"{"name":"WebFetch","input":{"url":"https://example.com"}}"#, "WebFetch\nhttps://example.com"),
            (#"{"name":"Codex","detail":{"path":"example.swift"}}"#, "Codex\nexample.swift"),
            (#"{"name":"Bash","input":{"command":"a\u202eb"}}"#, "Bash\na⟦U+202E⟧b"),
            ("원문", "도구\n원문")
        ] {
            h.server.plugin("POST", "/studio/jobs", .ok(try page(detail)))
            await hub.details.read(a, client: client, force: true)
            #expect(hub.lastUpdate(a) == expected)
        }
    }
}

extension HubRefreshTests {
    @Test func unsupportedListIsNotAnOutage() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        h.server.plugin("POST", "/studio/jobs", .error(422, code: "invalid_value"))
        let hub = DevHub()
        let task = Task { await hub.watch { try await client.hubList() } }
        defer { task.cancel() }
        #expect(await waitUntil { hub.notice != "연결 확인 중" })
        #expect(hub.notice.contains("지원"))
    }
}

extension HubRefreshTests {
    @Test func reopenKeepsUnsentWorkOnlyForSameSessionAndRequest() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        func open() -> DevHub { DevHubView(model: h.model, client: client, close: {}).hub }
        let a = try item()
        let first = open()
        first.selected = a.id
        first.draft = "남겨"
        let second = open()
        second.selected = a.id
        #expect(second.draft == "남겨")
        #expect(h.model.hubWork.hasUnsentWork)
        second.draft = ""
        #expect(!h.model.hubWork.hasUnsentWork)
        let original = try page().replacingOccurrences(of: "tool", with: "question")
        h.server.plugin("POST", "/studio/jobs", .ok(original))
        await second.details.read(a, client: client)
        let request = try #require(second.details.page(a)?.questions.first)
        let key = HubAnswerKey(a, request)
        let field = second.details.value("순서", for: key)
        field.wrappedValue = "최근 순"
        let prior = try #require(second.details.page(a)?.questions.last)
        second.details.showing([HubAnswerKey(a, prior)])
        #expect(second.details.placement == nil)
        second.details.showing([key])
        #expect(second.details.busy(request))
        #expect(field.wrappedValue == "최근 순")
        #expect(open().work.answers[key]?["순서"] == "최근 순")
        #expect(h.model.hubWork.hasUnsentWork)
        h.server.plugin("POST", "/studio/jobs", .error(503, code: "hermes_unavailable"))
        await second.details.read(a, client: client, force: true)
        #expect(second.work.answers[key] != nil)
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"connected","questions":[],"timeline":[]}"#))
        await second.details.read(a, client: client, force: true)
        #expect(!h.model.hubWork.hasUnsentWork)
        second.draft = "남겨"
        h.model.shutdown()
        #expect(!h.model.hubWork.hasUnsentWork)
    }
}

extension HubRefreshTests {
    @Test func heldHeadRequestDoesNotUndoManualTurn() {
        let flip = DevFlipModel()
        flip.sync(topicID: "hub", paired: true)
        flip.follow(requests: ["first"], held: true, reduceMotion: true) {}
        flip.flip(reduceMotion: true) {}
        flip.follow(requests: ["first"], held: false, reduceMotion: true) {}
        #expect(flip.state.side == .dev)
        flip.follow(requests: ["first", "new"], held: false, reduceMotion: true) {}
        #expect(flip.state.side == .tower)
    }
}

extension HubRefreshTests {
    @Test func choosingAnotherMonitorWhileEditingKeepsDevelopmentSide() throws {
        let hub = DevHub()
        let flip = hub.flip
        flip.sync(topicID: "hub", paired: true)
        flip.flip(reduceMotion: true) {}
        hub.selected = "demo/a"
        hub.draft = "남겨"
        flip.follow(requests: ["pending"], held: !hub.draft.isEmpty, reduceMotion: true) {}
        hub.choose("demo/b", headRequests: ["pending"])
        let list = #"{"state":"connected","items":[{"server_id":"demo","agent_id":"b","state":"running","name":"개발","permissions":0,"questions":0,"updated_at":"new"}]}"#
        hub.apply(try JSONDecoder().decode(HubList.self, from: Data(list.utf8)))
        #expect(hub.current?.id == "demo/b")
        flip.follow(requests: ["pending"], held: !hub.draft.isEmpty, reduceMotion: true) {}
        #expect(flip.state.side == .dev)
        #expect(hub.draft.isEmpty)
        hub.selected = "demo/a"
        #expect(hub.draft == "남겨")
        flip.follow(requests: ["pending", "later"], held: false, reduceMotion: true) {}
        #expect(flip.state.side == .tower)
    }
}

extension HubRefreshTests {
    @Test func placementTracksOrderedRequestsOnly() throws {
        let a = try item()
        let response = try JSONDecoder().decode(HubDetail.self, from: Data(try page().utf8))
        let keys = response.questions.map { HubAnswerKey(a, $0) }
        let details = HubDetails()
        details.showing([keys[0]])
        #expect(details.placement == nil)
        details.showing(keys)
        let appended = try #require(details.placement)
        details.showing([])
        details.showing(keys)
        #expect(details.placement == appended)
        details.showing(Array(keys.reversed()))
        #expect(details.placement != appended)
    }
}
