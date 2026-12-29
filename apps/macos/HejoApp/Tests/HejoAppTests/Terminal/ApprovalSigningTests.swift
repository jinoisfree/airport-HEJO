// 헤드에게 말로 지시한 푸시의 자동 서명(AC-P4, 계약 6절 **말로 한 푸시**).
// 모의 서버와 소프트웨어 열쇠만 쓴다. 서명은 서버와 같은 방법으로 공개키와 지문으로 확인한다.
import AppKit
import CryptoKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

private enum Offers {
    /// 계약 예시(`topics-get-push-offer.json`)의 승인 기록. 지금 보여 준 것으로 만들고 번호와 내용만 바꾼다.
    static func make(_ id: String = "apr_1", kind: String = "push", commit: String = "b", age: TimeInterval = 60) throws -> StudioApproval {
        let offers = try #require(try ConsentFixtures.example("topics-get-push-offer").response["offers"] as? [[String: Any]])
        var record = try #require(offers.first)
        record["approval_id"] = id
        record["kind"] = kind
        record["commit"] = String(repeating: commit, count: 40)
        record["shown_at"] = Int(Date().timeIntervalSince1970 - age)
        return try JSONDecoder().decode(StudioApproval.self, from: JSONSerialization.data(withJSONObject: record))
    }

    static func digest(_ record: StudioApproval, message: String) -> String {
        StudioConsent.digest(profile: record.developer, operation: .push, body: .push(record, messageID: message))
    }

    /// 그 승인을 보여 준 안내 글의 id.
    static func notice(_ record: StudioApproval) -> String { "msg_notice_\(record.approvalID)" }
}

/// 서버의 주제 A: 보여 준 승인 기록과 서명 요청.
private final class OfferedTopic: @unchecked Sendable {
    private let lock = NSLock()
    private var offers: [String] = []
    private var notices: [String] = []
    private var request: StudioSignRequest?
    private var isListed = true

    func show(_ records: [StudioApproval]) throws {
        let texts = try records.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let messages = records.map { #""\#($0.approvalID)":"\#(Offers.notice($0))""# }
        lock.withLock { (offers, notices) = (texts, messages) }
    }
    func ask(_ next: StudioSignRequest) { lock.withLock { request = next } }
    func unlist() { lock.withLock { isListed = false } }

    var json: String {
        lock.withLock {
            var text = String(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING").dropLast())
            if !offers.isEmpty { text += #","offers":[\#(offers.joined(separator: ","))],"offer_messages":{\#(notices.joined(separator: ","))}"# }
            if let request { text += #","sign_request":{"message_id":"\#(request.messageID)","approval_id":"\#(request.approvalID)"}"# }
            return text + "}"
        }
    }

    func install(_ server: MockHejoServer) {
        server.plugin("GET", "/topics/topic_a") { _ in .ok(self.json) }
        server.plugin("GET", "/projects/proj_a/topics") { _ in
            let items = (self.lock.withLock { self.isListed } ? [self.json] : []) + [Fixture.topic("topic_b", title: "견적 정리", no: 2)]
            return .ok(Fixture.page(items, counts: Fixture.counts))
        }
    }
}

/// 주제 A를 연 앱 하나와 그 서버. 앱을 다시 켜면 서버와 열쇠는 그대로이고 모델만 새것이다.
@MainActor private struct Room {
    /// 서명 요청을 아는 길.
    enum Arrival: CaseIterable { case event, list, single }

    let rig: SendRig
    let topic: OfferedTopic
    let keys: SoftwareConsentKeys

    var model: TerminalModel { rig.model }
    var server: MockHejoServer { rig.h.server }
    var tickets: Int { server.sent("POST", "/studio/consent").count }
    var approvals: [MockRequest] { server.sent("POST", "/studio/approvals") }

    /// `history`는 앞에 두는 지난 글 수다. 창보다 긴 대화를 만든다.
    static func open(history: Int = 0) async throws -> Room {
        let server = MockHejoServer(), topic = OfferedTopic(), keys = SoftwareConsentKeys(registered: true)
        let talk = SendConversation()
        for number in 0..<history { talk.addReply("지난 답 \(number)." + MessageFollowScrollTests.longText("지난 답"), id: "msg_old_\(number)") }
        talk.addUser("첫글", id: "msg_u1")
        talk.addReply("답", id: "msg_run")
        Fixture.installStandard(server)
        talk.install(server)
        topic.install(server)
        server.plugin("GET", "/projects/proj_a", .ok(Fixture.project("proj_a", "랜딩 페이지")))
        let device = StudioDevice(try #require(try keys.publicKey()))
        server.plugin("POST", "/studio/consent", .ok(ConsentFixtures.ticketJSON(devices: [device.id])))
        server.plugin("POST", "/studio/approvals", .ok(try ConsentFixtures.text(ConsentFixtures.example("studio-approvals-post-said").response)))
        return await start(server: server, talk: talk, topic: topic, keys: keys)
    }

    private static func start(server: MockHejoServer, talk: SendConversation, topic: OfferedTopic, keys: SoftwareConsentKeys) async -> Room {
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server,
            credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=tok_example_1")))
        let (settings, _, cleanup) = TestDefaults.make("terminal")
        let center = NotificationCenter()
        var dependencies = TerminalDependencies(connector: connector).memoryPhotos()
        dependencies.pushSigning = ApprovalSigning(signer: StudioConsentSigner(keys: keys))
        let model = TerminalModel(dependencies: dependencies, settingsDefaults: settings, settingsCenter: center)
        model.readReporter.idle = { 0 }
        model.start()
        let harness = TerminalHarness(server: server, model: model, settings: settings, center: center, cleanup: cleanup)
        await harness.waitReady()
        return Room(rig: SendRig(h: harness, talk: talk), topic: topic, keys: keys)
    }

    func close() { rig.close() }

    func restarted() async -> Room {
        close()
        return await Self.start(server: server, talk: rig.talk, topic: topic, keys: keys)
    }

    private func announce() async throws {
        rig.talk.emit("topic.updated", #"{"topic":\#(topic.json),"previous_status":"BOARDING","reason":"status","takeoff":false}"#, to: server)
        try await rig.fence()
    }

    /// 서버가 안내 글을 넣고 승인 기록을 싣는다. `seen`이면 그 글의 행이 이 맥 화면에 보인 것까지 한다(행이 하는 일은 창 시험이 본다).
    func show(_ records: [StudioApproval], seen: Bool = true) async throws {
        for id in records.map(Offers.notice) where !model.messages.items.contains(where: { $0.id == id }) {
            rig.talk.emit("message.created", rig.talk.createdEvent(rig.talk.addReply("푸시 준비가 됐습니다.", id: id)), to: server)
        }
        try topic.show(records)
        try await announce()
        #expect(model.selectedTopic?.offers == records)
        if seen { for record in records { try see(record) } }
    }

    /// 그 승인의 안내 글이 이 맥의 화면에 보였다.
    func see(_ record: StudioApproval) throws {
        model.replyDisplayed(try #require(model.messages.items.first { $0.id == Offers.notice(record) }))
    }

    /// 입력칸에서 글을 보내고 서버가 붙인 id를 돌려준다.
    func say(_ text: String) async throws -> String {
        #expect(await (try rig.press(text)).value)
        return try storedID()
    }

    /// 입력칸에서 글을 보냈고 서버는 저장했는데 응답을 잃었다. 저장된 글을 돌려준다.
    func sayLosingTheResponse(_ text: String) async throws -> SendConversation.Stored {
        let count = rig.posts.count, gate = rig.holdPosts()
        rig.talk.script(.failure(.timedOut))
        let send = try await rig.press(text)
        try #require(await waitUntil { rig.posts.count == count + 1 })
        let stored = rig.talk.commit(rig.posts[count])
        gate.open()
        #expect(await send.value == false)
        return stored
    }

    /// 마지막으로 온 글을 서버가 저장하며 붙인 id. 같은 글은 한 번만 저장된다.
    func storedID() throws -> String { rig.talk.commit(try #require(rig.posts.last)).messageID }

    /// 서버가 서명을 부탁하고, 앱이 그것을 읽을 때까지 기다린다.
    func ask(_ message: String, _ approval: String, by arrival: Arrival = .event) async throws {
        let request = StudioSignRequest(messageID: message, approvalID: approval), model = model
        topic.ask(request)
        switch arrival {
        case .event:
            try await announce()
        case .list:
            model.setFilter(model.topicFilter == .all ? .active : .all)
            try #require(await waitUntil { model.topics.items.first { $0.id == "topic_a" }?.signRequest == request })
        case .single:
            topic.unlist()
            model.setFilter(model.topicFilter == .all ? .active : .all)
            try #require(await waitUntil { model.fallbackTopic?.signRequest == request })
        }
    }

    /// 마지막 승인이 이 기록과 이 글에 한 서명이다.
    func isSigned(_ record: StudioApproval, message: String) throws -> Bool {
        let body = try #require(approvals.last).body, key = try #require(try keys.publicKey())
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(sent.keys) == ["approval_id", "consent", "message_id"])
        #expect(sent["approval_id"] as? String == record.approvalID && sent["message_id"] as? String == message)
        let consent = try #require(sent["consent"] as? [String: Any])
        return try ConsentFixtures.verifies(consent, digest: Offers.digest(record, message: message), key: key)
    }
}

@Suite(.serialized) @MainActor struct ApprovalSigningTests {
    // MARK: 서명하는 경우

    /// 요청을 이벤트로 받든 주제를 다시 읽어 알든 같다. 서버가 같은 번호로 다른 내용을 다시 보내도 보낼 때의 사본에 서명한다.
    /// 같은 요청이 어느 길로 또 와도 한 번뿐이고, 창이나 안내를 띄우지 않는다.
    @Test(arguments: Room.Arrival.allCases)
    fileprivate func signsOnceWhatWasShownWhenSending(by arrival: Room.Arrival) async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make(), changed = try Offers.make(commit: "c")
        try await room.show([shown])
        let message = try await room.say("응, 푸시해")
        #expect(room.tickets == 0 && room.keys.signatures == 0, "글을 보낸 것만으로 서명하지 않는다")

        try room.topic.show([changed])
        try await room.ask(message, shown.approvalID, by: arrival)
        try #require(await waitUntil { room.approvals.count == 1 })
        #expect(try room.isSigned(shown, message: message))
        #expect(try !room.isSigned(changed, message: message), "서버가 바꾼 내용에 서명했다")

        for again in [Room.Arrival.event, .single] { try await room.ask(message, shown.approvalID, by: again) }
        try await room.expectOnly(1, thenSignsFor: "다음 것도 푸시해")
        #expect(room.model.notice == nil && room.model.overlay == nil)
    }

    /// 응답을 잃어도 자기 글의 이벤트로 짝을 맞추고, 사본은 보낼 때의 것이다.
    @Test func aTextWhoseResponseWasLostUsesTheCopyFromSending() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make("apr_1"), later = try Offers.make("apr_2", commit: "c")
        try await room.show([shown])
        let stored = try await room.sayLosingTheResponse("푸시해"), message = stored.messageID
        try await room.show([later])
        room.rig.emitCreated(stored)
        try await room.rig.fence()

        try await room.ask(message, later.approvalID)
        #expect(room.tickets == 0 && room.keys.signatures == 0, "보낸 뒤에 나타난 기록이다")
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 })
        #expect(try room.isSigned(shown, message: message))
    }

    /// 서버가 이미 저장했을 수 있는 글을 다시 보내도, 그 사이 나타난 기록은 그 글의 것이 아니다.
    @Test func resendingTheSameTextKeepsTheFirstCopy() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make("apr_1"), later = try Offers.make("apr_2", commit: "c")
        try await room.show([shown])
        let stored = try await room.sayLosingTheResponse("푸시해")
        try await room.show([later])
        let message = try await room.say("푸시해")
        #expect(message == stored.messageID && Set(room.rig.postedIDs).count == 1, "다시 보낸 글은 같은 글이다")

        try await room.ask(message, later.approvalID)
        #expect(room.tickets == 0 && room.keys.signatures == 0)
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 })
        #expect(try room.isSigned(shown, message: message))
    }

    /// 거절되거나 결과를 몰라도 다시 보내지 않고 창이나 안내를 띄우지 않는다. 까닭은 대화의 안내 글로 온다.
    @Test(arguments: [403, 409, 503, nil]) func aFailureIsNeitherRetriedNorShown(status: Int?) async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make()
        try await room.show([shown])
        let message = try await room.say("푸시해")
        room.server.plugin("POST", "/studio/approvals", status.map { .error($0, code: "conflict") } ?? .failure(.timedOut))
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 })
        for arrival in Room.Arrival.allCases { try await room.ask(message, shown.approvalID, by: arrival) }
        #expect(room.model.notice == nil && room.model.overlay == nil)
        try await room.expectOnly(1, thenSignsFor: "다시 푸시해")
    }

    // MARK: 서명하지 않는 경우

    enum NotMine: CaseIterable { case otherDevice, petBubble, voiceCall, appSend, shownLater, reconnected, restarted }

    /// 이 맥의 입력칸에서 보낸 글이 아니거나, 보낼 때 없던 기록이거나, 보낸 기억이 사라졌으면 번호도 받지 않는다.
    @Test(arguments: NotMine.allCases) func requestsForOtherTextsAreIgnored(_ reason: NotMine) async throws {
        var room = try await Room.open()
        defer { room.close() }
        let model = room.model, talk = room.rig.talk, shown = try Offers.make(), text = "응, 푸시해"
        if reason != .shownLater { try await room.show([shown]) }

        var message: String
        switch reason {
        case .otherDevice:
            message = talk.store(text: text, clientMessageID: "other_1", mode: nil).messageID
        case .petBubble:
            #expect(await TerminalModelPetActions(model: model).sendReply(topicID: "topic_a", text: text, to: nil, clientMessageID: "pet_1"))
            message = try room.storedID()
        case .voiceCall:
            let plugin = try #require(model.pluginClient)
            _ = try await LiveVoiceCallServer(plugin: plugin, hermes: HermesClient(transport: room.server))
                .send(topicID: "topic_a", head: "atlas", text: text, clientMessageID: "voice_1", voice: VoiceSend(route: .fast), mode: nil)
            message = try room.storedID()
        case .appSend:
            #expect(await model.send(text: text, to: nil))
            message = try room.storedID()
        case .shownLater, .reconnected, .restarted:
            message = try await room.say(text)
        }
        if reason == .otherDevice { room.rig.emitCreated(talk.store(text: text, clientMessageID: "other_1", mode: nil)) }
        else { room.rig.emitCreated(talk.commit(try #require(room.rig.posts.last))) }
        try await room.rig.fence()
        switch reason {
        case .shownLater: try await room.show([shown])
        case .reconnected:
            await model.connectAndLoad()
            await room.rig.h.waitReady()
        case .restarted: room = await room.restarted()
        default: break
        }

        for arrival in [Room.Arrival.event, .list, .single] { try await room.ask(message, shown.approvalID, by: arrival) }
        // 이 맥이 보낸 글을 서명하지 않은 것만 알린다. 남의 글은 그 기기의 일이다.
        #expect(room.model.notice == (reason == .shownLater ? ApprovalSigning.unseenText : nil))
        try await room.expectOnly(0, thenSignsFor: "그럼 푸시해")
    }

    /// 승인이 주제에 실려 있어도 그 안내 글이 이 맥 화면에 보인 적이 없으면 서명하지 않고 까닭을 한 번 알린다.
    /// 옛 커밋의 안내를 본 것은 새 승인을 본 것이 아니다.
    @Test(arguments: [false, true]) func anOfferWhoseNoticeWasNotSeenIsNotSigned(sawAnOlderOne: Bool) async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make()
        if sawAnOlderOne { try await room.show([try Offers.make("apr_0", commit: "a")]) }
        try await room.show([shown], seen: false)
        let message = try await room.say("푸시해")
        try await room.ask(message, shown.approvalID)
        #expect(room.model.notice == ApprovalSigning.unseenText)

        _ = try await room.say("왜?")
        try room.see(shown)
        for arrival in Room.Arrival.allCases { try await room.ask(message, shown.approvalID, by: arrival) }
        #expect(room.model.notice == nil, "같은 글로 되풀이해 알리지 않는다")
        try await room.expectOnly(0, thenSignsFor: "이제 푸시해")
    }

    /// 안내 글의 번호가 없는 승인(이전 서버)은 보였는지 알 수 없어 서명하지 않는다.
    @Test func anOfferWithoutItsNoticeIsNotSigned() throws {
        let keys = SoftwareConsentKeys(registered: true), offer = try Offers.make()
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: keys))
        var told = 0
        signing.onUnseen = { told += 1 }
        signing.displayed(messageID: Offers.notice(offer))
        signing.sending(clientID: "cmid_1", offers: [offer], notices: [:])
        signing.accepted(clientID: "cmid_1", messageID: "msg_1")
        let request = StudioSignRequest(messageID: "msg_1", approvalID: offer.approvalID)
        #expect(signing.handle(request, server: petPluginClient(PetScriptedServer())) == nil && told == 1)
    }

    enum Refused: CaseIterable { case otherKind, expired, notRegistered }

    /// 사본이 푸시가 아니거나 24시간이 지났거나 이 맥이 등록되지 않았으면 서명하지 않는다. 아이폰만 등록된 서버도 마찬가지다.
    @Test(arguments: Refused.allCases) func offersThatCannotBeSignedAreIgnored(_ reason: Refused) async throws {
        let keys = SoftwareConsentKeys(registered: true), server = PetScriptedServer()
        let mine = StudioDevice(try #require(try keys.publicKey())).id, others = ConsentFixtures.others(2)
        server.registerDevices(reason == .notRegistered ? [others[0]] : [mine], phones: [others[1]])
        let offer = try Offers.make(kind: reason == .otherKind ? "release" : "push", age: reason == .expired ? 24 * 60 * 60 : 60)
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: keys))
        signing.displayed(messageID: Offers.notice(offer))
        signing.sending(clientID: "cmid_1", offers: [offer], notices: [offer.approvalID: Offers.notice(offer)])
        signing.accepted(clientID: "cmid_1", messageID: "msg_1")
        await signing.handle(StudioSignRequest(messageID: "msg_1", approvalID: offer.approvalID), server: petPluginClient(server))?.value
        #expect(keys.signatures == 0 && server.changes.isEmpty)
    }

    /// 서명하는 사이 서버를 바꾸거나 로그아웃하면 보내지 않는다.
    @Test func resettingWhileSigningSendsNothing() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make()
        try await room.show([shown])
        let message = try await room.say("푸시해"), gate = room.server.gate("POST", "/studio/consent")
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.tickets == 1 })
        await room.model.connectAndLoad()
        await room.rig.h.waitReady()
        gate.open()
        try await room.ask(message, shown.approvalID)
        try await room.show([shown])
        let next = try await room.say("다시 푸시해")
        try await room.ask(next, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 })
        #expect(try room.isSigned(shown, message: next))
    }

    /// 기억은 정한 수만 둔다. 넘치면 먼저 보낸 글부터 잊는다.
    @Test func onlyRecentTextsAreRemembered() async throws {
        let keys = SoftwareConsentKeys(registered: true), server = PetScriptedServer(), offer = try Offers.make()
        server.registerDevices([StudioDevice(try #require(try keys.publicKey())).id])
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: keys)), client = petPluginClient(server)
        signing.displayed(messageID: Offers.notice(offer))
        for number in 0...ApprovalSigning.limit {
            signing.sending(clientID: "cmid_\(number)", offers: [offer], notices: [offer.approvalID: Offers.notice(offer)])
            signing.accepted(clientID: "cmid_\(number)", messageID: "msg_\(number)")
        }
        #expect(signing.handle(StudioSignRequest(messageID: "msg_0", approvalID: offer.approvalID), server: client) == nil)
        for number in [1, ApprovalSigning.limit] {
            await signing.handle(StudioSignRequest(messageID: "msg_\(number)", approvalID: offer.approvalID), server: client)?.value
        }
        #expect(keys.signatures == 2 && server.changes.count == 2)
    }

    // MARK: 실제 화면에 보인 안내

    /// 지난 글을 읽는 동안 온 안내는 화면 아래에 있다. 그 행이 보인 뒤에 보낸 글에만 서명한다.
    @Test(.oneWindow) func aNoticeBelowTheScreenCountsOnlyAfterItIsSeen() async throws {
        let room = try await Room.open(history: 12), screen = ChatScreen(room.model)
        defer { screen.close(); room.close() }
        try await screen.reachBottom()
        try screen.scrollUp(by: 1500)
        let shown = try Offers.make()
        try await room.show([shown], seen: false)
        try await Task.sleep(for: .milliseconds(500))
        try #require(try #require(screen.distance) > 600, "장면 불성립: 안내가 화면 아래에 있지 않다")
        let early = try await room.say("푸시해")
        try await room.ask(early, shown.approvalID)
        #expect(room.model.notice == ApprovalSigning.unseenText)
        #expect(room.tickets == 0 && room.keys.signatures == 0, "보지 않은 안내에 서명했다")

        try await screen.reachBottom()
        let message = try await room.say("이제 푸시해")
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 }, "보인 안내에 서명하지 않았다: \(room.model.notice ?? "안내 없음")")
        #expect(try room.isSigned(shown, message: message))
    }

    /// 설정처럼 다른 화면이 덮은 채팅은 자리만 지킨다. 그 안의 행은 보인 것이 아니다.
    @Test(.oneWindow) func aNoticeInACoveredChatIsNotSeen() async throws {
        let room = try await Room.open(), screen = ChatScreen(room.model, covered: true)
        defer { screen.close(); room.close() }
        let shown = try Offers.make()
        try await room.show([shown], seen: false)
        try await Task.sleep(for: .milliseconds(500))
        let early = try await room.say("푸시해")
        try await room.ask(early, shown.approvalID)
        #expect(room.model.notice == ApprovalSigning.unseenText)
        #expect(room.tickets == 0 && room.keys.signatures == 0, "덮인 채팅의 안내에 서명했다")

        screen.cover(false)
        try await Task.sleep(for: .milliseconds(500))
        let message = try await room.say("이제 푸시해")
        try await room.ask(message, shown.approvalID)
        try #require(await waitUntil { room.approvals.count == 1 }, "보인 안내에 서명하지 않았다: \(room.model.notice ?? "안내 없음")")
        #expect(try room.isSigned(shown, message: message))
    }
}

/// 주제 A의 실제 대화 화면. 앱이 앞에 있는 것으로 친다.
@MainActor private final class ChatScreen {
    private let model: TerminalModel
    private let window: NSWindow

    init(_ model: TerminalModel, covered: Bool = false) {
        self.model = model
        window = RowInteraction.show(Self.view(model, covered: covered), size: CGSize(width: 520, height: 560))
    }

    func close() { RowInteraction.close(window) }

    /// 다른 화면이 채팅을 덮는다. `TerminalRootView`가 하는 것처럼 뷰는 그대로 두고 막는다.
    func cover(_ covered: Bool) { (window.contentView as? NSHostingView<AnyView>)?.rootView = Self.view(model, covered: covered) }

    private static func view(_ model: TerminalModel, covered: Bool) -> AnyView {
        AnyView(ChatView(model: model).disabled(covered).environment(\.appearsActive, true)
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true).memoryPhotos())
    }

    private var list: NSScrollView? {
        func search(_ view: NSView?) -> NSScrollView? {
            if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 1000 { return scroll }
            for child in view?.subviews ?? [] { if let found = search(child) { return found } }
            return nil
        }
        return search(window.contentView)
    }

    /// 목록의 끝에서 보이는 자리까지의 거리.
    var distance: CGFloat? {
        guard let list, let document = list.documentView else { return nil }
        let visible = list.documentVisibleRect
        return document.isFlipped ? document.frame.height - visible.maxY : visible.minY
    }

    /// 맨 아래에 닿아 그 자리의 행이 보일 때까지 기다린다.
    func reachBottom() async throws {
        let limit = MessageFollowScrollTests.bottomPadding + MessageFollowScrollTests.tolerance
        try #require(await waitUntil(timeout: .seconds(5)) { (self.distance ?? .infinity) <= limit }, "장면 불성립: 맨 아래에 닿지 않았다")
        try await Task.sleep(for: .milliseconds(700))
    }

    /// 사용자가 올린 것처럼 클립 뷰를 옮긴다.
    func scrollUp(by amount: CGFloat) throws {
        let list = try #require(list), document = try #require(list.documentView)
        let origin = list.contentView.bounds.origin
        list.contentView.scroll(to: NSPoint(x: origin.x, y: origin.y + (document.isFlipped ? -amount : amount)))
        list.reflectScrolledClipView(list.contentView)
    }
}

extension Room {
    /// 지금까지의 서명은 `count`번이고, 이어서 이 맥에서 새 승인을 보고 지시한 글에는 바로 한 번 서명한다.
    /// 뒤의 서명이 나간 뒤에 세므로, 앞의 요청이 늦게 시작한 서명이 있으면 드러난다.
    fileprivate func expectOnly(_ count: Int, thenSignsFor text: String) async throws {
        #expect(tickets == count && keys.signatures == count && approvals.count == count)
        let next = try Offers.make("apr_next", commit: "d")
        try await show([next])
        let message = try await say(text)
        try await ask(message, next.approvalID)
        try #require(await waitUntil { approvals.count > count })
        #expect(try isSigned(next, message: message))
        #expect(tickets == count + 1 && keys.signatures == count + 1 && approvals.count == count + 1)
    }
}
