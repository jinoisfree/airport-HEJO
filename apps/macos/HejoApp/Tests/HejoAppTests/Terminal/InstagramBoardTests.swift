import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite @MainActor struct InstagramBoardTests {
    @Test func unreadLabelKeepsFlightStatusAndOriginWhenSelected() throws {
        let json = Fixture.customerTopic("topic_a", title: "문의", no: 1, source: "instagram")
        let topic = try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        let unread = DepartureRow(topic: topic, isSelected: true, isUnread: true)
        let read = DepartureRow(topic: topic, isSelected: true, isUnread: false)
        #expect(unread.rowLabel == "HJ001 문의 DEPARTED, 인스타, 읽지 않음")
        #expect(read.rowLabel == "HJ001 문의 DEPARTED, 인스타")
    }

    @Test func unreadRowWithLongTitleFitsMinimumBoardWidth() throws {
        let title = String(repeating: "고객 문의 ", count: 20)
        let json = Fixture.customerTopic("topic_a", title: title, no: 1, source: "instagram")
        let topic = try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        let row = DepartureRow(topic: topic, isSelected: false, isUnread: true)
        let width = CenterMetrics.boardRowMinimum
        let size = ViewProbe.reportedSize(of: row, proposedWidth: width, height: 40)
        #expect(size.width <= width)
        #expect(size.height == 40)
    }
}
