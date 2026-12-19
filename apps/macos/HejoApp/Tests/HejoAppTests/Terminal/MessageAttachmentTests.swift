import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct MessageAttachmentTests {
    @Test("검색 사진은 완료된 글에 한 장만 표시하며 다른 형식이나 구버전 답은 그대로 둔다")
    func completedSearchReply() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let photo = HejoCore.Attachment(id: "a", name: "검색 결과.jpg", mime: "image/jpeg", size: 10, kind: .image)
        let file = HejoCore.Attachment(id: "b", name: "문서.pdf", mime: "application/pdf", size: 10, kind: .file)
        func height(_ state: MessageState, _ attachments: [HejoCore.Attachment]?) -> CGFloat {
            let message = Message(
                id: "m", topicID: "topic_a", seq: 2, authorKind: .agent, authorProfile: "default", text: "가격 비교",
                state: state, createdAt: "2026-01-01T00:00:00Z", attachments: attachments)
            let row = MessageRow(message: message, members: [], gate: "G1", model: h.model)
            return ViewProbe.fittingHeight(of: row, width: 200)
        }
        let plain = height(.completed, nil)
        #expect(height(.completed, [photo]) > plain)
        #expect(height(.completed, [photo, file]) == plain)
        #expect(height(.completed, [file]) == plain)
        for state in [MessageState.streaming, .failed, .cancelled] {
            #expect(height(state, [photo]) == height(state, nil))
        }
    }

    @Test func userBubbleFitsLongNamesAndAddsOneRowPerAttachment() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let image = HejoCore.Attachment(id: "a", name: "사진.png", mime: "image/png", size: 10, kind: .image)
        let file = HejoCore.Attachment(
            id: "b", name: String(repeating: "보고서", count: 80) + ".pdf", mime: "application/pdf", size: 12, kind: .file)

        func size(_ attachments: [HejoCore.Attachment]?) throws -> CGSize {
            let message = Message(
                id: "m", topicID: "topic_a", seq: 1, authorKind: .user, text: "확인해 주세요",
                state: .completed, createdAt: "2026-01-01T00:00:00Z", attachments: attachments)
            let probe = BubbleWidthProbe()
            let row = MessageRow(message: message, members: [], gate: "G1", model: h.model)
                .environment(\.bubbleWidthProbe, probe)
            _ = ViewProbe.host(row, width: 408)
            return try #require(probe.lastSize)
        }

        let plain = try size(nil)
        let empty = try size([])
        let single = try size([image])
        let multiple = try size([image, file])
        #expect(plain == empty)
        #expect(single.height > plain.height)
        #expect(multiple.height > single.height)
        #expect(multiple.width > single.width)
        #expect(multiple.width <= BubbleMetrics.bubbleMaxWidth(rowContentWidth: 408))
    }
}
