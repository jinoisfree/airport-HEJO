import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct MessageAttachmentTests {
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
