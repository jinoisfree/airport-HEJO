import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct HeadLearningPanelTests {
    @Test func scoreAndCountAreIndependentForEveryGroup() {
        #expect(HeadLearningPanel.ratingText(count: 0, score: nil) == "0건")
        #expect(HeadLearningPanel.ratingText(count: 9, score: nil) == "9건")
        #expect(HeadLearningPanel.ratingText(count: 10, score: 0) == "10건 · 0점")
        #expect(HeadLearningPanel.ratingText(count: 10, score: 100) == "10건 · 100점")
    }

    @Test func emptyAndUnavailableSections() async throws {
        let server = FakeHeadMemoryServer(memories: [])
        await server.fail("skills", with: .connectionFailed(.timeout))
        let panel = HeadLearningPanel(service: server, unassigned: false, members: [])
        let skills = await HeadLearningState.fetch(panel.service.headSkills)
        #expect(skills == .failed(HejoError.connectionFailed(.timeout).description))
        let usage = await HeadLearningState.fetch(panel.service.headUsage)
        #expect(usage == .loaded(HeadUsage(recent: 0, unused: 0, archived: 0)))
        let summary = await HeadLearningState.fetch(panel.service.ratingSummary)
        guard case .loaded(let value) = summary else {
            Issue.record("스킬 오류가 답 평가까지 막았어요.")
            return
        }
        #expect(value.employees.isEmpty && value.badMemories.isEmpty)
        #expect(value.overall == RatingAggregate(count: 0, score: nil))
        await server.fail("skills", with: nil)
        #expect(await HeadLearningState.fetch(panel.service.headSkills) == .loaded([]))
        #expect(height(panel.skillList([])) > 0)
        #expect(height(panel.ratings(value)) > 0)
    }

    @Test func skillsAndRatings() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        h.server.plugin("GET", "/head/usage", .ok(#"{"recent":3,"unused":4,"archived":1}"#))
        h.server.plugin("GET", "/head/skills", .ok("""
            {"items":[{"name":"기본 예시","description":"","is_new":false},
                      {"name":"정리 예시","description":"대화를 정리합니다","is_new":true}]}
            """))
        h.server.plugin("GET", "/ratings/summary", .ok("""
            {"overall":{"count":19,"score":50},"employees":[{"profile":"example","count":9,"score":null}],
             "head_with_memory":{"count":10,"score":0},"head_without_memory":{"count":0,"score":null},
             "bad_memories":[{"id":"mem_example","line":"검토할 예시"}]}
            """))
        let client = try #require(h.model.pluginClient)
        let panel = HeadLearningPanel(service: client, unassigned: false, members: [])
        let usage = try await panel.service.headUsage()
        #expect(usage == HeadUsage(recent: 3, unused: 4, archived: 1))
        #expect(height(panel.usageChips(usage)) > 0)
        let skills = try await panel.service.headSkills()
        #expect(skills == [HeadSkill(name: "기본 예시", description: "", isNew: false),
                           HeadSkill(name: "정리 예시", description: "대화를 정리합니다", isNew: true)])
        #expect(height(panel.skillList(skills)) > height(panel.skillList([])))
        let summary = try await panel.service.ratingSummary()
        #expect(summary.overall == RatingAggregate(count: 19, score: 50))
        #expect(summary.headWithMemory == RatingAggregate(count: 10, score: 0))
        #expect(summary.headWithoutMemory == RatingAggregate(count: 0, score: nil))
        #expect(summary.employees == [EmployeeRating(profile: "example", count: 9, score: nil)])
        #expect(summary.badMemories == [BadMemory(id: "mem_example", line: "검토할 예시")])
        #expect(height(panel.ratings(summary)) > 0)
    }

    private func height(_ content: some View) -> CGFloat {
        _ = NSApplication.shared
        return NSHostingView(rootView: VStack { content }.frame(width: 420)).fittingSize.height
    }
}
