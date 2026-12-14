import HejoCore
import Testing
@testable import HejoApp

@Suite struct BoardPresentationTests {
    @Test func activeStatusesTakePrecedenceOverUnreadMessages() {
        let cases: [(TopicStatus, String, String)] = [
            (.holding, "PAGING", "내 응답 필요"),
            (.paging, "PAGING", "내 응답 필요"),
            (.boarding, "BOARDING", "작업 중"),
            (.delayed, "ERROR", "오류 발생"),
        ]
        for (status, word, alert) in cases {
            for unread in [false, true] {
                let row = BoardPresentation(status: status, hasUnreadReply: unread, isInstagramUnread: unread)
                #expect(row.kind.rawValue == word)
                #expect(row.alert == alert)
            }
        }
    }

    @Test func departedShowsTheSourceOfUnreadMessages() {
        let cases = [
            (true, false, "ARRIVED", "답변 도착"),
            (false, true, "ARRIVED", "새 메시지"),
            (true, true, "ARRIVED", "답변 도착"),
            (false, false, "DEPARTED", "완료"),
        ]
        for (reply, instagram, word, alert) in cases {
            let row = BoardPresentation(status: .departed, hasUnreadReply: reply, isInstagramUnread: instagram)
            #expect(row.kind.rawValue == word)
            #expect(row.alert == alert)
        }
    }
}
