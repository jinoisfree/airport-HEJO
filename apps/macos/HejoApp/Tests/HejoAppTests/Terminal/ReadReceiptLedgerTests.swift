// 읽음 장부(REQ-CDM-05, T-08): 글별 전달 상태와 읽음 판정. 순수 값 타입과 모델 연결을 확인한다(임시 환경).
import HejoCore
import Testing
@testable import HejoApp

@Suite struct ReadReceiptLedgerTests {
    private func delivery(_ id: String, _ message: String, _ state: DeliveryState, profile: String = "atlas") -> Delivery {
        Delivery(id: id, messageID: message, recipientProfile: profile, topicSessionID: "tsess_1", state: state)
    }

    @Test func unknownMessageIsNil() {
        #expect(ReadReceiptLedger().isRead(messageID: "m1") == nil)
    }

    @Test func queuedOnlyOrFailedOnlyIsUnread() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued), delivery("d2", "m1", .queued, profile: "nova")])
        #expect(ledger.isRead(messageID: "m1") == false)
        ledger.update(delivery("d1", "m1", .failed), topicID: "t")
        ledger.update(delivery("d2", "m1", .failed), topicID: "t")
        #expect(ledger.isRead(messageID: "m1") == false)
    }

    @Test func anyRunningOrDoneIsRead() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued), delivery("d2", "m1", .queued, profile: "nova")])
        ledger.advance(deliveryID: "d2", to: .running)
        #expect(ledger.isRead(messageID: "m1") == true)
        ledger.record(messageID: "m2", topicID: "t", deliveries: [delivery("d3", "m2", .queued)])
        ledger.update(delivery("d3", "m2", .done), topicID: "t")
        #expect(ledger.isRead(messageID: "m2") == true)
    }

    /// 앞 글이 대기·실패인 채 새 글을 보내도 앞 글의 판정은 그대로다.
    @Test func laterSendDoesNotChangeEarlierMessage() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued)])
        ledger.record(messageID: "m2", topicID: "t", deliveries: [delivery("d2", "m2", .queued)])
        #expect(ledger.isRead(messageID: "m1") == false)
        ledger.advance(deliveryID: "d2", to: .running)
        #expect(ledger.isRead(messageID: "m1") == false)
        #expect(ledger.isRead(messageID: "m2") == true)
        // 입력창 위 전달 줄에서 빠진 뒤에 온 변화도 반영한다.
        ledger.advance(deliveryID: "d1", to: .running)
        #expect(ledger.isRead(messageID: "m1") == true)
    }

    /// 이벤트가 먼저 오고 전송 응답의 `queued`가 늦게 와도 `running`을 되돌리지 않는다.
    @Test func lateQueuedResponseDoesNotRevert() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued)])
        ledger.advance(deliveryID: "d1", to: .running)
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued)])
        #expect(ledger.isRead(messageID: "m1") == true)
        ledger.update(delivery("d1", "m1", .done), topicID: "t")
        ledger.advance(deliveryID: "d1", to: .running)
        #expect(ledger.isRead(messageID: "m1") == true)
    }

    /// 답하는 중에 정지·오류로 실패가 돼도 읽음은 유지된다.
    @Test func readSticksAfterFailure() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued)])
        ledger.advance(deliveryID: "d1", to: .running)
        ledger.update(delivery("d1", "m1", .failed), topicID: "t")
        #expect(ledger.isRead(messageID: "m1") == true)
    }

    /// 기록 없는 지난 글: 대기·실패 전달은 버리고(`nil` 유지), 답하는 중·끝남만 기록한다.
    @Test func unknownMessageIgnoresQueuedAndFailedUpdates() {
        var ledger = ReadReceiptLedger()
        ledger.update(delivery("d1", "old", .failed), topicID: "t")
        ledger.update(delivery("d2", "old", .queued), topicID: "t")
        ledger.advance(deliveryID: "d2", to: .running)
        #expect(ledger.isRead(messageID: "old") == nil)
        ledger.update(delivery("d3", "old", .done), topicID: "t")
        #expect(ledger.isRead(messageID: "old") == true)
    }

    @Test func retryOnUnknownMessageStaysNil() {
        var ledger = ReadReceiptLedger()
        ledger.recordRetry([delivery("d9", "old", .queued)])
        #expect(ledger.isRead(messageID: "old") == nil)
        ledger.advance(deliveryID: "d9", to: .running)
        #expect(ledger.isRead(messageID: "old") == nil)
    }

    @Test func retryOnKnownMessageKeepsVerdictUntilRunning() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [delivery("d1", "m1", .queued)])
        ledger.update(delivery("d1", "m1", .failed), topicID: "t")
        ledger.recordRetry([delivery("d2", "m1", .queued)])
        #expect(ledger.isRead(messageID: "m1") == false)
        ledger.advance(deliveryID: "d2", to: .running)
        #expect(ledger.isRead(messageID: "m1") == true)
    }

    @Test func emptyDeliveriesStillRecordsUnread() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t", deliveries: [])
        #expect(ledger.isRead(messageID: "m1") == false)
    }

    @Test func forgetAndReset() {
        var ledger = ReadReceiptLedger()
        ledger.record(messageID: "m1", topicID: "t1", deliveries: [delivery("d1", "m1", .queued)])
        ledger.record(messageID: "m2", topicID: "t2", deliveries: [delivery("d2", "m2", .queued)])
        ledger.forget(topicID: "t1")
        ledger.advance(deliveryID: "d1", to: .running)
        #expect(ledger.isRead(messageID: "m1") == nil)
        #expect(ledger.isRead(messageID: "m2") == false)
        ledger.reset()
        #expect(ledger.isRead(messageID: "m2") == nil)
        #expect(ledger == ReadReceiptLedger())
    }
}

@Suite @MainActor struct ReadReceiptModelTests {
    /// 이벤트로만 들어온 내 글(펫 답장·다른 기기): 목록에 붙을 때 이미 장부에 있고, 직원 답이 시작되면 읽음이 된다.
    @Test func userMessageEventIsRecordedBeforeListAndTurnsReadOnReply() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let model = h.model
        let topicID = try #require(model.selectedTopicID)
        let mine = Fixture.message("m_evt", topic: topicID, seq: 90, user: true, text: "펫에서 보낸 글")
        h.server.emit("message.created", id: "e-user", data:
            #"{"topic_id":"\#(topicID)","message":\#(mine),"deliveries":[\#(Fixture.delivery("d_evt", message: "m_evt", state: "queued"))]}"#)
        #expect(await waitUntil { model.messages.items.contains { $0.id == "m_evt" } })
        #expect(model.readReceipts.isRead(messageID: "m_evt") == false)

        let reply = Fixture.message("r_evt", topic: topicID, seq: 91, text: "", state: "streaming", delivery: "d_evt")
        h.server.emit("message.created", id: "e-reply", data: #"{"topic_id":"\#(topicID)","message":\#(reply),"deliveries":[]}"#)
        #expect(await waitUntil { model.readReceipts.isRead(messageID: "m_evt") == true })
    }
}
