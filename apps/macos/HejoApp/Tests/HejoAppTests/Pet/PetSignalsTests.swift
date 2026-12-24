// HejoCore 상태 → 펫 자세 입력 매핑 시험.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite struct PetSignalsTests {
    // 규칙: 서버에 연결되어 있지 않으면 어떤 상태가 남아 있어도 신호는 모두 꺼진다(쉬기).
    @Test func disconnectedMeansNoSignals() {
        let snapshot = PetFixtures.snapshot(connected: false, projects: [PetFixtures.project(.delayed)], pending: [PetFixtures.approval()])
        #expect(PetSignals(snapshot) == PetSignals())
    }

    // 규칙: 대기 중인 허락·질문이 하나라도 있으면 asked(폰 흔들기).
    @Test func pendingMeansAsked() {
        #expect(PetSignals(PetFixtures.snapshot(pending: [PetFixtures.approval()])).asked)
        #expect(PetSignals(PetFixtures.snapshot(pending: [PetFixtures.question()])).asked)
        #expect(!PetSignals(PetFixtures.snapshot()).asked)
    }

    // 규칙: DELAYED 프로젝트는 오류, BOARDING 프로젝트는 작업 중. 다른 상태(OPEN·HOLDING·DEPARTED)는 둘 다 아니다.
    @Test func projectStatusChoosesFailedOrWorking() {
        let delayed = PetSignals(PetFixtures.snapshot(projects: [PetFixtures.project(.delayed)]))
        #expect(delayed.failed && !delayed.working && delayed.taskState == .failed)
        let boarding = PetSignals(PetFixtures.snapshot(projects: [PetFixtures.project(.boarding)]))
        #expect(boarding.working && !boarding.failed && boarding.taskState == .running)
        for status in [ProjectStatus.open, .holding, .paging, .departed] {
            let signals = PetSignals(PetFixtures.snapshot(projects: [PetFixtures.project(status)]))
            #expect(!signals.failed && !signals.working && signals.taskState == .idle, "\(status)")
        }
    }

    // 규칙: 쓰는 중인 직원 답이 있거나, 내가 보낸 말이 마지막이고 그 주제가 BOARDING이면 답 대기(컴퓨터).
    @Test func awaitingReplyRules() {
        #expect(PetSignals(PetFixtures.snapshot(last: PetFixtures.message("m1", state: .streaming), streaming: true)).awaitingReply)
        #expect(PetSignals(PetFixtures.snapshot(last: PetFixtures.message("m2", fromUser: true), topicStatus: .boarding)).awaitingReply)
        #expect(!PetSignals(PetFixtures.snapshot(last: PetFixtures.message("m3", fromUser: true), topicStatus: .departed)).awaitingReply)
        #expect(!PetSignals(PetFixtures.snapshot(last: PetFixtures.message("m4"), topicStatus: .boarding)).awaitingReply)
    }

    // 규칙: '내 답 필요 N'은 답이 필요한 주제 수다(같은 주제의 항목 여럿은 하나).
    @Test func attentionCountCountsTopics() {
        let snapshot = PetFixtures.snapshot(pending: [PetFixtures.approval("a", topic: "t1"), PetFixtures.question("b", topic: "t1"), PetFixtures.approval("c", topic: "t2")])
        #expect(snapshot.attentionCount == 2)
    }

    // T-A2(hejo-v1-4 AC-10·13): 숫자 배지는 대기 항목과 카드 대기를 합친 서로 다른 주제 수. 카드 대기만으로는 asked가 켜지지 않는다.
    @Test func t_a2_attentionCountIncludesCardTopicsButAskedDoesNot() {
        var both = PetFixtures.snapshot(pending: [PetFixtures.approval("a", topic: "A")])
        both.cardTopicIDs = ["A", "B"]
        #expect(both.attentionCount == 2)

        var cardsOnly = PetFixtures.snapshot(connected: true, pending: [])
        cardsOnly.cardTopicIDs = ["B"]
        #expect(cardsOnly.attentionCount == 1)
        #expect(PetSignals(cardsOnly).asked == false)
    }

    // REQ-02(계약 6·8절): 헤드가 맡긴 일의 대기는 직원 주제가 여럿이어도 답할 주제(헤드의 원래 주제) 하나로 센다.
    @Test func attentionCountUsesTheAnswerTopic() {
        func delegated(_ pending: Pending) -> Pending {
            let origin = PendingOrigin(topicID: "topic_head", projectID: "proj_head", messageID: "m1")
            switch pending {
            case .approval(var item): item.origin = origin; return .approval(item)
            case .question(var item): item.origin = origin; return .question(item)
            }
        }
        var snapshot = PetFixtures.snapshot(pending: [
            delegated(PetFixtures.approval("a", topic: "t1")), delegated(PetFixtures.question("b", topic: "t2", profile: "beta")),
        ])
        #expect(snapshot.attentionCount == 1)
        // 헤드 주제의 카드·인증 대기와 겹쳐도 하나다.
        snapshot.cardTopicIDs = ["topic_head"]
        snapshot.secureInputs = [SecureInputRequest(id: "s1", mode: .wait, label: "인증", origin: "https://example.com", expires: 0)]
        snapshot.secureInputTopicID = "topic_head"
        #expect(snapshot.attentionCount == 1)
        // 사용자가 직원 주제에 직접 쓴 글의 대기는 그 주제로 센다.
        snapshot.pending.append(PetFixtures.approval("c", topic: "t1"))
        #expect(snapshot.attentionCount == 2)
    }

    // 규칙: 보낸 직후 손 흔들기는 지금 주제에 사용자 메시지가 새로 생길 때만. 처음 읽어 온 것과 주제 바뀜은 제외.
    @Test func sendDetectorWavesOnlyForNewUserMessage() {
        var detector = PetSendDetector()
        let u1 = PetFixtures.message("u1", fromUser: true), u2 = PetFixtures.message("u2", seq: 2, fromUser: true)
        let u9 = PetFixtures.message("u9", topic: "t2", fromUser: true)
        let fired1 = detector.update(loaded([u1]))
        #expect(!fired1)     // 처음 읽음
        let fired2 = detector.update(loaded([u1]))
        #expect(!fired2)     // 그대로
        let fired3 = detector.update(loaded([u1, u2]))
        #expect(fired3)   // 새로 보냄
        let fired4 = detector.update(loaded([u1, u2, PetFixtures.message("a1", seq: 3)]))
        #expect(!fired4)              // 직원 답은 아님
        let fired5 = detector.update(loaded([u9], topic: "t2"))
        #expect(!fired5)   // 주제 바뀜
        let fired6 = detector.update(loaded([u9, PetFixtures.message("u10", topic: "t2", seq: 2, fromUser: true)], topic: "t2"))
        #expect(fired6)
    }

    /// 첫 페이지를 읽은 목록(표시 순서)의 스냅샷.
    private func loaded(_ items: [PetSnapshot.Message], topic: String = "t1") -> PetSnapshot {
        var value = PetFixtures.snapshot(last: items.last, streaming: items.contains { $0.state == .streaming })
        value.selectedTopicID = topic
        value.messagesLoaded = true
        let mine = items.last { $0.fromUser }
        value.lastUserMessageID = mine?.id; value.lastUserMessageSeq = mine?.seq
        return value
    }

    /// 고른 주제의 목록을 아직 읽는 중(비어 있음).
    private func loading(topic: String = "t1") -> PetSnapshot {
        var value = PetFixtures.snapshot()
        value.selectedTopicID = topic
        return value
    }

    // AC-12: 끼어든 글은 진행 중인 답 위에 놓여 마지막 메시지가 아니어도 글마다 한 번 흔든다. 답이 더 아래로 옮겨지거나 끝나도 다시 흔들지 않는다.
    @Test func sendDetectorWavesOncePerSteeredMessage() {
        func mine(_ id: String, _ seq: Int) -> PetSnapshot.Message { PetFixtures.message(id, seq: seq, fromUser: true) }
        func reply(_ seq: Int, _ state: MessageState = .streaming) -> PetSnapshot.Message { PetFixtures.message("a1", seq: seq, state: state) }
        var detector = PetSendDetector()
        let steps: [(items: [PetSnapshot.Message], waves: Bool)] = [
            ([mine("u1", 1), reply(2)], false),                                             // 처음 읽음
            ([mine("u1", 1), mine("u2", 3), reply(4)], true),                               // 끼어듦
            ([mine("u1", 1), mine("u2", 3), reply(4)], false),                              // 재발행
            ([mine("u1", 1), mine("u2", 3), mine("u3", 5), reply(6)], true),                // 두 번째 끼어듦
            ([mine("u1", 1), mine("u2", 3), mine("u3", 5), reply(7)], false),               // 답만 아래로
            ([mine("u1", 1), mine("u2", 3), mine("u3", 5), reply(7, .completed)], false),   // 답 끝남
        ]
        for (index, step) in steps.enumerated() {
            let fired = detector.update(loaded(step.items))
            #expect(fired == step.waves, "\(index)")
        }
    }

    // 규칙: 읽는 중인 빈 목록 뒤에 온 첫 페이지는 새 글이 아니다. 같은 주제가 잠깐 비었다 다시 채워져도 흔들지 않는다.
    @Test func sendDetectorIgnoresLoadingAndRefill() {
        let old = [PetFixtures.message("u1", fromUser: true), PetFixtures.message("a1", seq: 2)]
        let other = [PetFixtures.message("u9", topic: "t2", seq: 9, fromUser: true)]
        var detector = PetSendDetector()
        let steps = [loading(), loaded(old), loading(), loaded(old), loading(topic: "t2"), loaded(other, topic: "t2"), loading(), loaded(old)]
        for (index, step) in steps.enumerated() {
            let fired = detector.update(step)
            #expect(!fired, "\(index)")
        }
        let sent = detector.update(loaded(old + [PetFixtures.message("u2", seq: 3, fromUser: true)]))
        #expect(sent)
    }

    // 규칙: 첫 페이지에 직원 글만 있을 때 위쪽에서 이어 받은 내 옛 글에는 흔들지 않고, 그 뒤 끼어든 글에는 흔든다.
    // 내 마지막 글이 목록에서 빠져 더 옛 글이 드러나거나 다시 돌아와도 흔들지 않는다.
    @Test func sendDetectorIgnoresOlderMessages() {
        let old = PetFixtures.message("u3", seq: 3, fromUser: true)
        let sent = PetFixtures.message("u51", seq: 51, fromUser: true)
        var detector = PetSendDetector()
        let steps: [(items: [PetSnapshot.Message], waves: Bool)] = [
            ([PetFixtures.message("a50", seq: 50, state: .streaming)], false),
            ([old, PetFixtures.message("a50", seq: 50, state: .streaming)], false),
            ([old, sent, PetFixtures.message("a50", seq: 52, state: .streaming)], true),
            ([old], false),
            ([old, sent, PetFixtures.message("a50", seq: 52)], false),
        ]
        for (index, step) in steps.enumerated() {
            let fired = detector.update(loaded(step.items))
            #expect(fired == step.waves, "\(index)")
        }
    }

    // 규칙: 비어 있는 것을 확인한 주제에서 보낸 첫 글에는 흔든다.
    @Test func sendDetectorWavesForFirstMessageInEmptyTopic() {
        var detector = PetSendDetector()
        let opened = detector.update(loading())
        let empty = detector.update(loaded([]))
        let sent = detector.update(loaded([PetFixtures.message("u1", fromUser: true)]))
        #expect(!opened && !empty && sent)
    }

    // 규칙: 새 주제를 만들며 보낸 첫 글은 처음 읽은 목록에 이미 들어 있어도 한 번 흔든다. 그 주제를 다시 열 때는 흔들지 않는다.
    @Test func sendDetectorWavesOnceForStartedTopic() {
        func opened(_ items: [PetSnapshot.Message], topic: String = "t1") -> PetSnapshot {
            var value = loaded(items, topic: topic)
            value.startedMessageID = "u1"
            return value
        }
        let first = [PetFixtures.message("u1", fromUser: true)]
        let other = [PetFixtures.message("u9", topic: "t2", seq: 9, fromUser: true)]
        var detector = PetSendDetector()
        let steps = [(loading(), false), (opened(first), true), (opened(first), false), (opened(other, topic: "t2"), false), (opened(first), false)]
        for (index, step) in steps.enumerated() {
            let fired = detector.update(step.0)
            #expect(fired == step.1, "\(index)")
        }
    }

    // 규칙: 펫 사본의 내 글은 마지막 메시지가 아니라 목록에서 가장 아래에 있는 내 글이다.
    @MainActor @Test func snapshotReadsNewestUserMessageAboveReply() async throws {
        func row(_ id: String, _ seq: Int, user: Bool) -> String {
            let author = user ? #""author_kind":"user","author_profile":null,"delivery_id":null,"state":"completed","recipients":["atlas"]"#
                : #""author_kind":"agent","author_profile":"atlas","delivery_id":"dlv_1","state":"streaming","recipients":null"#
            return #"{"id":"\#(id)","topic_id":"topic_example_5","seq":\#(seq),\#(author),"text":"글","cleared":false,"error":null,"created_at":"2026-01-01T00:00:00Z","completed_at":null,"activities":[],"activities_truncated":false}"#
        }
        let server = PetScriptedServer()
        let rows = [row("u1", 1, user: true), row("u2", 3, user: true), row("a1", 4, user: false)].joined(separator: ",")
        server.messagesJSON = #"{"items":[\#(rows)],"page":{"limit":50,"before":null,"after":null,"bytes_capped":false}}"#
        let model = try await petConnectedModel(server)
        defer { model.shutdown() }
        model.selectTopic("topic_example_5")
        try await petWait("메시지 읽기") { model.messages.items.count == 3 }
        let snapshot = model.petSnapshot
        #expect(snapshot.messagesLoaded && snapshot.lastUserMessageID == "u2" && snapshot.lastUserMessageSeq == 3)
        #expect(snapshot.lastMessage?.id == "a1")
    }

    // 규칙: 터미널 모델이 아직 연결 전이면 펫이 읽는 사본은 '연결 안 됨·비어 있음'이다(조용히 쉬기).
    @MainActor @Test func freshTerminalModelIsDisconnected() {
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") }))
        let snapshot = model.petSnapshot
        #expect(!snapshot.connected && snapshot.projects.isEmpty && snapshot.pending.isEmpty && snapshot.lastMessage == nil)
        #expect(!snapshot.messagesLoaded && snapshot.lastUserMessageID == nil)
        #expect(PetSignals(snapshot) == PetSignals())
    }
}
