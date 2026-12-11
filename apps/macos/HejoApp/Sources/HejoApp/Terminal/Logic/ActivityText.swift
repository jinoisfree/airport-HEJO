// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 직원 답의 도구·스킬 사용 표시 글(H4·H5). 순수 함수라 시험한다.
enum ActivityText {
    /// 활동 하나의 한 줄 글: `도구 · 이름 · 요약`, `스킬 · 이름`(요약이 있으면 뒤에 붙인다), `생각 중`.
    static func line(for activity: Activity) -> String {
        switch activity.kind {
        case .thinking:
            return activity.label.isEmpty ? "생각 중" : activity.label
        case .tool, .skill:
            let prefix = activity.kind == .tool ? "도구" : "스킬"
            let name = activity.label.isEmpty ? activity.name : activity.label
            var parts = [prefix, name]
            if let context = activity.context, !context.isEmpty { parts.append(context) }
            return parts.joined(separator: " · ")
        }
    }

    /// 작업 줄 글. 진행 중인 활동이 있으면 가장 최근 것, 없으면 답이 써지고 있는지에 따라 안내.
    static func workLine(activities: [Activity], hasText: Bool) -> String {
        if let running = activities.last(where: { $0.state == .running }) { return line(for: running) }
        return hasText ? "답변을 작성하고 있습니다" : "답변을 준비하고 있습니다"
    }

    /// 끝난 답 아래 접힌 줄: `도구 2개 · 스킬 1개 사용`. 생각은 세지 않는다. 쓴 것이 없으면 `nil`.
    static func usageSummary(_ activities: [Activity]) -> String? {
        let tools = activities.filter { $0.kind == .tool }.count
        let skills = activities.filter { $0.kind == .skill }.count
        var parts: [String] = []
        if tools > 0 { parts.append("도구 \(tools)개") }
        if skills > 0 { parts.append("스킬 \(skills)개") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + " 사용"
    }

    static func stateLabel(_ state: ActivityState) -> String {
        switch state {
        case .running: return "진행"
        case .done: return "완료"
        case .failed: return "실패"
        }
    }

    /// 걸린 시간. 아직 끝나지 않았거나 시각을 읽지 못하면 `nil`.
    static func duration(of activity: Activity) -> String? {
        guard let endedAt = activity.endedAt,
              let start = Timestamp.date(from: activity.startedAt), let end = Timestamp.date(from: endedAt) else { return nil }
        let seconds = Int(end.timeIntervalSince(start).rounded())
        if seconds <= 0 { return "1초 미만" }
        if seconds < 60 { return "\(seconds)초" }
        let minutes = seconds / 60, rest = seconds % 60
        return rest == 0 ? "\(minutes)분" : "\(minutes)분 \(rest)초"
    }

    /// 작업 줄의 경과 초(답이 만들어진 때부터). 시각을 읽지 못하면 `nil`.
    static func elapsedSeconds(since iso: String, now: Date) -> Int? {
        guard let start = Timestamp.date(from: iso) else { return nil }
        return max(0, Int(now.timeIntervalSince(start)))
    }

    /// 경과 초 표시(`12초`, `1분 5초`).
    static func elapsedText(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)초" }
        let rest = seconds % 60
        return rest == 0 ? "\(seconds / 60)분" : "\(seconds / 60)분 \(rest)초"
    }

    static let stopRequestedText = "중지를 요청했어요"
}
