import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor @Suite struct FlightStepTests {
    private func message(_ activities: [Activity] = []) -> Message {
        Message(
            id: "m", topicID: "t", seq: 1, authorKind: .agent, authorProfile: "atlas",
            text: "", state: .streaming, createdAt: "2026-01-01T00:00:00Z", activities: activities)
    }

    private func activity(
        _ id: String, _ name: String, kind: ActivityKind = .tool, context: String? = nil,
        state: ActivityState = .running
    ) -> Activity {
        Activity(
            id: id, kind: kind, name: name, label: kind == .thinking ? "생각 중" : name,
            context: context, state: state, startedAt: "2026-01-01T00:00:00Z",
            endedAt: state == .running ? nil : "2026-01-01T00:00:02Z")
    }

    @Test func concurrentStepsKeepIdentityAndStartOrderWhenSecondFinishesFirst() {
        let (defaults, _, cleanup) = TestDefaults.make("flight-merge")
        defer { cleanup() }
        let prefs = ChatPreferences(defaults: defaults)
        var reply = message()
        #expect(FlightStep.rows(message: reply, preferences: prefs).isEmpty)
        ActivityMerge.merging(activity("act_01", "thinking", kind: .thinking), into: &reply)
        #expect(FlightStep.rows(message: reply, preferences: prefs).isEmpty)
        ActivityMerge.merging(activity("act_01", "thinking", kind: .thinking, state: .done), into: &reply)
        ActivityMerge.merging(activity("act_02", "web_search"), into: &reply)
        ActivityMerge.merging(activity("act_03", "web_search"), into: &reply)
        let before = FlightStep.rows(message: reply, preferences: prefs)
        #expect(before.map(\.id) == ["act_02", "act_03"])
        #expect(before.map(\.number) == [1, 2])
        #expect(before.map(\.state) == [.running, .running])

        ActivityMerge.merging(activity("act_03", "web_search", state: .done), into: &reply)
        let after = FlightStep.rows(message: reply, preferences: prefs)
        #expect(after.map(\.id) == ["act_02", "act_03"])
        #expect(after.map(\.number) == [1, 2])
        #expect(after.map(\.state) == [.running, .done])
        #expect(after.map(\.trailing) == ["", "2초"])
    }

    @Test func foldedStepsKeepRunningRowsAndOriginalNumbers() {
        let (defaults, _, cleanup) = TestDefaults.make("flight-fold")
        defer { cleanup() }
        let prefs = ChatPreferences(defaults: defaults)
        let reply = message([
            activity("a", "read_file", state: .done),
            activity("b", "terminal"),
            activity("c", "thinking", kind: .thinking, state: .done),
            activity("d", "write_file", state: .failed),
            activity("e", "patch", state: .failed),
            activity("f", "web_search"),
            activity("g", "skill_view", kind: .skill, state: .done),
            activity("h", "terminal", state: .done)
        ])
        let (rows, earlier) = FlightStep.visibleRows(message: reply, preferences: prefs)
        #expect(earlier == 2)
        #expect(rows.map(\.id) == ["b", "e", "f", "g", "h"])
        #expect(rows.map(\.number) == [2, 4, 5, 6, 7])
        #expect(rows.map(\.trailing) == ["", "실패 · 2초", "", "2초", "2초"])
    }

    @Test func displayModeControlsSummariesWithoutLimitingFinishedRows() {
        let (defaults, _, cleanup) = TestDefaults.make("flight-modes")
        defer { cleanup() }
        let prefs = ChatPreferences(defaults: defaults)
        let reply = message([
            activity("act_a", "read_file", context: "notes.md", state: .done),
            activity("act_b", "skill_view", kind: .skill, context: "alpha → refs/guide.md", state: .done),
            activity("act_c", "unknown_tool", context: "자료", state: .failed),
            activity("act_d", "skill_other", kind: .skill, state: .done),
            activity("act_e", "web_search", context: "날씨")
        ])
        defaults.set(ToolDisplayMode.detailed.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        let detailed = FlightStep.rows(message: reply, preferences: prefs)
        #expect(detailed.map(\.number) == [1, 2, 3, 4, 5])
        #expect(detailed.map(\.text) == [
            "파일 읽기 · notes.md", "스킬 읽기 · alpha · refs/guide.md", "도구 사용 · 자료", "스킬 확인", "웹 검색 중 · 날씨"
        ])
        #expect(detailed.map(\.state) == [.done, .done, .failed, .done, .running])
        #expect(detailed.map(\.trailing) == ["2초", "2초", "실패 · 2초", "2초", ""])
        defaults.set(ToolDisplayMode.summary.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        let summary = FlightStep.rows(message: reply, preferences: prefs)
        #expect(summary.map(\.text) == ["파일 읽기", "스킬 읽기 · alpha", "도구 사용", "스킬 확인", "웹 검색 중"])
        defaults.set(ToolDisplayMode.off.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        #expect(FlightStep.rows(message: reply, preferences: prefs).isEmpty)
    }

    @Test func browserStepsShowReadableAction() {
        let (defaults, _, cleanup) = TestDefaults.make("flight-browser")
        defer { cleanup() }
        let prefs = ChatPreferences(defaults: defaults)
        let reply = message([
            activity("act_a", "browser_exec", context: "날짜 고르는 중"),
            activity("act_b", "browser_exec", context: "날짜 고르는 중", state: .done),
            activity("act_c", "browser_exec", context: "날짜 고르는 중", state: .failed),
            activity("act_d", "browser_navigate", context: "https://example.com/path", state: .done),
            activity("act_e", "browser_vault", context: "카드"),
            activity("act_f", "browser_vault", context: "카드", state: .done),
            activity("act_g", "terminal", context: "open https://example.com", state: .done)
        ])
        defaults.set(ToolDisplayMode.detailed.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        let detailed = FlightStep.rows(message: reply, preferences: prefs)
        #expect(detailed.map(\.text) == [
            "브라우저 조작 중 · 날짜 고르는 중", "브라우저 조작 · 날짜 고르는 중", "브라우저 조작 · 날짜 고르는 중", "브라우저 조작",
            "저장된 로그인·카드 입력 중", "저장된 로그인·카드 입력", "명령 실행 · open https://example.com"
        ])
        #expect(detailed[2].trailing == "실패 · 2초")
        defaults.set(ToolDisplayMode.summary.rawValue, forKey: ChatPreferences.Keys.toolDisplay)
        #expect(FlightStep.rows(message: reply, preferences: prefs).map(\.text) == [
            "브라우저 조작 중", "브라우저 조작", "브라우저 조작", "브라우저 조작",
            "저장된 로그인·카드 입력 중", "저장된 로그인·카드 입력", "명령 실행"
        ])
    }
}
