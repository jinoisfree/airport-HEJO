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
    static func make(
        _ id: String = "apr_1", kind: String = "push", commit: String = "b", branch: String = "main", age: TimeInterval = 60
    ) throws -> StudioApproval {
        let offers = try #require(try ConsentFixtures.example("topics-get-push-offer").response["offers"] as? [[String: Any]])
        var record = try #require(offers.first)
        record["approval_id"] = id
        record["kind"] = kind
        record["commit"] = String(repeating: commit, count: 40)
        record["branch"] = branch
        record["shown_at"] = Int(Date().timeIntervalSince1970 - age)
        return try JSONDecoder().decode(StudioApproval.self, from: JSONSerialization.data(withJSONObject: record))
    }

    static func digest(_ record: StudioApproval, message: String) -> String {
        StudioConsent.digest(profile: record.developer, operation: .push, body: .push(record, messageID: message))
    }

    /// 그 승인을 보여 준 안내 글의 id.
    static func notice(_ record: StudioApproval) -> String { "msg_notice_\(record.approvalID)" }

    /// 서버가 그 승인을 보여 주는 글(계약 6절 **말로 한 푸시**의 보여 주기). 보고가 길면 커밋과 대상 브랜치는 첫 줄보다 한 화면 넘게 아래에 놓인다.
    static func text(_ record: StudioApproval, isLong: Bool = false) -> String {
        let summary = String(repeating: "설정 창의 글자 크기를 고쳤습니다. ", count: isLong ? 30 : 1)
        let checks = (1...(isLong ? 10 : 1)).map { "  - 시험 묶음 \($0): " + String(repeating: "모두 통과했습니다. ", count: isLong ? 15 : 1) }
        return (["HJ012 '\(record.title)'의 푸시 준비가 됐습니다.", "- 바뀐 점: \(summary)",
                 "- 시험 결과: 마지막 보고에 적힌 검사입니다. HEJO가 다시 돌린 것은 아닙니다."] + checks
            + ["- 커밋: \(record.commit.prefix(7))", "- 대상 브랜치: \(written(record.branch))", "푸시만 합니다. 릴리스는 하지 않습니다."])
            .joined(separator: "\n")
    }

    /// 서버가 글에 적는 이름의 모양: 서식으로 읽힐 기호 앞에 `\`가 붙는다. 표본(`PushNoticeSamples`)과 같은지 시험이 본다.
    static func written(_ name: String) -> String {
        name.map { #"\`*_~[]()<>@#|!"#.contains($0) ? "\\\($0)" : "\($0)" }.joined()
    }

    /// 그 글을 끝까지 한 화면에 다 보였을 때 찾는 대상.
    static func target(in text: String) -> PushNoticeTarget? { target(in: MarkdownParser.parse(text)) }

    static func target(in blocks: [MarkdownBlock]) -> PushNoticeTarget? {
        PushNoticeTarget(Set(blocks.flatMap { block -> [MarkdownListItem] in
            if case .list(let items) = block { items } else { [] }
        }.filter(PushNoticeTarget.isLine)))
    }
}

/// 서버가 브랜치 이름을 넣어 쓰는 글(`plugin/tests/studio/fixtures/push_notices.json`). 서버 시험이 실제 출력과 글자까지 같은지 지킨다.
private struct PushNoticeSamples: Decodable {
    /// `{branch}` 자리에 이름이 들어간다.
    let texts: [String: String]
    /// 이름 → 서버가 글에 적는 모양.
    let branches: [String: String]

    static func load() throws -> Self {
        let file = ConsentFixtures.repository.appendingPathComponent("plugin/tests/studio/fixtures/push_notices.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func text(_ kind: String, branch: String) throws -> String { try text(kind, writing: #require(branches[branch])) }

    func text(_ kind: String, writing name: String) throws -> String {
        try #require(texts[kind]).replacingOccurrences(of: "{branch}", with: name)
    }

    /// 그 글의 줄마다 화면에 그려지는 글자. 그리는 뷰(`FormattedMessageText`)와 같은 속성 문자열에서 읽는다.
    static func drawn(_ text: String) -> [String] {
        MarkdownParser.parse(text).flatMap { block -> [[MarkdownInline]] in
            switch block {
            case .list(let items): items.map(\.content)
            case .paragraph(let runs): [runs]
            default: []
            }
        }.map { String(MarkdownTestSupport.styled($0).characters) }
    }
}

/// 씨앗이 같으면 늘 같은 이름이 나온다.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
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
    let signing: ApprovalSigning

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
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: keys))
        dependencies.pushSigning = signing
        let model = TerminalModel(dependencies: dependencies, settingsDefaults: settings, settingsCenter: center)
        model.readReporter.idle = { 0 }
        model.start()
        let harness = TerminalHarness(server: server, model: model, settings: settings, center: center, cleanup: cleanup)
        await harness.waitReady()
        return Room(rig: SendRig(h: harness, talk: talk), topic: topic, keys: keys, signing: signing)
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

    /// 서버가 안내 글을 넣고 승인 기록을 싣는다. `seen`이면 그 글의 커밋과 대상 브랜치가 이 맥 화면에 보인 것까지 한다(행이 하는 일은 창
    /// 시험이 본다).
    func show(_ records: [StudioApproval], seen: Bool = true, isLong: Bool = false) async throws {
        for record in records where !model.messages.items.contains(where: { $0.id == Offers.notice(record) }) {
            let id = rig.talk.addReply(Offers.text(record, isLong: isLong), id: Offers.notice(record))
            rig.talk.emit("message.created", rig.talk.createdEvent(id), to: server)
        }
        try topic.show(records)
        try await announce()
        #expect(model.selectedTopic?.offers == records)
        if seen { for record in records { try see(record) } }
    }

    /// 그 승인의 안내 글에서 커밋과 대상 브랜치가 이 맥의 화면에 보였다.
    func see(_ record: StudioApproval) throws {
        let message = try #require(model.messages.items.first { $0.id == Offers.notice(record) })
        model.pushTargetDisplayed(message, target: PushNoticeTarget(of: record))
    }

    /// 쓰는 중인 답이 여러 문단 길어진다.
    func grow(_ reply: String) async throws {
        let piece = rig.talk.extend(reply, by: MessageFollowScrollTests.longText("이어 쓴 답")), model = model
        rig.talk.emit("message.delta", piece.event, to: server)
        try #require(await waitUntil { model.messages.items.first { $0.id == reply }?.text == piece.text }, "조각이 반영되지 않았다")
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
    @Test func lostResponseKeepsSigningNotice() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let offer = try Offers.make()
        try await room.show([offer], seen: false)
        room.rig.talk.script(.failure(.timedOut))
        let gate = room.rig.holdPosts()
        let send = try await room.rig.press("푸시해")
        try #require(await waitUntil { room.rig.posts.count == 1 })
        let stored = room.rig.talk.commit(room.rig.posts[0])
        room.rig.emitCreated(stored)
        try await room.ask(stored.messageID, offer.approvalID)
        #expect(room.model.notice == ApprovalSigning.unseenText)
        gate.open()
        #expect(await send.value)
        #expect(room.model.notice == ApprovalSigning.unseenText)
        #expect(room.tickets == 0 && room.approvals.isEmpty)
    }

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

    /// 다시 이어지면 쓰던 글은 남고 처음 보낼 때의 사본은 잊는다. 같은 글을 다시 보내도 그 사이 본 기록을 그 글의 것으로 삼지 않는다.
    @Test func resendingAfterReconnectingDoesNotTakeALaterOffer() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make("apr_1"), later = try Offers.make("apr_2", commit: "c")
        try await room.show([shown])
        let stored = try await room.sayLosingTheResponse("푸시해")
        await room.model.connectAndLoad()
        await room.rig.h.waitReady()
        try await room.show([later])
        room.model.setDraftText("푸시해")
        #expect(await room.model.sendDraft())
        let message = try room.storedID()
        #expect(message == stored.messageID && Set(room.rig.postedIDs).count == 1, "다시 보낸 글은 같은 글이다")

        for approval in [later, shown] { try await room.ask(message, approval.approvalID) }
        #expect(room.model.notice == ApprovalSigning.unseenText)
        try await room.expectOnly(0, thenSignsFor: "이제 푸시해")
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

    /// 안내 글이 읽은 글로 세어진 것(조금 걸쳐도 그렇다)은 커밋과 대상 브랜치가 보인 것이 아니다.
    @Test func aNoticeThatOnlyCountsAsReadIsNotSigned() async throws {
        let room = try await Room.open()
        defer { room.close() }
        let shown = try Offers.make()
        try await room.show([shown], seen: false)
        room.model.replyDisplayed(try #require(room.model.messages.items.first { $0.id == Offers.notice(shown) }))
        let message = try await room.say("푸시해")
        try await room.ask(message, shown.approvalID)
        #expect(room.model.notice == ApprovalSigning.unseenText)
        try await room.expectOnly(0, thenSignsFor: "이제 푸시해")
    }

    /// 그 승인의 커밋과 대상 브랜치를 적은 두 줄만 대상이다. 서식이 될 기호나 칩이 든 브랜치 이름도 글자 그대로 그려지고 찾는다.
    @Test(arguments: ["main", "fix/HJ004-login", "feature/_draft_", "@lead/main", "a`b`c", "release/1.0"])
    func theNoticeNamesTheTargetOfItsApproval(branch: String) throws {
        let offer = try Offers.make(branch: branch), mine = PushNoticeTarget(of: offer)
        for text in [Offers.text(offer), Offers.text(offer, isLong: true)] {
            #expect(PushNoticeSamples.drawn(text).suffix(3).dropLast() == ["커밋: bbbbbbb", "대상 브랜치: \(branch)"])
            #expect(Offers.target(in: text) == mine)
        }
        #expect(try PushNoticeTarget(of: Offers.make(commit: "c", branch: branch)) != mine)
        #expect(try PushNoticeTarget(of: Offers.make(branch: "other")) != mine)
    }

    /// 서버가 실제로 쓴 안내에서 커밋과 브랜치는 글자 그대로 그려지고, 그것을 본 뒤에 보낸 글에 서명한다.
    @Test(arguments: ["main", "feature/draft", "feature/_draft_", "feature/__draft__", "feature/_a_b_c_"])
    func theServersNoticeDrawsTheTargetAsItIs(branch: String) throws {
        let offer = try Offers.make(branch: branch), text = try PushNoticeSamples.load().text("offer", branch: branch)
        #expect(PushNoticeSamples.drawn(text).suffix(3).dropLast() == ["커밋: bbbbbbb", "대상 브랜치: \(branch)"])
        #expect(signs(offer, seeing: text))
    }

    /// 이전 서버는 이름을 그대로 적어, 서식으로 읽힌 글자가 화면에서 사라진다. 그려진 글자가 승인의 이름과 다르면 서명하지 않고, 같으면 계속 서명한다.
    @Test(arguments: [
        ("main", true), ("release/1.0", true), ("fix/HJ004-login", true), ("feature/snake_case", true),
        ("feature/_draft_", false), ("feature/__draft__", false), ("feature/_a_b_c_", false), ("_draft_", false),
    ])
    func aNoticeDrawnUnlikeItsApprovalIsNotSigned(branch: String, isLiteral: Bool) throws {
        let offer = try Offers.make(branch: branch)
        let text = try PushNoticeSamples.load().text("offer", writing: branch)
        #expect(PushNoticeSamples.drawn(text).contains("대상 브랜치: \(branch)") == isLiteral, "장면 불성립")
        #expect(signs(offer, seeing: text) == isLiteral, "화면 글자: \(PushNoticeSamples.drawn(text).suffix(2))")
    }

    /// 브랜치가 나오는 서버의 다른 글(푸시를 시작한 글, 막힌 이유)도 어떤 이름이든 글자 그대로 그려진다.
    @Test func everyServerTextDrawsEveryBranchAsItIs() throws {
        let samples = try PushNoticeSamples.load()
        #expect(samples.texts.count == 3 && samples.branches.count > 20)
        for kind in samples.texts.keys.sorted() {
            let plain = PushNoticeSamples.drawn(try samples.text(kind, writing: "BRANCH"))
            for branch in samples.branches.keys.sorted() {
                let drawn = PushNoticeSamples.drawn(try samples.text(kind, branch: branch))
                #expect(drawn == plain.map { $0.replacingOccurrences(of: "BRANCH", with: branch) }, "\(kind) \(branch)")
            }
        }
        // 같은 줄 앞에 있는 개발 제목의 닫히지 않은 서식이 이름까지 번지지 않는다.
        for branch in samples.branches.keys {
            let text = try samples.text("started", branch: branch).replacingOccurrences(of: "설정 창", with: "_가 *나 `다 ~~라 [마 <u>바")
            #expect(PushNoticeSamples.drawn(text).last?.hasSuffix("의 커밋 bbbbbbb를 \(branch)에 푸시합니다.") == true, "\(branch)")
        }
    }

    /// 허용 글자로 만든 이름은 서버가 적는 모양이면 모두 글자 그대로 그려진다. 이전 서버처럼 그대로 적었으면 그려진 글자가 승인의 이름과
    /// 같을 때만 대상이 맞는다.
    @Test func theTargetMatchesExactlyWhenTheDrawnNameIsTheApprovedOne() throws {
        let samples = try PushNoticeSamples.load(), letters = Array("____--../aAz09HJ")
        for (branch, written) in samples.branches { #expect(Offers.written(branch) == written) }
        var random = SeededRandom(state: 20_261_229), unlike = 0
        for _ in 0..<1500 {
            let branch = "a" + String((0..<Int.random(in: 2...14, using: &random)).map { _ in letters.randomElement(using: &random)! }) + "z"
            if branch.contains("..") || branch.contains("//") { continue }
            let mine = try PushNoticeTarget(of: Offers.make(branch: branch))
            for (name, isServers) in [(Offers.written(branch), true), (branch, false)] {
                let text = try samples.text("offer", writing: name)
                let isLiteral = PushNoticeSamples.drawn(text).contains("대상 브랜치: \(branch)")
                #expect((Offers.target(in: text) == mine) == isLiteral && (isLiteral || !isServers), "\(name)")
                unlike += isLiteral ? 0 : 1
            }
        }
        #expect(unlike > 50, "장면 불성립: 서식으로 읽히는 이름이 모자라다")
    }

    /// 나타나는 중이라 글자가 덜 왔거나 아직 흐린 줄은 보인 것이 아니다.
    @Test func aLineStillAppearingIsNotTheTarget() throws {
        let offer = try Offers.make(), blocks = MarkdownParser.parse(Offers.text(offer))
        let mine = PushNoticeTarget(of: offer)
        let whole = MarkdownReveal.count(blocks), needed = MarkdownReveal.count(Array(blocks.dropLast()))
        for shown in (needed - 20)...whole {
            for fading in [0, 1, 3] {
                let frame = RevealFrame(shown: shown, solid: shown - fading, alphas: Array(repeating: 0.5, count: fading))
                let target = Offers.target(in: MarkdownReveal.visible(blocks, frame: frame).map(\.block))
                #expect((target == mine) == (shown - fading >= needed), "\(shown)자, 흐린 글자 \(fading)개")
            }
        }
    }

    private func signs(_ offer: StudioApproval, seeing text: String) -> Bool {
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: SoftwareConsentKeys(registered: true)))
        if let target = Offers.target(in: text) { signing.displayed(messageID: Offers.notice(offer), target: target) }
        return signing.wouldSign(offer, notice: Offers.notice(offer), server: petPluginClient(PetScriptedServer()))
    }

    /// 두 줄이 하나씩 있지 않은 글(다른 모양의 안내)에서는 대상을 찾지 못한다. 보고의 검사에서 온 안쪽 줄은 대상이 아니다.
    @Test(arguments: [
        "푸시 준비가 됐습니다.", "- 커밋: bbbbbbb", "- 대상 브랜치: main", "커밋: bbbbbbb\n대상 브랜치: main",
        "- 시험 결과\n  - 커밋: bbbbbbb\n  - 대상 브랜치: main", "- 커밋: bbbbbbb\n- 커밋: ccccccc\n- 대상 브랜치: main",
        "- 커밋 bbbbbbb\n- 브랜치: main", "```\n- 커밋: bbbbbbb\n- 대상 브랜치: main\n```",
    ])
    func aNoticeInAnotherShapeNamesNoTarget(text: String) {
        #expect(Offers.target(in: text) == nil)
    }

    /// 안내 글의 번호가 맞아도 거기 보인 커밋이나 브랜치가 그 승인의 것이 아니면 서명하지 않는다.
    @Test func aNoticeShowingAnotherTargetIsNotSigned() throws {
        let offer = try Offers.make(), server = petPluginClient(PetScriptedServer())
        for other in [try Offers.make(commit: "c"), try Offers.make(branch: "other")] {
            let signing = ApprovalSigning(signer: StudioConsentSigner(keys: SoftwareConsentKeys(registered: true)))
            signing.displayed(messageID: Offers.notice(offer), target: PushNoticeTarget(of: other))
            #expect(!signing.wouldSign(offer, notice: Offers.notice(offer), server: server))
            signing.displayed(messageID: Offers.notice(offer), target: PushNoticeTarget(of: offer))
            #expect(signing.wouldSign(offer, notice: Offers.notice(offer), server: server))
        }
    }

    /// 안내 글의 번호가 없는 승인(이전 서버)은 보였는지 알 수 없어 서명하지 않는다.
    @Test func anOfferWithoutItsNoticeIsNotSigned() throws {
        let keys = SoftwareConsentKeys(registered: true), offer = try Offers.make()
        let signing = ApprovalSigning(signer: StudioConsentSigner(keys: keys))
        var told = 0
        signing.onUnseen = { told += 1 }
        signing.displayed(messageID: Offers.notice(offer), target: PushNoticeTarget(of: offer))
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
        signing.displayed(messageID: Offers.notice(offer), target: PushNoticeTarget(of: offer))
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
        signing.displayed(messageID: Offers.notice(offer), target: PushNoticeTarget(of: offer))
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

    /// 지난 글을 읽는 동안 온 안내는 화면 아래에 있다. 조금 내려가 그 행의 위 끝만 걸친 것도 본 것이 아니고, 커밋과 대상 브랜치가 보인 뒤에
    /// 보낸 글에만 서명한다.
    @Test(.oneWindow, arguments: [false, true]) func aNoticeBelowTheScreenCountsOnlyAfterItIsSeen(isEdgeShown: Bool) async throws {
        let room = try await Room.open(history: 12), screen = ChatScreen(room.model)
        defer { screen.close(); room.close() }
        try await screen.reachBottom()
        try screen.scrollUp(by: 1500)
        let shown = try Offers.make()
        try await room.show([shown], seen: false, isLong: isEdgeShown)
        try await Task.sleep(for: .milliseconds(500))
        try #require(try #require(screen.distance) > 600, "장면 불성립: 안내가 화면 아래에 있지 않다")
        if isEdgeShown { try await room.revealEdge(of: shown, on: screen) }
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

    /// 긴 안내를 내려가며 자리마다 서명하는지 본다. 안내 전체가 한 화면에 들어오지 않아도 두 줄이 함께 온전히 보이면 센다.
    /// 한 번 보였으면 다시 화면 밖으로 나가도 같은 연결 동안 남고, 연결이 바뀌면 다시 보여야 한다.
    @Test(.oneWindow) func aLongNoticeCountsOnceItsCommitAndBranchAreOnScreen() async throws {
        let room = try await Room.open(history: 12), screen = ChatScreen(room.model)
        defer { screen.close(); room.close() }
        try await screen.reachBottom()
        try screen.scrollUp(by: 1500)
        let shown = try Offers.make(), branch = "대상 브랜치: \(shown.branch)"
        try await room.show([shown], seen: false, isLong: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!room.signs(shown), "안내 행 전체가 화면 밖이다")

        try await room.revealEdge(of: shown, on: screen)
        #expect(!room.signs(shown), "안내 행의 위 끝만 보인다")

        let line = try await screen.bring(branch, below: -8)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!room.signs(shown), "대상 브랜치 줄이 화면 아래 끝에 걸쳐 있다: \(line)")

        let whole = try await screen.bring(branch, below: -line.height - 2)
        try await Task.sleep(for: .milliseconds(300))
        let area = try #require(screen.area)
        #expect(screen.frame(of: Self.firstLine).map { $0.minY >= area.maxY } ?? true, "장면 불성립: 안내의 첫 줄까지 한 화면에 들어왔다")
        #expect(room.signs(shown), "커밋과 대상 브랜치가 보인다: \(whole) / \(area)")

        try screen.scrollUp(by: 1500)
        try await Task.sleep(for: .milliseconds(300))
        #expect(room.signs(shown), "보인 뒤에 화면 밖으로 나갔다")

        // 같은 서버로 다시 이어지면 읽던 자리에서 열린다. 그 아래에 있는 안내는 새 연결에서 아직 보이지 않았다.
        await room.model.connectAndLoad()
        await room.rig.h.waitReady()
        try await Task.sleep(for: .milliseconds(700))
        try #require(try #require(screen.distance) > 600, "장면 불성립: 읽던 자리에서 열리지 않았다")
        #expect(!room.signs(shown), "연결이 바뀐 뒤 다시 보이지 않았다")
        try await screen.bring(branch, below: -line.height - 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(room.signs(shown), "새 연결에서 다시 보였다")
    }

    /// 답이 길어지는 사이에 온 안내. 맨 아래를 보고 있었으면 목록이 따라 내려가 두 줄이 보인다. 지난 글을 읽고 있었으면 그 자리가 움직이지
    /// 않으므로, 내려가서 보기 전에는 보인 것이 아니다.
    @Test(.oneWindow, arguments: [false, true]) func aNoticeArrivingWhileAReplyGrowsCountsWhereTheListIs(isReading: Bool) async throws {
        // 움직임을 끄면 아래에 다른 글이 붙은 답은 따라가지 않으므로, 따라가는 경우는 켜고 본다.
        let room = try await Room.open(history: 12), screen = ChatScreen(room.model, moves: !isReading), talk = room.rig.talk
        defer { screen.close(); room.close() }
        try await screen.reachBottom()
        let reply = talk.addReply("쓰는 중", id: "msg_grow", state: "streaming")
        talk.emit("message.created", talk.createdEvent(reply), to: room.server)
        try await room.grow(reply)
        try await screen.reachBottom()
        if isReading {
            try screen.scrollUp(by: 1500)
            try await Task.sleep(for: .milliseconds(300))
        }
        let place = try #require(screen.top), shown = try Offers.make(), branch = "대상 브랜치: \(shown.branch)"
        try await room.show([shown], seen: false)
        for _ in 0..<3 {
            try await room.grow(reply)
            try await Task.sleep(for: .milliseconds(200))
        }

        if isReading {
            try await Task.sleep(for: .milliseconds(500))
            #expect(abs(try #require(screen.top) - place) <= 1, "읽던 자리가 움직였다: \(place) → \(screen.top ?? -1)")
            #expect(!room.signs(shown), "화면 아래에 있는 안내다")
            let line = try await screen.bring(branch, below: 0)
            try await screen.bring(branch, below: -line.height - 2)
            try await Task.sleep(for: .milliseconds(300))
        } else {
            #expect(await waitUntil(timeout: .seconds(15)) {
                guard let top = screen.top, top > place + 300, let line = screen.frame(of: branch), let area = screen.area else { return false }
                return area.contains(line)
            }, "목록이 안내까지 따라 내려가지 않았다: \(place) → \(screen.top ?? -1), 남은 거리 \(screen.distance ?? -1)")
        }
        #expect(room.signs(shown), "두 줄이 보이는데 서명하지 않는다")
    }

    /// 맨 아래를 보고 있을 때 온 안내는 올라오며 나타난다. 움직임이 끝나면 두 줄이 제자리에 온전히 보인 것이다. 창에 보이는 이름은 글자 그대로다.
    @Test(.oneWindow, arguments: [(false, "main"), (true, "main"), (false, "feature/_draft_")])
    func aNoticeArrivingWithMotionCountsOnceItHasSettled(isLong: Bool, branch: String) async throws {
        let room = try await Room.open(history: 12), screen = ChatScreen(room.model, moves: true)
        defer { screen.close(); room.close() }
        try await screen.reachBottom()
        let shown = try Offers.make(branch: branch)
        try await room.show([shown], seen: false, isLong: isLong)
        #expect(await waitUntil(timeout: .seconds(15)) { room.signs(shown) }, "보이는 안내인데 서명하지 않는다")
        let line = try #require(screen.frame(of: "대상 브랜치: \(shown.branch)")), area = try #require(screen.area)
        #expect(area.contains(line), "\(line) / \(area)")
    }

    /// 안내 글의 첫 줄에 있는 글.
    fileprivate static let firstLine = "푸시 준비가 됐습니다"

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
    private let moves: Bool

    /// `moves`면 말풍선의 움직임을 켠다. 나머지 시험은 자리만 보므로 끈다.
    init(_ model: TerminalModel, covered: Bool = false, moves: Bool = false) {
        self.model = model
        self.moves = moves
        window = RowInteraction.show(Self.view(model, covered: covered, moves: moves), size: CGSize(width: 520, height: 560))
    }

    func close() { RowInteraction.close(window) }

    /// 다른 화면이 채팅을 덮는다. `TerminalRootView`가 하는 것처럼 뷰는 그대로 두고 막는다.
    func cover(_ covered: Bool) {
        (window.contentView as? NSHostingView<AnyView>)?.rootView = Self.view(model, covered: covered, moves: moves)
    }

    private static func view(_ model: TerminalModel, covered: Bool, moves: Bool) -> AnyView {
        AnyView(ChatView(model: model).disabled(covered).environment(\.appearsActive, true)
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, !moves).memoryPhotos())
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

    /// 목록의 처음에서 보이는 자리까지의 거리.
    var top: CGFloat? {
        guard let list, let document = list.documentView else { return nil }
        let visible = list.documentVisibleRect
        return document.isFlipped ? visible.minY : document.frame.height - visible.maxY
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

    /// 목록의 보이는 영역(화면 좌표, 위가 큰 값).
    var area: CGRect? { list.map { window.convertToScreen($0.convert($0.bounds, to: nil)) } }

    /// 그 글이 적힌 요소의 틀(화면 좌표). 그려지지 않았으면 없다.
    func frame(of text: String) -> CGRect? { RowInteraction.nodes(window).first { $0.text?.contains(text) == true }?.frame }

    /// 아래에 있는 그 글의 위 끝이 보이는 영역의 아래 끝에서 `gap`만큼 아래에 놓일 때까지 내려간다. 움직이는 동안 목록이 높이를 다시 어림하므로
    /// 되풀이해 맞춘다. 맞춘 뒤의 틀을 돌려준다.
    @discardableResult
    func bring(_ text: String, below gap: CGFloat) async throws -> CGRect {
        for _ in 0..<60 {
            let area = try #require(area), frame = frame(of: text)
            let left = frame.map { area.minY - $0.maxY - gap } ?? 100
            if let frame, abs(left) <= 1 { return frame }
            try scrollUp(by: -left)
            try await Task.sleep(for: .milliseconds(60))
        }
        throw Missed(text: text)
    }

    struct Missed: Error { let text: String }
}

extension ApprovalSigning {
    /// 지금 이 맥의 입력칸에서 푸시하라고 말하면 서명하는가. 화면에 글이나 안내를 붙이지 않고 서명도 보내지 않는다.
    func wouldSign(_ offer: StudioApproval, notice: String, server: PluginClient?) -> Bool {
        let id = UUID().uuidString, told = onUnseen
        onUnseen = {}
        defer { onUnseen = told }
        sending(clientID: id, offers: [offer], notices: [offer.approvalID: notice])
        accepted(clientID: id, messageID: "msg_\(id)")
        let task = handle(StudioSignRequest(messageID: "msg_\(id)", approvalID: offer.approvalID), server: server)
        task?.cancel()
        return task != nil
    }
}

extension Room {
    fileprivate func signs(_ record: StudioApproval) -> Bool {
        signing.wouldSign(record, notice: Offers.notice(record), server: model.pluginClient)
    }

    /// 화면 아래에 있는 안내 글로 조금씩 내려가, 그 글을 읽은 것으로 세는 첫 순간(2포인트 안쪽)에 멈춘다. 첫 줄도 아직 보이지 않는다.
    fileprivate func revealEdge(of record: StudioApproval, on screen: ChatScreen) async throws {
        let model = model, server = server
        let seq = try #require(model.messages.items.first { $0.id == Offers.notice(record) }).seq
        func isRead() -> Bool { server.sent("POST", "/topics/topic_a/read").contains { $0.json["seq"] == .number(Double(seq)) } }
        try await screen.bring(ApprovalSigningTests.firstLine, below: 48)
        try #require(!isRead(), "장면 불성립: 안내 행이 이미 보인다")
        for _ in 0..<24 where !isRead() {
            try screen.scrollUp(by: -2)
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(isRead(), "윗부분만 걸친 글도 읽은 것으로 세던 판정이 바뀌었다")
        let line = try #require(screen.frame(of: ApprovalSigningTests.firstLine)), area = try #require(screen.area)
        try #require(line.maxY <= area.minY, "장면 불성립: 안내의 첫 줄까지 보인다. \(line) / \(area)")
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
