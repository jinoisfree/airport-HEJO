// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 입력창 칩 단축키의 다음 값 계산(I6): ⌘/ 모델, ⌘⇧/ 추론, ⇧Tab 허용.
enum SettingsCycle {
    /// 목록에서 지금 모델 다음 것(끝이면 처음). 고를 수 있는 모델이 둘 미만이면 `nil`(바꿀 것이 없다).
    static func nextModel(current: ModelRef?, in models: [ModelOption]) -> ModelRef? {
        guard models.count >= 2 else { return nil }
        guard let current, let index = models.firstIndex(where: { $0.ref == current }) else { return models[0].ref }
        return models[(index + 1) % models.count].ref
    }

    /// Low → Medium → High → Max → Low. 프로필 기본(`nil`)이면 Low부터.
    static func nextReasoning(current: ReasoningLevel?) -> ReasoningLevel {
        let all = ReasoningLevel.allCases
        guard let current, let index = all.firstIndex(of: current) else { return all[0] }
        return all[(index + 1) % all.count]
    }

    /// Ask → Accept edits → Plan → Bypass → Ask. 값이 없으면 기본(Ask)의 다음.
    static func nextPermission(current: PermissionMode?) -> PermissionMode {
        let all = PermissionMode.allCases
        let index = all.firstIndex(of: current ?? .ask) ?? 0
        return all[(index + 1) % all.count]
    }
}
