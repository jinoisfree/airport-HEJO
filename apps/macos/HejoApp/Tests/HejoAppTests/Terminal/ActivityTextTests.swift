import HejoCore
import Testing

@testable import HejoApp

@Suite struct ActivityTextTests {
    @Test func oldActivityDataOnlySelectsKnownDescriptions() {
        let label = "검색 user@example.com"
        let context = String(repeating: "가", count: 116) + "\n010-0000-0000 → /tmp/example.txt"
        let cases: [(ActivityKind, String, String)] = [
            (.tool, "read_file", "파일 읽기"),
            (.skill, "skill_view", "스킬 읽기"),
            (.skill, "skill_unknown_name", "스킬 확인"),
            (.tool, "browser_unknown_name", "도구 사용"),
            (.tool, "skill_view", "도구 사용"),
            (.thinking, "thinking", "생각"),
        ]
        for (kind, name, expected) in cases {
            var activity = Activity(id: "act_1", kind: kind, name: name, label: label, context: context,
                                    state: .running, startedAt: "2026-01-01T00:00:00Z")
            #expect(ActivityText.line(for: activity) == expected + " 중")
            activity.state = .done
            #expect(ActivityText.line(for: activity) == expected)
            #expect(ActivityText.action(for: activity) == expected)
            activity.state = .failed
            #expect(ActivityText.line(for: activity) == expected)
            #expect(ActivityText.stateLabel(activity.state) == "실패")
        }
    }
}
