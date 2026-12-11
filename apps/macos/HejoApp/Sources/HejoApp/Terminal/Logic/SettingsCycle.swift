// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 입력창 칩 단축키의 다음 값 계산(I6): ⌘/ 모델(보이는 최신 모델만), ⌘⇧/ 추론, ⇧Tab 허용.
enum SettingsCycle {
    /// ⌘/: 보이는 최신 모델만 Claude → Codex 순으로 돈다(`ModelCatalog.nextForCycle()`). 최신 모델이 둘 미만이면 `nil`.
    static func nextModel(in catalog: ModelCatalog) -> ModelRef? { catalog.nextForCycle() }

    /// 목록에서 지금 모델 다음 것(끝이면 처음). 목록에 없거나 모르면 첫 것. 둘 미만이면 `nil`(바꿀 것이 없다).
    static func nextModel(current: ModelRef?, among refs: [ModelRef]) -> ModelRef? {
        guard refs.count >= 2 else { return nil }
        guard let current, let index = refs.firstIndex(of: current) else { return refs[0] }
        return refs[(index + 1) % refs.count]
    }

    /// `nextModel(current:among:)`을 모델 줄 목록에 그대로 적용한다(제공자 거르기 없음).
    static func nextModel(current: ModelRef?, in models: [ModelOption]) -> ModelRef? {
        nextModel(current: current, among: models.map(\.ref))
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
