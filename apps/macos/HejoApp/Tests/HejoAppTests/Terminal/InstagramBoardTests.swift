import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite @MainActor struct InstagramBoardTests {
    @Test func unreadLabelKeepsFlightStatusAndOriginWhenSelected() throws {
        let json = Fixture.customerTopic("topic_a", title: "문의", no: 1, source: "instagram")
        let topic = try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        let unread = DepartureRow(topic: topic, isSelected: true, isInstagramUnread: true)
        let read = DepartureRow(topic: topic, isSelected: true)
        #expect(unread.rowLabel == "HJ001 문의 ARRIVED, 인스타, 새 메시지, 읽지 않음")
        #expect(read.rowLabel == "HJ001 문의 DEPARTED, 인스타, 완료")
    }

    @Test func ordinaryReplyAnnouncesArrivalWithoutCustomerBadge() throws {
        let json = Fixture.topic("topic_a", title: "견적", no: 2)
        let topic = try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        let row = DepartureRow(topic: topic, isSelected: false, hasUnreadReply: true)
        #expect(row.rowLabel == "HJ002 견적 ARRIVED, 답변 도착, 읽지 않음")
    }

    @Test func customerRowKeepsBadgeWithoutUnreadDot() throws {
        let view = try SourceFiles.terminalView("CenterView.swift")
        let start = try #require(view.range(of: "struct DepartureRow")).lowerBound
        let end = try #require(view.range(of: "struct AgentInfoPopover")).lowerBound
        let row = view[start..<end]
        #expect(!row.contains("Circle()"))
        #expect(row.contains("OriginBadge("))
    }

    @Test func unreadRowWithLongTitleFitsMinimumBoardWidth() throws {
        let title = String(repeating: "고객 문의 ", count: 20)
        let json = Fixture.customerTopic("topic_a", title: title, no: 1, source: "instagram")
        let topic = try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        let row = DepartureRow(topic: topic, isSelected: false, isInstagramUnread: true)
        let width = CenterMetrics.boardRowMinimum
        let size = ViewProbe.reportedSize(of: row, proposedWidth: width, height: 40)
        #expect(size.width <= width)
        #expect(size.height == 40)
    }
}
