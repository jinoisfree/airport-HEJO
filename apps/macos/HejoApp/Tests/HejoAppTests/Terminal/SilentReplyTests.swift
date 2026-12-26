// 조용한 답(Hermes의 '답하지 않음' 표시) 숨김 규칙: 판정표, 채팅 행 만들기, 알림·펫 새 답 알림에서 빠지는지.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

private func message(
    _ id: String, seq: Int, author: AuthorKind = .agent, text: String, state: MessageState = .completed, card: CustomerCard? = nil
) -> Message {
    Message(
        id: id, topicID: "t1", seq: seq, authorKind: author, authorProfile: author == .agent ? "atlas" : nil,
        deliveryID: author == .agent ? "d_\(id)" : nil, text: text, state: state, createdAt: "2026-01-01T00:00:00Z", card: card)
}

private func completedEvent(_ message: Message) -> HejoEvent {
    let delivery = Delivery(
        id: "d1", messageID: "m0", recipientProfile: "atlas", topicSessionID: "s1",
        state: message.state == .failed ? .failed : .done, replyMessageID: message.id)
    return .messageCompleted(MessageCompletedData(topicID: "t1", message: message, delivery: delivery))
}

private let someCard = CustomerCard(cards: [])

@Suite struct SilentReplyTests {
    // 규칙: 앞뒤 공백·줄바꿈을 뺀 글이 표시와 정확히 같으면(대소문자 무시) 조용한 답이다.
    @Test(arguments: [
        "[SILENT]", "SILENT", "NO_REPLY", "NO REPLY",
        "[silent]", "Silent", "no_reply", "No Reply", "[Silent]",
        "  [SILENT]  ", "\n[SILENT]\n", "\t NO_REPLY \n\n", "\r\nsilent ",
    ])
    func markerIsSilent(_ text: String) {
        #expect(SilentReply.isSilent(message("m1", seq: 1, text: text)))
    }

    // 규칙: 표시 뒤에 글이 이어지거나, 표시가 아니거나, 비어 있으면 평소대로 그린다.
    @Test(arguments: [
        "[SILENT] 그래도 한마디", "SILENT\n다음 줄", "NO_REPLY.", "NOREPLY", "[NO_REPLY]", "SILENT SILENT",
        "", "   ", "조용히 있을게요",
    ])
    func otherTextIsNotSilent(_ text: String) {
        #expect(!SilentReply.isSilent(message("m1", seq: 1, text: text)))
    }

    // 규칙: 사용자 메시지는 표시와 같아도 그린다. 카드가 붙은 메시지는 숨기지 않는다.
    @Test func userMessagesAndCardsAreNeverSilent() {
        #expect(!SilentReply.isSilent(message("m1", seq: 1, author: .user, text: "SILENT")))
        #expect(!SilentReply.isSilent(message("m2", seq: 2, text: "[SILENT]", card: someCard)))
        #expect(!SilentReply.isSilent(authorKind: .agent, text: "[SILENT]", hasCard: true))
    }

    // 규칙: 헤드가 설정만 바꾸고 조용히 답해도 확인 카드와 바뀐 줄은 보여야 한다.
    @Test func settingChangesAreNeverSilent() {
        var reply = message("m1", seq: 1, text: "[SILENT]")
        reply.settingChanges = []
        #expect(SilentReply.isSilent(reply))
        reply.settingChanges = [SettingChange(
            id: "set_example_1", key: "app.theme", label: "테마", targetLabel: "", beforeLabel: "시스템", afterLabel: "다크",
            area: "app", state: .waiting, canUndo: false, createdAt: "2026-01-01T00:00:00Z")]
        #expect(!SilentReply.isSilent(reply))
    }

    // 규칙: 문자 카드가 붙은 답도 숨기지 않는다. 표시 글자는 그리지 않고, 흐르며 나타낼 답에서도 뺀다.
    @Test @MainActor func smsCardsAreNeverSilent() {
        var reply = message("m1", seq: 1, text: "[SILENT]")
        reply.smsCards = []
        #expect(SilentReply.isSilent(reply))
        reply.smsCards = [SmsCard(
            id: "smc_1", name: "김하나", handle: "+821000000001", text: "내일 봬요", state: .sent, createdAt: "2026-01-01T00:00:00Z")]
        #expect(!SilentReply.isSilent(reply) && SilentReply.isMarkerOnly(reply))
        #expect(SilentReply.visibleMessages([reply]).map(\.id) == ["m1"])
        #expect(NotificationEventMapper.notice(for: completedEvent(reply))?.kind == .completed)
        var spoken = reply
        spoken.id = "m2"
        spoken.text = "카드를 확인해 주세요."
        #expect(!SilentReply.isMarkerOnly(spoken))
        #expect(MessageList.flowingReplies(["m1", "m2"], in: [reply, spoken]) == ["m2"])
    }

    // 규칙: 쓰는 중인 답도 지금까지의 글이 표시와 같으면 숨기고, 글이 더 붙으면 보인다.
    // 실패한 답은 표시와 같은 글이어도 보인다. 긴 글은 표시로 끝나더라도 판정 대상이 아니다.
    @Test func failedRepliesAndLongTextsStayVisible() {
        #expect(!SilentReply.isSilent(message("m1", seq: 1, text: "[SILENT]", state: .failed)))
        #expect(SilentReply.isSilent(message("m2", seq: 2, text: "[SILENT]", state: .completed)))
        let long = String(repeating: " ", count: 200) + "[SILENT]"
        #expect(!SilentReply.isSilent(message("m3", seq: 3, text: long)))
        #expect(!SilentReply.isSilent(message("m4", seq: 4, text: String(repeating: "가", count: 5000))))
    }

    @Test func streamingFollowsTextSoFar() {
        #expect(SilentReply.isSilent(message("m1", seq: 1, text: "[SILENT]", state: .streaming)))
        #expect(!SilentReply.isSilent(message("m1", seq: 1, text: "[SILENT] 하지만", state: .streaming)))
    }

    // 규칙: 채팅 목록은 조용한 답에 행을 만들지 않고, 앞뒤 메시지는 순서대로 그대로 남는다.
    @Test func silentRowIsDroppedBetweenNeighbours() {
        let items = [
            message("u1", seq: 1, author: .user, text: "확인해 줘"),
            message("a1", seq: 2, text: "확인했어요"),
            message("a2", seq: 3, text: " [SILENT]\n"),
            message("a3", seq: 4, text: "이어서 정리했어요"),
            message("u2", seq: 5, author: .user, text: "SILENT"),
            message("a4", seq: 6, text: "NO_REPLY", state: .streaming),
        ]
        let visible = SilentReply.visibleMessages(items)
        #expect(visible.map(\.id) == ["u1", "a1", "a3", "u2"])
        #expect(visible.map(\.seq) == [1, 2, 4, 5])
        #expect(SilentReply.visibleMessages([]).isEmpty)
    }

    // 규칙: 조용한 답이 끝나도 알림거리가 아니다. 표시 뒤에 글이 있거나 실패한 답이면 평소대로 알린다.
    @Test func silentCompletionIsNotNotified() {
        #expect(NotificationEventMapper.notice(for: completedEvent(message("m1", seq: 2, text: "[SILENT]"))) == nil)
        // 실패한 답은 조용한 답이 아니므로 평소의 실패 알림 규칙을 따른다.
        #expect(NotificationEventMapper.notice(for: completedEvent(message("m1", seq: 2, text: "NO REPLY", state: .failed))) != nil)
        let spoken = NotificationEventMapper.notice(for: completedEvent(message("m2", seq: 3, text: "[SILENT] 알려 드릴게요")))
        #expect(spoken?.kind == .completed)
    }

    // 규칙: 펫은 조용한 답을 새 답으로 알리지 않고, 그다음 진짜 답은 평소대로 알린다.
    @Test func petIgnoresSilentReply() {
        var engine = PetNoticeEngine()
        engine.update(PetFixtures.snapshot(last: PetFixtures.message("old")), now: 0, paused: false, terminalOpen: false)
        let silent = PetFixtures.message("quiet", seq: 2, text: "  [SILENT]\n")
        let silentFired = engine.update(PetFixtures.snapshot(last: silent), now: 10, paused: false, terminalOpen: false)
        #expect(!silentFired)
        #expect(engine.notice.kind == .idle)
        let reply = PetFixtures.message("new", seq: 3, text: "진짜 답")
        let replyFired = engine.update(PetFixtures.snapshot(last: reply), now: 20, paused: false, terminalOpen: false)
        #expect(replyFired)
        #expect(engine.notice.kind == .reply)
    }
}
