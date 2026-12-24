// 원본 PetNotificationTests(AT-HF-81)의 첫 줄 미리보기, 링크 버튼, 우선순위, 문구를 HejoCore 상태 입력으로 옮긴 시험.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite struct PetBubbleNoticeTests {
    @Test func restrictedPaymentOnlyOffersDenial() {
        guard case .approval(var item) = PetFixtures.approval(command: "SAMPLE_ALIAS") else {
            Issue.record("허락 요청이 필요합니다.")
            return
        }
        item.patternKey = "vault-payment"
        var engine = PetNoticeEngine()
        engine.update(PetFixtures.snapshot(pending: [.approval(item)]), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.actions == [.approve(pendingID: item.id, choice: .deny)])
        #expect(!engine.notice.detail.contains("SAMPLE_ALIAS"))
    }

    private func settled(_ engine: inout PetNoticeEngine, at now: TimeInterval = 0) {
        // 처음 읽어 온 상태를 기준선으로 삼는다(시작 때 있던 답은 알리지 않는다).
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: now, paused: false, terminalOpen: false)
    }

    // 규칙: 시작할 때 이미 있던 답은 알림이 아니다.
    @Test func startupMessagesNeverNudge() {
        var engine = PetNoticeEngine()
        let fresh = engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 0, paused: false, terminalOpen: false)
        #expect(!fresh && engine.notice.kind == .idle)
    }

    // 연결 해제로 현재 답과 기준선을 초기화한다.
    @Test func reconnectDoesNotRestorePreviousReply() {
        var engine = PetNoticeEngine()
        settled(&engine)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("new")), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.topicID == "t1")
        engine.update(PetFixtures.snapshot(connected: false), now: 2, paused: false, terminalOpen: false)
        engine.update(PetFixtures.snapshot(), now: 3, paused: false, terminalOpen: false)
        #expect(engine.notice == .idle)
        let loaded = PetFixtures.snapshot(last: PetFixtures.message("existing"))
        let fresh = engine.update(loaded, now: 4, paused: false, terminalOpen: false)
        #expect(!fresh)
        #expect(engine.notice == .idle)
    }

    @Test(arguments: ["새 답 첫 줄\nhttps://example.com/answer", "새 답 첫 줄\n\n" + String(repeating: "긴 답변\n", count: 50)])
    func replyLivesEightSeconds(text: String) {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.message("new", seq: 2, text: text)
        let fired1 = engine.update(PetFixtures.snapshot(last: reply), now: 100, paused: false, terminalOpen: false)
        #expect(fired1)
        #expect(engine.notice.kind == .reply)
        #expect(engine.notice.headline == "직원 A · 새 메시지")
        #expect(engine.notice.detail == "새 답 첫 줄")
        #expect(engine.notice.replyBody == text)
        #expect(engine.notice.until == 108)
        engine.update(PetFixtures.snapshot(last: reply), now: 107.99, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .reply)
        engine.update(PetFixtures.snapshot(last: reply), now: 108, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
        // 만료된 답은 되살아나지 않는다.
        engine.update(PetFixtures.snapshot(last: reply), now: 113, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
    }

    @Test func readingPreservesOnlyUnspentTime() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.snapshot(last: PetFixtures.message("new"))
        engine.update(reply, now: 0, paused: false, terminalOpen: false)
        for now: TimeInterval in [3, 8, 20] {
            engine.update(reply, now: now, paused: false, terminalOpen: false, reading: true)
            #expect(engine.notice.until == nil && engine.notice.id == "new")
        }
        engine.update(reply, now: 20, paused: false, terminalOpen: false)
        #expect(engine.notice.until == 25)
        engine.update(reply, now: 24.99, paused: false, terminalOpen: false)
        #expect(engine.notice.id == "new")
        engine.update(reply, now: 25, paused: false, terminalOpen: false, reading: true)
        #expect(engine.notice == .idle)
    }

    @Test func approvalDelaysFirstDisplay() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.message("new")
        engine.update(PetFixtures.snapshot(pending: [PetFixtures.approval()], last: reply), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .approval)
        let clear = PetFixtures.snapshot(last: reply)
        engine.update(clear, now: 20, paused: false, terminalOpen: false)
        #expect(engine.notice.id == "new" && engine.notice.until == 28)
        engine.update(clear, now: 28, paused: false, terminalOpen: false)
        #expect(engine.notice == .idle)
    }

    @Test func higherPriorityNoticesReleaseReadingWithoutRestartingReply() {
        let reply = PetFixtures.message("new")
        let clear = PetFixtures.snapshot(last: reply)
        let covers: [(PetSnapshot, PetBubbleKind)] = [
            (PetFixtures.snapshot(pending: [PetFixtures.approval()], last: reply), .approval),
            (PetFixtures.snapshot(pending: [PetFixtures.question()], last: reply), .approval),
            (PetFixtures.snapshot(projects: [PetFixtures.project(.delayed)], last: reply), .failure),
            (PetFixtures.snapshot(last: reply, streaming: true), .writing)
        ]
        for (cover, kind) in covers {
            var engine = PetNoticeEngine()
            settled(&engine)
            engine.update(clear, now: 0, paused: false, terminalOpen: false)
            engine.update(clear, now: 3, paused: false, terminalOpen: false, reading: true)
            engine.update(cover, now: 3, paused: false, terminalOpen: false, reading: true)
            #expect(engine.notice.kind == kind)
            var prolonged = engine
            engine.update(clear, now: 5, paused: false, terminalOpen: false)
            #expect(engine.notice.id == "new" && engine.notice.until == 8)
            prolonged.update(clear, now: 8, paused: false, terminalOpen: false)
            #expect(prolonged.notice == .idle)
        }
    }

    @Test func completionAndFullReplyInEitherOrder() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.snapshot(last: PetFixtures.message("m1", text: "전문"))
        let first = engine.post(id: "completed:m1", headline: "끝", detail: "", now: 0)
        #expect(first)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.replyBody == nil && engine.notice.until == 12)
        engine.update(reply, now: 2, paused: false, terminalOpen: false)
        #expect(engine.notice.replyBody == "전문" && engine.notice.until == 10)

        var bodyFirst = PetNoticeEngine()
        settled(&bodyFirst)
        bodyFirst.update(reply, now: 0, paused: false, terminalOpen: false)
        let duplicate = bodyFirst.post(id: "completed:m1", headline: "끝", detail: "", now: 3)
        #expect(!duplicate)
        bodyFirst.update(reply, now: 3, paused: false, terminalOpen: false)
        #expect(bodyFirst.notice.replyBody == "전문" && bodyFirst.notice.until == 8)
        var other = bodyFirst
        let different = other.post(id: "completed:m10", headline: "끝", detail: "", now: 3)
        #expect(different)
        other.update(reply, now: 3, paused: false, terminalOpen: false)
        #expect(other.notice.id == "notice:completed:m10" && other.notice.until == 15)
        var closed = bodyFirst
        closed.dismiss()
        let afterClose = closed.post(id: "completed:m1", headline: "끝", detail: "", now: 4)
        #expect(afterClose)
        bodyFirst.update(reply, now: 8, paused: false, terminalOpen: false)
        #expect(bodyFirst.notice == .idle)
        let afterExpiry = bodyFirst.post(id: "completed:m1", headline: "끝", detail: "", now: 9)
        #expect(afterExpiry)
    }

    // 규칙: 답장 알림 버튼 순서는 [링크 열기, 대화 열기, 닫기]이고 링크가 없으면 [대화 열기, 닫기]. file·mailto 링크는 쓰지 않는다.
    @Test func replyActionsAndSafeLinks() {
        #expect(PetNoticeEngine.firstLink(in: "see https://example.com/a") == URL(string: "https://example.com/a"))
        #expect(PetNoticeEngine.firstLink(in: "file:///etc/passwd mailto:a@example.com") == nil)
        var engine = PetNoticeEngine()
        settled(&engine)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("n1", seq: 2, text: "링크 https://example.com/x")), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.actions.map(\.title) == ["링크 열기", "대화 열기", "닫기"])
        var plain = PetNoticeEngine()
        settled(&plain)
        plain.update(PetFixtures.snapshot(last: PetFixtures.message("n2", seq: 2, text: "file://blocked/path")), now: 1, paused: false, terminalOpen: false)
        #expect(plain.notice.actions.map(\.title) == ["대화 열기", "닫기"])
    }

    // 규칙: 답에 결과물이 있으면 펜스 원문 대신 글을, 글이 없으면 결과물 제목을 보인다. 결과물 안의 주소는 링크 버튼이 되지 않는다.
    @Test func artifactReplyShowsTextOrTitle() {
        func notice(_ text: String) -> PetNotice {
            var engine = PetNoticeEngine()
            settled(&engine)
            engine.update(PetFixtures.snapshot(last: PetFixtures.message("n", seq: 2, text: text)), now: 1, paused: false, terminalOpen: false)
            return engine.notice
        }
        func fence(_ id: String, _ title: String) -> String {
            "````hejo-artifact id=\"\(id)\" type=\"document\" title=\"\(title)\"\nhttps://example.com/inside\n````"
        }
        let mixed = notice(fence("a", "여행 일정") + "\n\n일정을 정리했어요.\n더 필요하면 말해 주세요.")
        #expect(mixed.detail == "일정을 정리했어요.")
        #expect(mixed.replyBody == "일정을 정리했어요.\n더 필요하면 말해 주세요.")
        #expect(mixed.actions == [.openTerminal, .dismiss])
        let one = notice(fence("a", "여행 일정"))
        #expect(one.detail == "새 결과물: 여행 일정" && one.replyBody == "새 결과물: 여행 일정")
        #expect(notice(fence("a", "여행 일정") + "\n" + fence("b", "예산") + "\n" + fence("c", "준비물")).detail == "새 결과물: 여행 일정 외 2개")
    }

    // 규칙: 쓰는 중이던 답은 완료될 때 한 번만 알림이 된다(쓰는 동안은 기준선을 바꾸지 않는다).
    @Test func streamingReplyAlertsOnceWhenCompleted() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let streaming = PetFixtures.message("s1", seq: 2, text: "쓰는 중", state: .streaming)
        let fired1 = engine.update(PetFixtures.snapshot(last: streaming, streaming: true), now: 1, paused: false, terminalOpen: false)
        #expect(!fired1)
        var done = streaming; done.state = .completed
        let fired2 = engine.update(PetFixtures.snapshot(last: done), now: 2, paused: false, terminalOpen: false)
        #expect(fired2)
        let fired3 = engine.update(PetFixtures.snapshot(last: done), now: 3, paused: false, terminalOpen: false)
        #expect(!fired3)
    }

    // 규칙: 보고 있는 주제를 바꾸면 그 주제의 마지막 답은 알림이 아니다.
    @Test func switchingTopicsIsNotAReply() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let fired1 = engine.update(PetFixtures.snapshot(last: PetFixtures.message("other", topic: "t2")), now: 1, paused: false, terminalOpen: false)
        #expect(!fired1)
    }

    // 규칙: 터미널이 열려 있거나 펫이 쉬는 중이면 새 알림을 만들지 않는다.
    @Test func openTerminalAndPauseSuppressNewReplies() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let fired1 = engine.update(PetFixtures.snapshot(last: PetFixtures.message("a", seq: 2)), now: 1, paused: false, terminalOpen: true)
        #expect(!fired1)
        #expect(engine.notice.kind == .idle)
        var resting = PetNoticeEngine()
        settled(&resting)
        resting.update(PetFixtures.snapshot(last: PetFixtures.message("b", seq: 2)), now: 1, paused: true, terminalOpen: false)
        #expect(resting.notice.headline == "쉬고 있어요")
    }

    // REQ-HV15-09 AC-04: Hermes가 한 번만 허락하게 한 요청(choices 두 개)이면 말풍선에 '항상 허락' 버튼이 없다.
    @Test func oneShotApprovalBubbleHasNoAlwaysButton() {
        var engine = PetNoticeEngine()
        engine.update(PetFixtures.snapshot(pending: [PetFixtures.approval(choices: [.allowOnce, .deny])]), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.actions == [.approve(pendingID: "p1", choice: .allowOnce), .approve(pendingID: "p1", choice: .deny)])
        #expect(engine.notice.actions.map(\.title) == ["허락", "거절"])
    }

    // 규칙: 허락 요청 말풍선은 '직원 · 허락이 필요해요', 버튼 [허락, 항상 허락, 거절]이고 풀 때까지 붙들려 있다.
    @Test func approvalBubble() {
        var engine = PetNoticeEngine()
        engine.update(PetFixtures.snapshot(pending: [PetFixtures.approval()]), now: 0, paused: false, terminalOpen: false)
        let notice = engine.notice
        #expect(notice.kind == .approval && notice.held)
        #expect(notice.headline == "직원 A · 허락이 필요해요")
        #expect(notice.detail == "rm -rf build")
        #expect(notice.actions.map(\.title) == ["허락", "항상 허락", "거절"])
        #expect(notice.actions == [.approve(pendingID: "p1", choice: .allowOnce), .approve(pendingID: "p1", choice: .allowAlwaysTopic), .approve(pendingID: "p1", choice: .deny)])
        engine.update(PetFixtures.snapshot(pending: [PetFixtures.approval()]), now: 500, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .approval)      // 12초가 지나도 남는다
        engine.update(PetFixtures.snapshot(), now: 501, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
    }

    // 규칙: 질문은 선택지가 3개 이하면 선택지 버튼, 많거나 여러 선택·여러 문항이면 '대화 열기'로 넘긴다.
    @Test func questionBubbleButtons() {
        func notice(_ pending: Pending) -> PetNotice {
            var engine = PetNoticeEngine()
            engine.update(PetFixtures.snapshot(pending: [pending]), now: 0, paused: false, terminalOpen: false)
            return engine.notice
        }
        let two = notice(PetFixtures.question())
        #expect(two.headline == "직원 A · 답변이 필요해요" && two.detail == "계속할까요?")
        #expect(two.actions == [.answer(pendingID: "q1", qid: "a", choice: "예"), .answer(pendingID: "q1", qid: "a", choice: "아니오")])
        let many = notice(PetFixtures.question(choices: ["1", "2", "3", "4"]))
        #expect(many.actions.map(\.title) == ["1", "2", "대화 열기"])
        #expect(notice(PetFixtures.question(choices: nil)).actions == [.openTerminal])
        #expect(notice(PetFixtures.question(multiSelect: true)).actions == [.openTerminal])
    }

    /// 헤드가 맡긴 일에서 생긴 대기(직원 주제 t1, 답할 주제 topic_head).
    private static func delegated(_ pending: Pending) -> Pending {
        let origin = PendingOrigin(topicID: "topic_head", projectID: "proj_head", messageID: "m1")
        switch pending {
        case .approval(var item): item.origin = origin; return .approval(item)
        case .question(var item): item.origin = origin; return .question(item)
        }
    }

    // REQ-02 AC-05: 허락·질문 말풍선의 '대화 열기'는 답할 주제를 연다. 묻는 직원과 버튼이 답하는 대기는 그대로다.
    @Test func pendingBubbleOpensTheAnswerTopic() {
        for pending in [PetFixtures.approval(), PetFixtures.question()] {
            var own = PetNoticeEngine(), delegated = PetNoticeEngine()
            own.update(PetFixtures.snapshot(pending: [pending]), now: 0, paused: false, terminalOpen: false)
            delegated.update(PetFixtures.snapshot(pending: [Self.delegated(pending)]), now: 0, paused: false, terminalOpen: false)
            #expect(own.notice.topicID == "t1")
            #expect(delegated.notice.topicID == "topic_head")
            #expect(delegated.notice.profile == "alpha" && delegated.notice.sender == "직원 A")
            #expect(delegated.notice.actions == own.notice.actions)
        }
    }

    @MainActor private final class ReplySource: PetTerminalHost, PetStateSource, PetActions {
        var isVisible = false
        var frame = CGRect(x: 100, y: 100, width: 900, height: 700)
        var onCloseRequested: (() -> Void)?
        var petSnapshot = PetFixtures.snapshot(last: PetFixtures.message("old"))
        func show(makeKey: Bool) { isVisible = true }
        func hide() { isVisible = false }
        func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
        func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
        func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
    }

    // REQ-02 AC-05: 말풍선 답장은 직원 답에만 붙고 그 답을 쓴 직원의 주제로 간다. 답할 주제가 헤드여도 답장 대상이 되지 않는다.
    @MainActor @Test func replyTargetIsUnchangedByTheAnswerTopic() throws {
        let (defaults, _, cleanup) = TestDefaults.make("pet-reply-target")
        defer { cleanup() }
        let settings = PetSettings(defaults: defaults)
        let source = ReplySource()
        let controller = try PetController(host: source, source: source, actions: source, settings: settings,
                                           atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        defer { controller.tearDown() }
        controller.uptime = { 0 }
        controller.refresh()
        let card = try #require(controller.pet.bubbleReply)
        let reply = PetFixtures.message("new", seq: 2)
        for pending in [PetFixtures.approval(), PetFixtures.question()].map(Self.delegated) {
            source.petSnapshot = PetFixtures.snapshot(pending: [pending], last: reply)
            controller.refresh()
            #expect(controller.pet.bubbleNotice.topicID == "topic_head" && card.target == nil)
        }
        source.petSnapshot = PetFixtures.snapshot(last: reply)
        controller.refresh()
        #expect(card.target == BubbleReplyTarget(topicID: "t1", profile: "alpha", speaker: "직원 A"))
    }

    // 규칙: 우선순위는 허락·질문 > 오류 > 답 대기(작성 중) > 답장 알림 > 도는 작업 > 쉬기다.
    @Test func priorityOrder() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.message("new", seq: 2)
        let projects = [PetFixtures.project(.delayed, id: "pr1", name: "프로젝트 A"), PetFixtures.project(.boarding, id: "pr2", name: "프로젝트 B", boarding: ["직원 B"])]
        engine.update(PetFixtures.snapshot(projects: projects, pending: [PetFixtures.approval()], last: reply), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .approval)
        engine.update(PetFixtures.snapshot(projects: projects, last: reply), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .failure && engine.notice.headline == "프로젝트 A · 오류" && engine.notice.workState == .failed)
        let boardingOnly = [PetFixtures.project(.boarding, id: "pr2", name: "프로젝트 B", boarding: ["직원 B"])]
        engine.update(PetFixtures.snapshot(projects: boardingOnly, last: PetFixtures.message("u", seq: 3, fromUser: true), topicStatus: .boarding), now: 2, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .writing && engine.notice.headline == "답변을 생각하고 있어요" && engine.notice.detail == "직원 B 작성 중…")
        engine.update(PetFixtures.snapshot(projects: boardingOnly, last: reply), now: 3, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .reply)   // 답장 알림이 도는 작업보다 앞
    }

    // 규칙: 알림이 없고 도는 작업만 있으면 '프로젝트 · 작업 중'(작성 중 종류), 아무것도 없으면 쉬기.
    @Test func runningProjectAndIdle() {
        var engine = PetNoticeEngine()
        engine.update(PetFixtures.snapshot(projects: [PetFixtures.project(.boarding, boarding: ["직원 A", "직원 B"])]), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .writing && engine.notice.headline == "프로젝트 A · 작업 중" && engine.notice.detail == "직원 A, 직원 B 작성 중…")
        engine.update(PetFixtures.snapshot(), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle && engine.notice.headline.isEmpty)
        engine.update(PetFixtures.snapshot(connected: false, pending: [PetFixtures.approval()]), now: 2, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
    }

    // 규칙: 이륙(DEPARTED)은 새로 생길 때 한 번 답장 알림이 된다(시작 때 이미 있던 이륙은 제외).
    @Test func takeoffNoticeOnce() {
        var engine = PetNoticeEngine()
        let old = PetSnapshot.Takeoff(id: 1, flightCode: "HJ100")
        engine.update(PetFixtures.snapshot(takeoff: old), now: 0, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
        let next = PetSnapshot.Takeoff(id: 2, flightCode: "HJ101")
        let fired1 = engine.update(PetFixtures.snapshot(takeoff: next), now: 1, paused: false, terminalOpen: false)
        #expect(fired1)
        #expect(engine.notice.headline == "HJ101 · 이륙" && engine.notice.actions == [.openTerminal, .dismiss])
        let fired2 = engine.update(PetFixtures.snapshot(takeoff: next), now: 2, paused: false, terminalOpen: false)
        #expect(!fired2)
    }

    // 규칙: '닫기'를 누르면 그 알림은 사라지고 다시 뜨지 않는다.
    @Test func dismissHidesNotice() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let reply = PetFixtures.message("n", seq: 2)
        engine.update(PetFixtures.snapshot(last: reply), now: 1, paused: false, terminalOpen: false)
        engine.dismiss()
        #expect(engine.notice.kind == .idle)
        engine.update(PetFixtures.snapshot(last: reply), now: 2, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
    }

    // 규칙(S12 `.petBubble`): 알림 정책이 보낸 알림은 새 말풍선 종류 없이 답장 알림으로 12초 보이고, 버튼은 [대화 열기, 닫기]다.
    @Test func postedNoticeIsReplyKindForTwelveSeconds() {
        var engine = PetNoticeEngine()
        settled(&engine)
        let accepted = engine.post(id: "approval:p1", headline: "직원 A · 허락이 필요해요", detail: "HJ101", now: 100)
        #expect(accepted)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 100, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .reply && engine.notice.headline == "직원 A · 허락이 필요해요" && engine.notice.detail == "HJ101")
        #expect(engine.notice.until == 112 && engine.notice.actions == [.openTerminal, .dismiss] && engine.notice.topicID == nil)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 112, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .idle)
    }

    // 규칙: 밖에서 온 알림도 '닫기'를 누르면 사라지고, 같은 알림은 다시 뜨지 않는다. 쉬는 중·터미널이 열려 있을 때는 보이지 않는다.
    @Test func postedNoticeDismissAndSuppression() {
        var engine = PetNoticeEngine()
        settled(&engine)
        engine.post(id: "completed:m1", headline: "끝났어요", detail: "본문", now: 0)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .reply)
        engine.dismiss()
        #expect(engine.notice.kind == .idle)
        let again = engine.post(id: "completed:m1", headline: "끝났어요", detail: "본문", now: 2)
        #expect(!again)
        engine.post(id: "completed:m2", headline: "또 끝났어요", detail: "", now: 3)
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 4, paused: false, terminalOpen: true)
        #expect(engine.notice.kind == .idle)
    }

    // 규칙: 허락 대기는 밖에서 온 알림보다 앞선다(우선순위는 그대로).
    @Test func postedNoticeDoesNotOutrankApproval() {
        var engine = PetNoticeEngine()
        settled(&engine)
        engine.post(id: "completed:m3", headline: "끝났어요", detail: "", now: 0)
        engine.update(PetFixtures.snapshot(pending: [PetFixtures.approval()], last: PetFixtures.message("old")), now: 1, paused: false, terminalOpen: false)
        #expect(engine.notice.kind == .approval)
    }

    // 규칙: 미리보기는 목록·제목 기호를 뗀 첫 줄이다.
    @Test func previewStripsMarkup() {
        #expect(PetNoticeEngine.preview("## **제목** 입니다\n둘째") == "제목 입니다")
        #expect(PetNoticeEngine.preview("- 항목 하나") == "항목 하나")
        #expect(PetNoticeEngine.preview("\n\n  ") == "")
    }

    // 규칙: 말풍선 종류는 원본의 다섯 가지(허락·오류·작성 중·답장·쉬기)다.
    @Test func bubbleKinds() {
        #expect(Set([PetBubbleKind.approval, .failure, .writing, .reply, .idle].map(\.rawValue)) == ["approval", "failure", "writing", "reply", "idle"])
    }
}
