import HejoCore
import Testing
@testable import HejoApp

struct RecallChatPresentationTests {
    private func source(_ id: String, kind: String = "claude_app", state: String = "ready") -> RecallSource {
        RecallSource(id: id, kind: kind, device: "test", state: state, count: 27,
                     lastSuccess: "2025-01-03T12:00:00Z", model: true, backup: false)
    }

    @Test func ordinaryUploadRequiresVisibleWarningAndEndsBeforeReview() throws {
        for phase in [RecallChatPhase.pending("sample.zip"), .clarify, .analyze] {
            let warning = try #require(phase.uploadWarning)
            #expect(warning.contains("원본 파일"))
            #expect(warning.contains("서버"))
            #expect(warning.contains("사본"))
            #expect(warning.contains("모델"))
        }
        let app = source("sample")
        for phase in [RecallChatPhase.review([app]), .busy, .result(app), .failure("중단")] {
            #expect(phase.uploadWarning == nil)
        }
    }

    @Test func fileCountsStaySeparateFromTotalAndHideSourceName() throws {
        let summary = RecallImportSummary(conversations: 3, messages: 12, skippedConversations: 2,
                                          blankBlocks: 4, unsupportedBlocks: 5)
        let phase = RecallChatPhase.result(source("hidden-alias"), summary: summary)
        let notice = try #require(phase.notice)
        #expect(notice.contains("이번 파일에서 대화 3개 · 메시지 12건 처리"))
        #expect(notice.contains("기존 자료 포함"))
        #expect(notice.contains("제외한 대화 2개"))
        #expect(notice.contains("공백 텍스트 4개 · 비텍스트 블록 5개"))
        #expect(notice.contains("출처 전체 27건"))
        #expect(!notice.contains("hidden-alias"))
        #expect(phase.uploadWarning == nil)
    }

    @Test func reviewOffersOnlyAvailableClaudeAppSources() {
        let first = source("one", state: "waiting")
        let second = source("two")
        let review = RecallChatPhase.review([first, source("code", kind: "claude_code"),
                                             source("off", state: "blocked"), second])
        #expect(review.choices == [first, second])
        #expect(review.notice == nil)
        #expect(RecallChatPhase.result(second).notice == "출처 전체 27건 · 마지막 반영 2025-01-03T12:00:00Z")
        #expect(RecallChatPhase.failure("중단").notice == "중단")
    }
}
