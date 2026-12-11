// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 컨텍스트 원 팝오버 글(I9). 모르는 값은 `알 수 없음`.
struct ContextSummary: Equatable {
    var percent: Int?
    var usageText: String
    var percentText: String
    var estimated: Bool
    /// 원에 마우스를 올렸을 때의 도움말.
    var helpText: String

    static func make(context: AgentContext?) -> ContextSummary {
        let percent = TerminalFormat.contextPercent(used: context?.used, limit: context?.limit, percent: context?.percent)
        let usage: String
        if let context, context.used != nil || context.limit != nil {
            usage = "\(TerminalFormat.tokens(context.used)) / \(TerminalFormat.tokens(context.limit)) 토큰"
        } else {
            usage = "알 수 없음"
        }
        return ContextSummary(
            percent: percent, usageText: usage, percentText: percent.map { "\($0)%" } ?? "알 수 없음",
            estimated: context?.estimated == true,
            helpText: percent.map { "컨텍스트 \($0)%" } ?? "컨텍스트 사용량을 알 수 없어요")
    }
}
