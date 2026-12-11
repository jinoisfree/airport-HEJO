// 말풍선 폭이 채팅 칸 폭에 비례한다(REQ-HV11-04): 순수 계산과, 실제 메시지 행에 그렸을 때의 폭·높이.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct ChatBubbleWidthTests {
    // AC-01·03: 계산값.
    @Test func bubbleMaxWidthFollowsRowContentWidth() {
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 408) == 301)
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 405) == 300)
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 380) == 300)
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 800) == 592)
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 1163) == 860)
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 2000) == 860)
        // 채팅 칸 448 → 행 내용 폭 408.
        #expect(BubbleMetrics.rowContentWidth(listWidth: 448) == 408)
        #expect(BubbleMetrics.rowContentWidth(listWidth: 10) == 0)
    }

    @Test func cardMaxWidthHasFloorOf360() {
        #expect(BubbleMetrics.cardMaxWidth(rowContentWidth: 408) == 360)
        #expect(BubbleMetrics.cardMaxWidth(rowContentWidth: 800) == 592)
        #expect(BubbleMetrics.cardMaxWidth(rowContentWidth: 2000) == 860)
    }

    @Test func neverWiderThanRow() {
        for row in stride(from: CGFloat(0), through: 2400, by: 7) {
            #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: row) <= row)
            #expect(BubbleMetrics.cardMaxWidth(rowContentWidth: row) <= row)
        }
        #expect(BubbleMetrics.bubbleMaxWidth(rowContentWidth: 250) == 250)
        #expect(BubbleMetrics.cardMaxWidth(rowContentWidth: 340) == 340)
    }

    /// 채팅 칸(메시지 목록) 폭 `chatWidth`에서 목록과 같은 좌우 여백을 두고 메시지 행을 그린 뒤, 말풍선 배치가 정한 크기를 돌려준다.
    private func renderedBubble(_ message: Message, model: TerminalModel, chatWidth: CGFloat) -> CGSize? {
        let probe = BubbleWidthProbe()
        let row = MessageRow(message: message, members: [], gate: "G1", model: model)
            .padding(.horizontal, BubbleMetrics.listHorizontalPadding)
            .environment(\.bubbleWidthProbe, probe)
        _ = ViewProbe.host(row, width: chatWidth)
        return probe.lastSize
    }

    // AC-02: 실제 행에서 같은 긴 글(한글 400자, 줄바꿈 없음)은 448보다 900에서 넓고 낮다. 폭은 계산값과 같다. 사용자·직원 둘 다.
    @Test(arguments: [AuthorKind.user, AuthorKind.agent]) func realRowBubbleFollowsChatWidth(author: AuthorKind) async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let text = String(repeating: "가나다라마바사아자차", count: 40)
        #expect(text.count == 400)
        let message = Message(
            id: "m_long", topicID: "topic_a", seq: 1, authorKind: author, authorProfile: author == .agent ? "atlas" : nil,
            text: text, state: .completed, recipients: author == .user ? ["atlas"] : nil,
            createdAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:01Z")
        guard let narrow = renderedBubble(message, model: h.model, chatWidth: 448),
              let wide = renderedBubble(message, model: h.model, chatWidth: 900) else {
            Issue.record("말풍선 배치가 그려지지 않았다"); return
        }
        #expect(narrow.width == BubbleMetrics.bubbleMaxWidth(rowContentWidth: 408))
        #expect(wide.width == BubbleMetrics.bubbleMaxWidth(rowContentWidth: 860))
        #expect(wide.width > narrow.width)
        #expect(wide.height < narrow.height, "넓은 칸에서 줄 수가 줄어 낮다: \(narrow.height) → \(wide.height)")

        // 짧은 글은 글 길이만큼만 차지한다.
        var short = message
        short.text = "짧은 글"
        let shortSize = renderedBubble(short, model: h.model, chatWidth: 900)
        #expect((shortSize?.width ?? 999) < 150)
    }
}
