// 내 글 아래 '읽음' 표시(REQ-CDM-05, T-08의 표시 부분): 글자 조합, 서서히 나타나는 조건, 행 높이.
// 장부의 상태 규칙은 `ReadReceiptLedgerTests`가 본다.
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite struct ReadReceiptTests {
    // AC-02·04: 전달됨 있음·없음 × 읽음 있음·없음.
    @Test func lineTextCombinesDeliveredAndRead() {
        #expect(ReadReceipt.text(delivered: "Atlas에게 전달됨", recorded: true) == "Atlas에게 전달됨 · 읽음")
        #expect(ReadReceipt.text(delivered: "Atlas에게 전달됨", recorded: false) == "Atlas에게 전달됨")
        #expect(ReadReceipt.text(delivered: nil, recorded: true) == "읽음")
        #expect(ReadReceipt.text(delivered: nil, recorded: false) == nil)
    }

    // AC-03: 이번 실행에 기록이 없는 지난 글은 읽음이다.
    @Test func messageWithoutRecordIsRead() {
        #expect(ReadReceipt.isRead(nil))
        #expect(ReadReceipt.isRead(true))
        #expect(!ReadReceipt.isRead(false))
        #expect(ReadReceipt.text(delivered: nil, recorded: nil) == "읽음")
        #expect(ReadReceipt.text(delivered: "Atlas에게 전달됨", recorded: nil) == "Atlas에게 전달됨 · 읽음")
    }

    // AC-01·03: 화면에 있는 동안 읽음으로 바뀔 때만 서서히 나타난다.
    @Test func fadesOnlyWhenTurningReadOnScreen() {
        #expect(ReadReceipt.fadesIn(previous: false, current: true, reduceMotion: false))
        #expect(!ReadReceipt.fadesIn(previous: nil, current: true, reduceMotion: false), "처음부터 읽음")
        #expect(!ReadReceipt.fadesIn(previous: true, current: true, reduceMotion: false))
        #expect(!ReadReceipt.fadesIn(previous: nil, current: false, reduceMotion: false))
        #expect(!ReadReceipt.fadesIn(previous: false, current: false, reduceMotion: false))
        #expect(ReadReceipt.fadeDuration == 0.3)
    }

    // AC-05
    @Test func reduceMotionShowsReadAtOnce() {
        #expect(!ReadReceipt.fadesIn(previous: false, current: true, reduceMotion: true))
    }

    // 읽음이 나중에 나타나도 행 높이가 같아야 목록의 스크롤 위치가 흔들리지 않는다. 직원 1명(전달됨 줄 없음)인 경우다.
    @Test @MainActor func rowHeightIsSameBeforeAndAfterRead() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let model = h.model
        let topicID = try #require(model.selectedTopicID)
        let mine = Fixture.message("m_evt", topic: topicID, seq: 90, user: true, text: "보낸 글")
        h.server.emit("message.created", id: "e-user", data:
            #"{"topic_id":"\#(topicID)","message":\#(mine),"deliveries":[\#(Fixture.delivery("d_evt", message: "m_evt", state: "queued"))]}"#)
        #expect(await waitUntil { model.messages.items.contains { $0.id == "m_evt" } })
        #expect(model.readReceipts.isRead(messageID: "m_evt") == false)
        let line = ReadReceiptLine(messageID: "m_evt", delivered: nil, model: model)
        let unread = ViewProbe.fittingHeight(of: line, width: 400)

        let reply = Fixture.message("r_evt", topic: topicID, seq: 91, text: "", state: "streaming", delivery: "d_evt")
        h.server.emit("message.created", id: "e-reply", data: #"{"topic_id":"\#(topicID)","message":\#(reply),"deliveries":[]}"#)
        #expect(await waitUntil { model.readReceipts.isRead(messageID: "m_evt") == true })
        #expect(unread > 0)
        #expect(ViewProbe.fittingHeight(of: line, width: 400) == unread)
    }

    @Test func messageRowUsesLedgerAndIdentifier() throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        #expect(chat.contains("model.readReceipts.isRead(messageID: messageID)"))
        #expect(chat.contains("\"chat.message.read\""))
        #expect(!chat.contains("draft.deliveries"))
    }
}
