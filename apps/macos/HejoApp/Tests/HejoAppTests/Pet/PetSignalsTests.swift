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
        let fired1 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("u1", fromUser: true)))
        #expect(!fired1)     // 처음 읽음
        let fired2 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("u1", fromUser: true)))
        #expect(!fired2)     // 그대로
        let fired3 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("u2", seq: 2, fromUser: true)))
        #expect(fired3)   // 새로 보냄
        let fired4 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("a1", seq: 3)))
        #expect(!fired4)              // 직원 답은 아님
        let fired5 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("u9", topic: "t2", fromUser: true)))
        #expect(!fired5)   // 주제 바뀜
        let fired6 = detector.update(PetFixtures.snapshot(last: PetFixtures.message("u10", topic: "t2", seq: 2, fromUser: true)))
        #expect(fired6)
    }

    // 규칙: 터미널 모델이 아직 연결 전이면 펫이 읽는 사본은 '연결 안 됨·비어 있음'이다(조용히 쉬기).
    @MainActor @Test func freshTerminalModelIsDisconnected() {
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { fatalError("시험에서 연결하지 않는다") }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") }))
        let snapshot = model.petSnapshot
        #expect(!snapshot.connected && snapshot.projects.isEmpty && snapshot.pending.isEmpty && snapshot.lastMessage == nil)
        #expect(PetSignals(snapshot) == PetSignals())
    }
}
