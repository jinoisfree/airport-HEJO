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

    private func listJSON(_ ids: [String]) -> String {
        let rows = ids.map { id in
            #"{"server_id":"demo","agent_id":"\#(id)","state":"waiting","name":"같은 이름","permissions":2,"questions":0,"updated_at":"t"}"#
        }.joined(separator: ",")
        return #"{"state":"connected","items":[\#(rows)]}"#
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
    @Test(arguments: ["hub_detail", "hub_message", "hub_answer"], [401, 403])
    func anyAuthorizationDenialInvalidatesOldRowsHistoryAndResponses(command: String, status: Int) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let snapshot = try JSONDecoder().decode(HubList.self, from: Data(listJSON(["a", "b"]).utf8))
        hub.apply(snapshot)
        let a = try #require(hub.items.first)
        let b = try #require(hub.items.last)
        let detail = try page()
        h.server.plugin("POST", "/studio/jobs", .ok(detail))
        await hub.details.read(a, client: client)
        let card = try #require(hub.details.page(a)?.questions.first)
        hub.work.history = [a.id: ["앞선 접수 A"], b.id: ["앞선 접수 B"]]

        hub.selected = b.id
        hub.draft = "늦게 접수될 지시"
        let beforeDenial = h.server.gate("POST", "/studio/jobs")
        defer { beforeDenial.open() }
        let staleList = listJSON(["a"])
        h.server.plugin("POST", "/studio/jobs") { request in
            request.json["command"] == .string("hub_list") ? .ok(staleList) : .ok(#"{"state":"accepted"}"#)
        }
        let lateSend = try #require(hub.send(client))
        let oldWatch = Task { await hub.watch { try await client.hubList() } }
        try #require(await waitUntil { h.server.sent("POST", "/studio/jobs").count == 3 })

        h.server.gate("POST", "/studio/jobs").open()
        h.server.plugin("POST", "/studio/jobs") { request in
            request.json["command"] == .string(command) ? .error(status, code: "denied") : .ok(detail)
        }
        hub.selected = a.id
        hub.draft = "권한이 돌아오면 보낼 지시"
        switch command {
        case "hub_detail": await hub.details.read(a, client: client, force: true)
        case "hub_message":
            let denied = try #require(hub.send(client))
            await denied.value
        default:
            hub.details.answer(card, item: a, client: client, action: "accept")
            try #require(await waitUntil { !hub.work.answering })
        }
        #expect(hub.items.isEmpty && hub.waiting.isEmpty && !hub.complete)
        #expect(hub.details.page(a) == nil && hub.work.history.isEmpty && !hub.canSend)
        #expect(hub.send(client) == nil)
        hub.details.answer(card, item: a, client: client, action: "accept")
        #expect(h.server.sent("POST", "/studio/jobs").count == 4)

        hub.apply(snapshot)
        #expect(hub.items.count == 2 && hub.messages.isEmpty && hub.canSend)
        beforeDenial.open()
        await lateSend.value
        await oldWatch.value
        #expect(hub.items.count == 2 && hub.work.history.isEmpty)
        #expect(hub.draft == "권한이 돌아오면 보낼 지시")
        hub.selected = b.id
        #expect(hub.draft == "늦게 접수될 지시" && hub.messages.isEmpty)
    }

    @Test(arguments: [400, 404, 422]) func legacyDetailFailureKeepsListedGeneralMessaging(_ status: Int) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        hub.apply(try JSONDecoder().decode(HubList.self, from: Data(listJSON(["a"]).utf8)))
        let item = try #require(hub.items.first)
        hub.selected = item.id
        hub.draft = "일반 지시"
        h.server.plugin("POST", "/studio/jobs") { request in
            request.json["command"] == .string("hub_detail") ? .error(status, code: "unsupported") : .ok(#"{"state":"accepted"}"#)
        }
        await hub.details.read(item, client: client)
        #expect(hub.details.page(item) == nil && hub.current == item && hub.canSend)
        let sent = try #require(hub.send(client))
        await sent.value
        #expect(hub.messages.count == 1 && hub.draft.isEmpty)
        let commands = h.server.sent("POST", "/studio/jobs").compactMap { $0.json["command"]?.stringValue }
        #expect(commands == ["hub_detail", "hub_message"])
    }

    @Test func removingAndRelistingTheSameTargetDoesNotAcceptItsOldDelivery() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        func list(_ ids: [String]) throws -> HubList {
            try JSONDecoder().decode(HubList.self, from: Data(listJSON(ids).utf8))
        }
        let both = try list(["a", "b"])
        hub.apply(both)
        hub.selected = "demo/a"
        hub.draft = "쓰던 지시"
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"accepted"}"#))
        let gate = h.server.gate("POST", "/studio/jobs")
        defer { gate.open() }
        let oldSend = try #require(hub.send(client))
        try #require(await waitUntil { h.server.sent("POST", "/studio/jobs").count == 1 })

        hub.apply(try list(["b"]))
        #expect(hub.current == nil && !hub.canSend)
        hub.apply(both)
        #expect(hub.current?.id == "demo/a")
        gate.open()
        await oldSend.value

        #expect(hub.draft == "쓰던 지시" && hub.messages.isEmpty && hub.canSend)
        #expect(h.server.sent("POST", "/studio/jobs").count == 1)
    }

    // 일시 단절과 일부만 읽은 목록은 제거 확인이 아니다. 보낸 지시의 결과는 원래 대상에 남는다.
    @Test(arguments: ["disconnected", "recovered", "partial"])
    func aTransientListGapRecordsTheSentInstruction(mode: String) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        func list(_ ids: [String], skipped: Int = 0) throws -> HubList {
            let json = listJSON(ids).dropLast() + #","skipped":\#(skipped)}"#
            return try JSONDecoder().decode(HubList.self, from: Data(json.utf8))
        }
        let both = try list(["a", "b"])
        hub.apply(both)
        hub.selected = "demo/a"
        hub.draft = "보낸 지시"
        h.server.plugin("POST", "/studio/jobs", .ok(#"{"state":"accepted"}"#))
        let gate = h.server.gate("POST", "/studio/jobs")
        defer { gate.open() }
        let send = try #require(hub.send(client))
        try #require(await waitUntil { h.server.sent("POST", "/studio/jobs").count == 1 })

        if mode == "partial" { hub.apply(try list(["b"], skipped: 1)) }
        else { hub.apply(nil) }
        #expect(!hub.canSend)
        if mode != "disconnected" { hub.apply(both) }
        gate.open()
        await send.value
        hub.apply(both)

        #expect(hub.messages == ["보낸 지시\n접수됨"])
        #expect(hub.draft.isEmpty && !hub.canSend)
        #expect(h.server.sent("POST", "/studio/jobs").count == 1)
    }

    @Test(arguments: [false, true])
    func aTransientListGapRecordsTheSentAnswer(recovered: Bool) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let snapshot = try JSONDecoder().decode(HubList.self, from: Data(listJSON(["a"]).utf8))
        hub.apply(snapshot)
        let a = try #require(hub.items.first)
        let detail = try page()
        h.server.plugin("POST", "/studio/jobs") { request in
            request.json["command"] == .string("hub_answer") ? .ok(#"{"state":"accepted"}"#) : .ok(detail)
        }
        await hub.details.read(a, client: client)
        let card = try #require(hub.details.page(a)?.questions.first)
        let gate = h.server.gate("POST", "/studio/jobs")
        defer { gate.open() }
        hub.details.answer(card, item: a, client: client, action: "accept")
        try #require(await waitUntil { h.server.sent("POST", "/studio/jobs").count == 2 })

        hub.apply(nil)
        if recovered { hub.apply(snapshot) }
        gate.open()
        try #require(await waitUntil { !hub.work.answering })

        #expect(hub.work.settled == [card.fingerprint])
        #expect(hub.details.notices[a.id]?.contains("전달했어요") == true)
        #expect(h.server.sent("POST", "/studio/jobs").filter { $0.json["command"] == .string("hub_answer") }.count == 1)
    }

    @Test(arguments: [401, 403]) func deniedListClearsPreviouslyAllowedDetail(_ status: Int) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let data = Data(#"{"state":"connected","items":[{"server_id":"demo","agent_id":"a","state":"waiting","name":"개발","permissions":2,"questions":0,"updated_at":"t"}]}"#.utf8)
        hub.apply(try JSONDecoder().decode(HubList.self, from: data))
        let item = try #require(hub.items.first)
        hub.selected = item.id
        hub.draft = "쓰던 지시"
        h.server.plugin("POST", "/studio/jobs", .ok(try page()))
        await hub.details.read(item, client: client)
        let card = try #require(hub.details.page(item)?.questions.first)
        #expect(hub.canSend && hub.waiting.count == 1)

        h.server.plugin("POST", "/studio/jobs", .error(status, code: "denied"))
        await hub.watch { try await client.hubList() }
        #expect(!hub.complete && hub.items.isEmpty && hub.waiting.isEmpty)
        #expect(hub.current == nil && hub.details.page(item) == nil)
        #expect(hub.send(client) == nil)
        hub.details.answer(card, item: item, client: client, action: "accept")
        await hub.details.read(item, client: client, force: true)
        let commands = h.server.sent("POST", "/studio/jobs").compactMap { $0.json["command"]?.stringValue }
        #expect(commands == ["hub_detail", "hub_list"])
    }

    @Test(arguments: [false, true]) func detailReadsJoinAndRecheckAccessAfterWaiting(denyFirst: Bool) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let hub = DevHub()
        let a = #"{"server_id":"demo","agent_id":"a","state":"waiting","name":"개발","permissions":2,"questions":0,"updated_at":"t"}"#
        let b = #"{"server_id":"demo","agent_id":"b","state":"waiting","name":"개발","permissions":2,"questions":0,"updated_at":"t"}"#
        func list(_ items: String) throws -> HubList {
            try JSONDecoder().decode(HubList.self, from: Data(#"{"state":"connected","items":[\#(items)]}"#.utf8))
        }
        hub.apply(try list(a + "," + b))
        let first = try #require(hub.items.first)
        let second = try #require(hub.items.last)
        let page = try page()
        h.server.plugin("POST", "/studio/jobs") { request in
            if request.json["agent_id"] == .string("a"), denyFirst { return .error(403, code: "forbidden") }
            return .ok(page)
        }
        let gate = h.server.gate("POST", "/studio/jobs")
        defer { gate.open() }
        let aRead = Task { await hub.details.read(first, client: client) }
        try #require(await waitUntil { h.server.sent("POST", "/studio/jobs").count == 1 })
        let sameRead = Task { await hub.details.read(first, client: client, force: true) }
        hub.selected = second.id
        let bRead = Task { await hub.details.read(second, client: client) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.server.sent("POST", "/studio/jobs").count == 1)
        hub.apply(try list(b))
        aRead.cancel()
        gate.open()
        await aRead.value
        await sameRead.value
        await bRead.value

        #expect(hub.current == second)
        #expect(hub.details.page(first) == nil && hub.details.notices[first.id] == nil)
        #expect(hub.details.page(second)?.questions.count == 2)
        let targets = h.server.sent("POST", "/studio/jobs").compactMap { $0.json["agent_id"]?.stringValue }
        #expect(targets == ["a", "b"])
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
        let flip = DevFlipModel()
        flip.sync(topicID: "hub", paired: true)
        flip.flip(reduceMotion: true) {}
        hub.selected = "demo/a"
        hub.draft = "남겨"
        flip.follow(requests: ["pending"], held: !hub.draft.isEmpty, reduceMotion: true) {}
        hub.choose("demo/b", headRequests: ["pending"], flip: flip)
        let list = #"{"state":"connected","items":[{"server_id":"demo","agent_id":"b","state":"running","name":"개발","permissions":0,"questions":0,"updated_at":"new"}]}"#
        hub.apply(try JSONDecoder().decode(HubList.self, from: Data(list.utf8)))
        #expect(hub.current?.id == "demo/b")
        flip.follow(requests: ["pending"], held: !hub.draft.isEmpty, reduceMotion: true) {}
        #expect(flip.state.side == .dev)
        #expect(hub.draft.isEmpty)
        hub.selected = "demo/a"
        #expect(hub.draft == "남겨")
        let priorFocus = flip.focusRequest
        for _ in 0..<2 { flip.follow(requests: ["pending", "later"], held: false, reduceMotion: true) {} }
        #expect(flip.state.side == .tower)
        #expect(flip.focusRequest == priorFocus + 1)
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
