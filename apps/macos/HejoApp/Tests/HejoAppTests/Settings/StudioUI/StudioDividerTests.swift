import AppKit
import SwiftUI
import Testing
@testable import HejoApp

/// 개발실의 두 경계(주제·채팅)는 접근성 이름표가 있고, 폭은 개발실 전용 키에서만 읽는다(금융 폭과 따로 유지).
/// 끌기 자체는 공통 TopicWorkspace(TopicLayout)의 시험 범위다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioDividerTests {
    private func grips(_ studio: StudioHost) throws -> (topic: CGRect, chat: CGRect) {
        let nodes = studio.nodes
        let topic = try #require(nodes.first { $0.label == "주제 경계" }.flatMap { StudioViewLabels.frame($0.element) })
        let chat = try #require(nodes.first { $0.label == "채팅 경계" }.flatMap { StudioViewLabels.frame($0.element) })
        return (topic, chat)
    }

    @Test func studioWidthsUseTheirOwnKeys() async throws {
        let divider = TopicLayout.divider
        let plain = try await StudioHost()
        let initial = try grips(plain)
        plain.close()
        // 1520 폭 기본값: 주제 칸 357, 본문은 가운데 주제 칸 왼쪽.
        #expect(abs(initial.chat.minX - initial.topic.minX - (divider + 357)) <= 1)
        #expect(initial.topic.minX < initial.chat.minX)

        let stored = try await StudioHost(stored: ["studio.topic.width": 300, "studio.chat.width": 600,
                                                   "finance.topic.width": 200, "finance.chat.width": 450])
        defer { stored.close() }
        let moved = try grips(stored)
        #expect(abs(moved.chat.minX - moved.topic.minX - (divider + 300)) <= 1)
        let window = stored.window.frame
        let right = window.minX + window.width
        #expect(abs(right - moved.chat.maxX - 600) <= 1)
        #expect(stored.defaults.double(forKey: "finance.chat.width") == 450)
    }
}
