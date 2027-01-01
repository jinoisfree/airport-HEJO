// 엔터 직후 표시와 끼어든 글의 순서(chat-order-instant 갈래 T, 모델 수준). 기대값의 원본은
// docs/changes/chat-order-instant/handoff.md 3절과 docs/api-contract.md 6절 '끼워 넣은 글의 순서(moved)'다.
// 모의 서버(`MockHejoServer`)만 쓴다. 응답을 붙잡아 두고(`MockGate`) 화면이 그리는 줄(`chatRows`)과 입력칸을 본다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 서버가 가진 대화 하나. 계약대로 글을 저장하고, 끼어든 글이면 진행 중인 답을 맨 끝 번호로 옮긴다.
/// 같은 `client_message_id`는 한 번만 저장하고 같은 결과를 돌려준다(멱등 응답).
final class SendConversation: @unchecked Sendable {
    private struct Entry {
        let id: String
        var seq: Int
        let isUser: Bool
        var text: String
        var state: String
        var delivery: String?
        var nextDelta = 0
    }

    /// 저장된 내 글 하나: 전송 응답과 `message.created` 이벤트.
    struct Stored: Sendable {
        let messageID: String
        let response: String
        let event: String
    }

    let topicID: String
    let profile: String
    /// 거짓이면 `moved`·`client_message_id`를 모르는 옛 서버.
    private let isCurrent: Bool
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var stored: [String: Stored] = [:]
    private var scripted: [MockReply] = []
    private var lastSeq = 0
    private var eventCount = 0

    init(topicID: String = "topic_a", profile: String = "atlas", isCurrent: Bool = true) {
        self.topicID = topicID
        self.profile = profile
        self.isCurrent = isCurrent
    }

    var route: String { "/topics/\(topicID)/messages" }

    func install(_ server: MockHejoServer) {
        server.plugin("GET", route) { _ in .ok(self.page()) }
        server.plugin("POST", route) { request in self.reply(to: request) }
    }

    // MARK: 대화 만들기

    @discardableResult
    func addUser(_ text: String, id: String) -> String { add(text, id: id, isUser: true, state: "completed") }

    /// 직원 답을 더한다. 화면에 알리려면 `createdEvent`를 보낸다.
    @discardableResult
    func addReply(_ text: String, id: String, state: String = "completed") -> String { add(text, id: id, isUser: false, state: state) }

    private func add(_ text: String, id: String, isUser: Bool, state: String) -> String {
        lock.withLock {
            lastSeq += 1
            entries.append(Entry(id: id, seq: lastSeq, isUser: isUser, text: text, state: state, delivery: isUser ? nil : "dlv_\(id)",
                                 nextDelta: text.isEmpty ? 0 : 1))
        }
        return id
    }

    /// 직원 답의 `message.created`.
    func createdEvent(_ id: String) -> String {
        lock.withLock { #"{"topic_id":"\#(topicID)","message":\#(json(id)),"deliveries":[]}"# }
    }

    /// 진행 중인 답을 끝내고 그 `message.completed`를 돌려준다.
    func finish(_ id: String) -> String {
        lock.withLock {
            for index in entries.indices where entries[index].id == id { entries[index].state = "completed" }
            return EventJSON.completed(
                topic: topicID, message: json(id),
                delivery: Fixture.delivery("dlv_\(id)", message: "msg_u1", profile: profile, state: "done", reply: id))
        }
    }

    /// 답에 글(정하지 않으면 한 글자)을 잇고 그 `message.delta`와 이어진 글을 돌려준다.
    func extend(_ id: String, by piece: String = "·") -> (event: String, text: String) {
        lock.withLock {
            var text = ""
            var deltaIndex = 0
            for index in entries.indices where entries[index].id == id {
                deltaIndex = entries[index].nextDelta
                entries[index].nextDelta += 1
                entries[index].text += piece
                text = entries[index].text
            }
            return (
                #"{"topic_id":"\#(topicID)","message_id":"\#(id)","delivery_id":"dlv_\#(id)","author_profile":"\#(profile)","index":\#(deltaIndex),"text":"\#(Self.escaped(piece))"}"#,
                text)
        }
    }

    var lastReplyID: String? { lock.withLock { entries.last { !$0.isUser }?.id } }

    /// 그 본문으로 저장된 내 글 수.
    func storedCount(_ text: String) -> Int { lock.withLock { entries.filter { $0.isUser && $0.text == text }.count } }

    // MARK: 전송

    /// 다음 전송 요청에 줄 응답(실패 등). 준 차례대로 한 번씩 쓴다.
    func script(_ reply: MockReply) { lock.withLock { scripted.append(reply) } }

    /// 요청을 저장한다. 응답을 붙잡아 둔 채 부르면 '저장은 됐는데 응답이 아직인' 상태가 된다.
    @discardableResult
    func commit(_ request: MockRequest) -> Stored {
        func text(_ key: String) -> String? { if case .string(let value)? = request.json[key] { value } else { nil } }
        return store(text: text("text") ?? "", clientMessageID: text("client_message_id") ?? "", mode: text("mode"))
    }

    @discardableResult
    func store(text: String, clientMessageID: String, mode: String?) -> Stored {
        lock.withLock {
            if let known = stored[clientMessageID] { return known }
            let id = "msg_s\(stored.count + 1)"
            lastSeq += 1
            entries.append(Entry(id: id, seq: lastSeq, isUser: true, text: text, state: "completed", delivery: nil))
            var delivery = Fixture.delivery("dlv_\(id)", message: id, profile: profile, state: "queued")
            var extra = ""
            if mode == "steer", let index = entries.firstIndex(where: { $0.state == "streaming" }) {
                delivery = Fixture.delivery("dlv_\(id)", message: id, profile: profile, state: "running", reply: entries[index].id)
                if isCurrent {
                    lastSeq += 1
                    entries[index].seq = lastSeq
                    extra = #","moved":[{"message_id":"\#(entries[index].id)","seq":\#(lastSeq)}]"#
                }
            }
            let message = json(id)
            let sender = isCurrent ? #","client_message_id":"\#(clientMessageID)""# : ""
            let result = Stored(
                messageID: id,
                response: #"{"message":\#(message),"deliveries":[\#(delivery)],"recipient_rule":"lead"\#(extra)}"#,
                event: #"{"topic_id":"\#(topicID)","message":\#(message),"deliveries":[\#(delivery)]\#(sender)\#(extra)}"#)
            stored[clientMessageID] = result
            return result
        }
    }

    private func reply(to request: MockRequest) -> MockReply {
        if let next = lock.withLock({ scripted.isEmpty ? nil : scripted.removeFirst() }) { return next }
        return .created(commit(request).response)
    }

    /// 열려 있는 이벤트 스트림으로 보낸다. 이벤트 번호는 겹치지 않는다.
    func emit(_ name: String, _ data: String, to server: MockHejoServer) {
        let number = lock.withLock { eventCount += 1; return eventCount }
        server.emit(name, id: "e-send-\(number)", data: data)
    }

    // MARK: JSON(잠근 채 부른다)

    private func page() -> String {
        lock.withLock { Fixture.page(entries.sorted { $0.seq < $1.seq }.map { json($0.id) }) }
    }

    private func json(_ id: String) -> String {
        guard let entry = entries.first(where: { $0.id == id }) else { return "null" }
        return Fixture.message(
            entry.id, topic: topicID, seq: entry.seq, user: entry.isUser, profile: profile, text: Self.escaped(entry.text),
            state: entry.state, delivery: entry.delivery)
            .replacingOccurrences(of: #""recipients":["atlas"]"#, with: #""recipients":["\#(profile)"]"#)
    }

    /// JSON 문자열 안에 넣을 수 있게 이스케이프한다.
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
    }
}

/// `client_message_id`를 `cmid_1`부터 차례로 준다.
final class SendIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> String { lock.withLock { count += 1; return "cmid_\(count)" } }
}

/// 대화 하나를 연 모델과 그 서버. 창 시험(`InstantSendWindowTests`)도 같은 것을 쓴다.
@MainActor
struct SendRig {
    let h: TerminalHarness
    let talk: SendConversation

    var model: TerminalModel { h.model }
    var posts: [MockRequest] { h.server.sent("POST", talk.route) }
    var postedTexts: [String?] { posted("text") }
    var postedIDs: [String?] { posted("client_message_id") }
    /// 전송 방식. 요청에 없으면 `nil`.
    var postedModes: [String?] { posted("mode") }

    private func posted(_ key: String) -> [String?] {
        posts.map { request -> String? in
            if case .string(let value)? = request.json[key] { return value }
            return nil
        }
    }

    /// 화면에 그려지는 순서. 내 글은 본문, 직원 답은 id다.
    var order: [String] { model.chatRows.map { $0.message.authorKind == .user ? $0.message.text : $0.message.id } }

    func rows(of text: String) -> [ChatRow] { model.chatRows.filter { $0.message.authorKind == .user && $0.message.text == text } }

    /// 화면용 id, 서버 id, 순번을 묶은 표식(실시간 줄과 다시 읽은 줄의 비교).
    var marks: [String] { model.chatRows.map { "\($0.id)|\($0.message.id)|\($0.message.seq)" } }

    /// 지금부터 오는 전송 요청의 응답을 붙잡는다.
    func holdPosts() -> MockGate { h.server.gate("POST", talk.route) }

    func close() {
        model.shutdown()
        h.cleanup()
    }

    /// 주제 A: 첫 질문과 직원 답 `msg_run`(기본은 쓰는 중).
    static func make(running: Bool = true, isCurrent: Bool = true) async -> SendRig {
        let talk = SendConversation(isCurrent: isCurrent)
        talk.addUser("첫글", id: "msg_u1")
        talk.addReply("쓰는 중인 답", id: "msg_run", state: running ? "streaming" : "completed")
        let h = await TerminalHarness.make { talk.install($0) }
        let ids = SendIDs()
        h.model.makeClientMessageID = { ids.next() }
        return SendRig(h: h, talk: talk)
    }

    /// 글을 쓰고 엔터를 친다. 그 줄이 보일 때까지 기다리며, 보이는 순간 입력칸이 비어 있는지 확인한다.
    func press(_ text: String, mode: SendMode? = nil) async throws -> Task<Bool, Never> {
        let model = model
        model.setDraftText(text)
        try #require(model.canSendDraft, "보낼 수 없는 상태다: \(text)")
        let send = Task { await model.sendDraft(mode: mode) }
        try #require(await waitUntil { rows(of: text).count == 1 }, "보낸 글이 보이지 않는다: \(text) / \(order)")
        #expect(model.draft.text.isEmpty, "글이 보이는데 입력칸에 남아 있다: \(model.draft.text)")
        return send
    }

    func emitCreated(_ stored: SendConversation.Stored) { talk.emit("message.created", stored.event, to: h.server) }

    /// 앞선 이벤트가 처리될 때까지 기다린다. 완료된 답에도 늦은 활동은 합쳐지지만 본문 조각은 붙지 않는다.
    func fence() async throws {
        let id = try #require(talk.lastReplyID)
        let mark = UUID().uuidString
        let event = EventJSON.activity(topic: talk.topicID, message: id, delivery: "dlv_\(id)",
                                       Fixture.activity(mark, name: "read_file", state: "done"))
        talk.emit("message.activity", event, to: h.server)
        let model = model
        try #require(await waitUntil { model.messages.items.first { $0.id == id }?.activities.contains { $0.id == mark } == true }, "이벤트가 처리되지 않았다")
    }

    /// 조건이 참이 될 때까지 그 글의 줄 수를 계속 센다(두 줄이 되거나 사라지는 순간을 잡는다).
    func lineCounts(of text: String, until condition: @MainActor () -> Bool) async throws -> Set<Int> {
        var counts: Set<Int> = []
        try #require(await waitUntil {
            counts.insert(rows(of: text).count)
            return condition()
        }, "기다리던 상태가 되지 않았다: \(order)")
        return counts
    }

    /// 그 글이 서버 글로 바뀌었다.
    func isConfirmed(_ text: String) -> Bool { rows(of: text).allSatisfy { !$0.isLocal } && !rows(of: text).isEmpty }
}

@Suite(.serialized) @MainActor struct InstantSendTests {
    // MARK: AC-01 끼어든 글의 순서

    @Test func legacyMovedWithDefaultMode() async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        let send = try await rig.press("새 질문")
        #expect(await send.value)
        try #require(await waitUntil { rig.isConfirmed("새 질문") })
        #expect(rig.postedModes == ["queue"])
        #expect(rig.order == ["첫글", "msg_run", "새 질문"])
        let explicit = try await rig.press("직접 끼움", mode: .steer)
        #expect(await explicit.value)
        try #require(await waitUntil { rig.isConfirmed("직접 끼움") })
        #expect(rig.postedModes == ["queue", "steer"])
        #expect(rig.order == ["첫글", "새 질문", "직접 끼움", "msg_run"])
        #expect(rig.model.chatRows.map(\.message.seq) == [1, 3, 4, 5])
    }

    // 0.8.20의 moved가 오면 그때 이동한다. 응답 뒤, 이벤트 뒤, 다시 읽은 목록이 같다.
    @Test(arguments: [(count: 1, seqs: [1, 3, 4]), (count: 2, seqs: [1, 3, 5, 6])])
    func ac01_onlyServerMoveRepositionsPublishedReply(count: Int, seqs: [Int]) async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        let model = rig.model
        let texts = Array(["둘째글", "셋째글"].prefix(count))
        for (index, text) in texts.enumerated() {
            let expected: [String] = ["첫글"] + Array(texts.prefix(index + 1)) + ["msg_run"]
            let gate = rig.holdPosts()
            let send = try await rig.press(text, mode: .steer)
            #expect(rig.order == ["첫글"] + Array(texts.prefix(index)) + ["msg_run", text], "응답 전에는 이미 보인 글을 옮기지 않는다")
            gate.open()
            #expect(await send.value)
            try #require(await waitUntil { rig.isConfirmed(text) })
            #expect(rig.order == expected, "응답 뒤 순서")
            // 뒤늦게 온 자기 글의 이벤트는 순서를 바꾸지 않는다.
            let request = try #require(rig.posts.last)
            rig.emitCreated(rig.talk.commit(request))
            try await rig.fence()
            #expect(rig.order == expected, "이벤트 뒤 순서")
        }
        #expect(rig.postedModes == Array(repeating: "steer", count: count))
        #expect(model.chatRows.map(\.message.seq) == seqs)

        let live = rig.marks
        let generation = model.messages.generation
        await model.messagesLoader?.reload()
        try #require(await waitUntil { model.messages.generation > generation })
        #expect(rig.marks == live, "다시 읽은 목록이 실시간 화면과 다르다")
    }

    // 다른 기기에서 끼어든 글은 이벤트로만 온다. 그때도 답 위에 놓인다.
    @Test func ac01_textSteeredFromAnotherDeviceIsPlacedAboveTheReply() async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        rig.emitCreated(rig.talk.store(text: "다른기기글", clientMessageID: "other_1", mode: "steer"))
        try await rig.fence()
        #expect(rig.order == ["첫글", "다른기기글", "msg_run"])
        #expect(rig.model.chatRows.map(\.message.seq) == [1, 3, 4])
        #expect(rig.model.draft.text.isEmpty)
    }

    // MARK: AC-03 엔터 직후 표시

    // 응답을 막아 둔 채 엔터를 치면 내 글이 보이고 입력칸이 비며, 다음 글을 바로 보낼 수 있다. 화면용 id는 서버 글로 바뀌어도 같다.
    @Test func ac03_textAppearsAndComposerClearsBeforeTheResponse() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let send = try await rig.press("바로보일글")
        let row = try #require(model.chatRows.last)
        #expect(row.isLocal && row.id == "cmid_1" && row.message.text == "바로보일글" && row.message.authorKind == .user)
        #expect(rig.order == ["첫글", "msg_run", "바로보일글"])
        #expect(model.isSending)
        #expect(!model.canSendDraft, "빈 입력칸")
        model.setDraftText("다음글")
        #expect(model.canSendDraft, "보내는 중에도 새 글은 보낼 수 있다")
        #expect(rig.rows(of: "바로보일글").first?.isLocal == true, "응답이 오기 전이어야 한다")

        gate.open()
        #expect(await send.value)
        try #require(await waitUntil { rig.isConfirmed("바로보일글") && !model.isSending })
        let confirmed = try #require(model.chatRows.last)
        #expect(confirmed.id == "cmid_1" && confirmed.message.id == "msg_s1")
        #expect(model.draft.text == "다음글", "보내는 사이 쓴 글은 그대로 둔다")
    }

    // MARK: AC-04 응답과 이벤트의 순서

    @Test(arguments: [false, true]) func ac04_oneLineWhicheverArrivesFirst(eventFirst: Bool) async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let send = try await rig.press("한줄글")
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        if eventFirst {
            rig.emitCreated(stored)
        } else {
            gate.open()
        }
        let untilConfirmed = try await rig.lineCounts(of: "한줄글") { rig.isConfirmed("한줄글") }
        #expect(untilConfirmed == [1])
        #expect(rig.rows(of: "한줄글").map(\.id) == ["cmid_1"])
        if eventFirst {
            gate.open()
        } else {
            rig.emitCreated(stored)
        }
        #expect(await send.value)
        try await rig.fence()
        let untilIdle = try await rig.lineCounts(of: "한줄글") { !model.isSending }
        #expect(untilIdle == [1])
        #expect(rig.rows(of: "한줄글").map(\.id) == ["cmid_1"], "화면용 id가 바뀌면 줄이 새로 만들어진다")
        #expect(model.chatRows.last?.message.id == stored.messageID)
        #expect(model.draft.text.isEmpty)
        #expect(rig.talk.storedCount("한줄글") == 1)
    }

    // MARK: AC-06 연달아 보내기

    @Test func ac06_textsPressedWhileSendingGoOutInOrderOneAtATime() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let texts = ["하나", "둘", "셋"]
        let gate = rig.holdPosts()
        var sends: [Task<Bool, Never>] = []
        for text in texts { sends.append(try await rig.press(text)) }
        #expect(rig.order == ["첫글", "msg_run"] + texts)
        try #require(await waitUntil { !rig.posts.isEmpty })
        #expect(rig.postedTexts == ["하나"], "앞 글의 응답 전에는 다음 글을 보내지 않는다")

        gate.open()
        for send in sends { #expect(await send.value) }
        #expect(rig.postedTexts == ["하나", "둘", "셋"])
        #expect(rig.postedIDs == ["cmid_1", "cmid_2", "cmid_3"])
        try #require(await waitUntil { texts.allSatisfy { rig.isConfirmed($0) } && !model.isSending })
        #expect(rig.order == ["첫글", "msg_run"] + texts)
        #expect(model.chatRows.suffix(3).map(\.id) == ["cmid_1", "cmid_2", "cmid_3"])
    }

    // 전송 방식은 요청 직전에 정한다: 기다리는 사이 답이 시작됐으면 끼어들기로 나가고, 그 답 위에 놓인다.
    @Test func ac06_waitingTextDecidesItsModeRightBeforeTheRequest() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let first = try await rig.press("하나", mode: .steer)
        let second = try await rig.press("둘", mode: .steer)
        try #require(await waitUntil { rig.posts.count == 1 })
        // 서버는 첫 글을 저장하고 답을 시작했지만 응답은 아직이다.
        rig.emitCreated(rig.talk.commit(rig.posts[0]))
        rig.talk.addReply("새 답", id: "msg_new", state: "streaming")
        rig.talk.emit("message.created", rig.talk.createdEvent("msg_new"), to: rig.h.server)
        try #require(await waitUntil { model.isRunning })
        gate.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(rig.postedModes == [nil, "steer"])
        try #require(await waitUntil { rig.isConfirmed("둘") })
        #expect(rig.order == ["첫글", "msg_run", "하나", "둘", "msg_new"])
    }

    // MARK: AC-07 실패

    /// 되돌린 글의 차례. 글 사이를 무엇으로 이었는지는 보지 않는다(시험 글에는 빈칸이 없다).
    private func words(_ rig: SendRig) -> [String] { rig.model.draft.text.split(whereSeparator: \.isWhitespace).map(String.init) }

    // 뒤에 기다리던 글은 보내지 않고, 그 사이 쓰던 글 앞에 친 순서대로 되돌린다.
    @Test func ac07_failureReturnsWaitingTextsInOrderBeforeWhatWasTyped() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        rig.talk.script(.error(500, code: "internal_error"))
        let gate = rig.holdPosts()
        var sends: [Task<Bool, Never>] = []
        for text in ["하나", "둘", "셋"] { sends.append(try await rig.press(text)) }
        model.setDraftText("쓰던글")
        gate.open()
        for send in sends { #expect(await send.value == false) }
        #expect(rig.postedTexts == ["하나"], "실패한 글 뒤의 글을 보냈다")
        #expect(rig.order == ["첫글", "msg_run"], "보내지 못한 말풍선이 남았다")
        #expect(words(rig) == ["하나", "둘", "셋", "쓰던글"])
        #expect(model.notice?.hasPrefix("보내지 못했어요") == true, "\(model.notice ?? "안내 없음")")
        #expect(!model.isSending && model.canSendDraft)
    }

    // 첨부도 되돌리고, 고치지 않은 같은 글은 같은 키로 다시 나간다. 보내는 사이 붙인 첨부는 뒤에 남는다.
    @Test func ac07_failureReturnsAttachmentsAndRetryKeepsTheKey() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        rig.h.server.plugin("POST", "/topics/topic_a/attachments") { request in
            guard case .string(let name)? = request.json["name"] else { return .error(400, code: "invalid_request") }
            return .created(#"{"id":"att_\#(name)","name":"\#(name)","mime":"text/plain","size":1,"kind":"file"}"#)
        }
        rig.talk.script(.failure(.cannotConnectToHost))
        rig.talk.script(.failure(.cannotConnectToHost))
        await model.attach([PendingFile(name: "a.txt", mime: "text/plain", data: Data([65]))])
        try #require(model.draft.uploadedAttachmentIDs == ["att_a.txt"])

        var gate = rig.holdPosts()
        let first = try await rig.press("파일글")
        #expect(model.draft.attachments.isEmpty, "보낸 첨부가 입력칸에 남아 있다")
        gate.open()
        #expect(await first.value == false)
        #expect(model.draft.text == "파일글" && model.draft.uploadedAttachmentIDs == ["att_a.txt"])
        #expect(rig.rows(of: "파일글").isEmpty)

        gate = rig.holdPosts()
        let second = try await rig.press("파일글")
        await model.attach([PendingFile(name: "b.txt", mime: "text/plain", data: Data([66]))])
        #expect(model.draft.uploadedAttachmentIDs == ["att_b.txt"])
        gate.open()
        #expect(await second.value == false)
        #expect(model.draft.text == "파일글" && model.draft.uploadedAttachmentIDs == ["att_a.txt", "att_b.txt"])
        #expect(rig.postedIDs == ["cmid_1", "cmid_1"])
        #expect(rig.posts.allSatisfy { $0.json["attachments"] == .array([.string("att_a.txt")]) })
    }

    // 브라우저 사진은 이름이 늘 같다. 새 사진을 올리는 사이 보내지 못한 글의 사진이 되돌아와도, 새 사진의 실패를 알리고 그 칩만 치운다.
    @Test func ac07_returnedPhotoIsNotTakenForTheNewOne() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let photo = PendingFile(name: "브라우저 화면.png", mime: "image/png", data: Data([1]))
        let path = "/topics/topic_a/attachments"
        rig.h.server.plugin("POST", path, .created(#"{"id":"att_first","name":"photo.png","mime":"image/png","size":1,"kind":"image"}"#))
        try #require(await model.attachBrowserPhoto(photo, topicID: "topic_a") == nil)

        rig.talk.script(.error(500, code: "internal_error"))
        let posts = rig.holdPosts()
        let send = try await rig.press("사진글")
        rig.h.server.plugin("POST", path, .error(500, code: "internal_error"))
        let uploads = rig.h.server.gate("POST", path)
        let attach = Task { await model.attachBrowserPhoto(photo, topicID: "topic_a") }
        try #require(await waitUntil { model.draft.attachments.count == 1 })
        posts.open()
        #expect(await send.value == false)
        #expect(model.draft.attachments.count == 2)
        uploads.open()
        #expect(await attach.value != nil, "올리지 못한 사진을 붙였다고 알렸다")
        #expect(model.draft.attachments.count == 1 && model.draft.uploadedAttachmentIDs == ["att_first"])
    }

    // 서버는 저장했는데 응답만 잃었다. 그 사이 답이 끝나 전송 방식이 달라져도 같은 키로 다시 보내 한 번만 저장된다.
    @Test(arguments: [SendMode.queue, .steer])
    func ac07_resendingAfterATimeoutStoresTheTextOnce(_ mode: SendMode) async throws {
        let rig = await SendRig.make(isCurrent: false)
        defer { rig.close() }
        let model = rig.model
        rig.talk.script(.failure(.timedOut))
        let gate = rig.holdPosts()
        let first = try await rig.press("다시보낼글", mode: mode)
        try #require(await waitUntil { rig.posts.count == 1 })
        rig.talk.commit(rig.posts[0])
        gate.open()
        #expect(await first.value == false)
        #expect(model.draft.text == "다시보낼글" && rig.rows(of: "다시보낼글").isEmpty)

        rig.talk.emit("message.completed", rig.talk.finish("msg_run"), to: rig.h.server)
        try #require(await waitUntil { !model.isRunning })
        let second = try await rig.press("다시보낼글")
        #expect(await second.value)
        #expect(rig.postedIDs == ["cmid_1", "cmid_1"])
        #expect(rig.postedModes == [mode.rawValue, nil])
        #expect(rig.talk.storedCount("다시보낼글") == 1)
        try #require(await waitUntil { rig.isConfirmed("다시보낼글") })
        #expect(rig.order == ["첫글", "msg_run", "다시보낼글"])
        #expect(model.draft.text.isEmpty && model.notice == nil)
    }

    // MARK: AC-08 시간 초과 뒤 도착한 이벤트

    // 되돌린 글을 고치지 않았으면 비우고, 고쳤으면 둔다. 어느 쪽이든 서버에 저장된 글은 한 줄로 보인다.
    @Test(arguments: [false, true]) func ac08_lateEventClearsOnlyAnUntouchedDraft(edited: Bool) async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        rig.talk.script(.failure(.timedOut))
        let gate = rig.holdPosts()
        let send = try await rig.press("늦은글")
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        gate.open()
        #expect(await send.value == false)
        try #require(model.draft.text == "늦은글")
        if edited { model.setDraftText("늦은글을 고침") }

        rig.emitCreated(stored)
        try await rig.fence()
        #expect(model.draft.text == (edited ? "늦은글을 고침" : ""))
        #expect(rig.order == ["첫글", "msg_run", "늦은글"])
        #expect(rig.isConfirmed("늦은글"))
        #expect(rig.posts.count == 1)
    }

    // 뒤에 친 글과 쓰던 글이 함께 되돌아왔어도, 저장된 글만 빼고 나머지는 둔다. 남겨 두면 같은 글이 두 번 간다.
    @Test func ac08_lateEventRemovesOnlyTheStoredTextFromAMergedDraft() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        rig.talk.script(.failure(.timedOut))
        let gate = rig.holdPosts()
        let first = try await rig.press("하나")
        let second = try await rig.press("둘")
        model.setDraftText("쓰던글")
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        gate.open()
        #expect(await first.value == false)
        #expect(await second.value == false)
        try #require(model.draft.text == "하나\n둘\n쓰던글")

        rig.emitCreated(stored)
        try await rig.fence()
        #expect(model.draft.text == "둘\n쓰던글")
        #expect(model.notice != nil, "아직 보내지 못한 글이 남아 있다")
        #expect(await model.sendDraft())
        #expect(rig.postedTexts == ["하나", "둘\n쓰던글"])
        #expect(rig.postedIDs.last == "cmid_3", "내용이 달라졌으므로 새 id다")
        #expect(rig.talk.storedCount("하나") == 1)
    }

    // 응답을 잃은 사이 답까지 끝났으면 '대기' 줄을 남기지 않는다.
    @Test func lostResponseDoesNotLeaveAFinishedDeliveryWaiting() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        rig.talk.script(.failure(.timedOut))
        let gate = rig.holdPosts()
        let send = try await rig.press("응답잃은글")
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        rig.emitCreated(stored)
        rig.talk.emit(
            "message.completed",
            EventJSON.completed(
                topic: rig.talk.topicID, message: Fixture.message("msg_quick", topic: rig.talk.topicID, seq: 9, text: "빠른 답"),
                delivery: Fixture.delivery("dlv_\(stored.messageID)", message: stored.messageID, profile: rig.talk.profile, state: "done", reply: "msg_quick")),
            to: rig.h.server)
        try await rig.fence()
        gate.open()
        #expect(await send.value, "이벤트로 서버가 받았음을 안다")
        #expect(model.draft.deliveries.isEmpty, "\(model.draft.deliveries)")
        #expect(model.notice == nil && model.draft.text.isEmpty)
    }

    // 응답이 늦어 답이 먼저 시작됐으면, 옛 '대기' 상태로 되돌리지 않는다.
    @Test func slowResponseDoesNotUndoANewerDeliveryState() async throws {
        let rig = await SendRig.make(running: false)
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let send = try await rig.press("응답느린글")
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        rig.emitCreated(stored)
        rig.talk.emit(
            "message.created",
            #"{"topic_id":"\#(rig.talk.topicID)","message":\#(Fixture.message("msg_quick", topic: rig.talk.topicID, seq: 9, text: "", state: "streaming", delivery: "dlv_\(stored.messageID)")),"deliveries":[]}"#,
            to: rig.h.server)
        try await rig.fence()
        gate.open()
        #expect(await send.value)
        #expect(model.draft.deliveries.map(\.state) == [.running])
    }

    // 다른 주제에 갔다가 돌아와 목록이 아직 비어 있어도, 칠 때 고른 끼워 넣기로 나간다.
    @Test func waitingSteerKeepsItsModeWhileTheListIsReloading() async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let first = try await rig.press("하나", mode: .steer)
        let second = try await rig.press("둘", mode: .steer)
        try #require(await waitUntil { rig.posts.count == 1 })
        model.submit(.selectTopic("topic_b"))
        try #require(await waitUntil { model.selectedTopicID == "topic_b" && model.messages.hasLoadedInitialPage })
        let page = rig.h.server.gate("GET", rig.talk.route)
        model.submit(.selectTopic("topic_a"))
        try #require(await waitUntil { model.selectedTopicID == "topic_a" })
        try #require(!model.messages.hasLoadedInitialPage)
        gate.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(rig.postedModes == ["steer", "steer"])
        page.open()
        try #require(await waitUntil { model.messages.hasLoadedInitialPage })
        #expect(rig.order == ["첫글", "하나", "둘", "msg_run"])
    }

    // MARK: AC-11 읽음

    // 전송되기 전에는 읽음이 아니다. 끼어든 글은 응답이 와서 진행 중인 답에 닿은 뒤에야, 대기 글은 응답 뒤에도 아직 읽음이 아니다.
    @Test(arguments: [(mode: SendMode.steer, readAfterResponse: true), (mode: SendMode.queue, readAfterResponse: false)])
    func ac11_unsentTextIsNotRead(mode: SendMode, readAfterResponse: Bool) async throws {
        let rig = await SendRig.make()
        defer { rig.close() }
        let model = rig.model
        func isRead() throws -> Bool? {
            let row = try #require(rig.rows(of: "읽음볼글").first)
            return model.readReceipts.isRead(messageID: row.message.id)
        }
        let gate = rig.holdPosts()
        let send = try await rig.press("읽음볼글", mode: mode)
        // 기록이 없으면(nil) 지난 글로 보고 '읽음'을 그리므로 false여야 한다.
        #expect(try isRead() == false)
        try #require(await waitUntil { rig.posts.count == 1 })
        #expect(try isRead() == false)
        gate.open()
        #expect(await send.value)
        try #require(await waitUntil { rig.isConfirmed("읽음볼글") })
        #expect(try isRead() == readAfterResponse)
    }

    // MARK: AC-13 옛 서버

    // `moved`와 `client_message_id`가 없는 서버: 끼어든 글은 지금처럼 답 아래에 한 줄로 남고, 다시 읽어도 같다.
    @Test(arguments: [false, true]) func ac13_oldServerWithoutNewFieldsKeepsWorking(eventFirst: Bool) async throws {
        let rig = await SendRig.make(isCurrent: false)
        defer { rig.close() }
        let model = rig.model
        let gate = rig.holdPosts()
        let send = try await rig.press("옛서버글", mode: .steer)
        try #require(await waitUntil { rig.posts.count == 1 })
        let stored = rig.talk.commit(rig.posts[0])
        if eventFirst {
            rig.emitCreated(stored)
            try await rig.fence()
        }
        gate.open()
        #expect(await send.value)
        if !eventFirst {
            rig.emitCreated(stored)
            try await rig.fence()
        }
        try #require(await waitUntil { rig.rows(of: "옛서버글").count == 1 && rig.isConfirmed("옛서버글") })
        #expect(rig.order == ["첫글", "msg_run", "옛서버글"])
        #expect(model.chatRows.map(\.message.seq) == [1, 2, 3])
        #expect(model.draft.text.isEmpty && !model.isSending)

        let generation = model.messages.generation
        await model.messagesLoader?.reload()
        try #require(await waitUntil { model.messages.generation > generation })
        #expect(rig.order == ["첫글", "msg_run", "옛서버글"])
    }
}
