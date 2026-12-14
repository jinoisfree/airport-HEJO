// 설정 창 직원 탭의 모델 선택 상자에 보일 값(순수 계산). 입력창과 같은 `ModelCatalog`로 Claude·Codex 계열마다 제공자 하나만 남기고
// `최신`·`이전 모델` 두 구역으로 나눈다. 모델 이름·버전은 적어 두지 않는다(목록은 연결된 Hermes가 준다).
import Foundation
import HejoCore

enum AgentModelChoiceText {
    static let latestSection = "최신"
    static let previousSection = "이전 모델"
    /// Hermes가 모델을 줬지만 Claude·Codex 것이 하나도 없을 때 선택 상자 대신 보이는 한 줄.
    static let noTwoProviders = "Claude·Codex 모델이 없습니다"

    static func currentLine(_ model: AgentModelRef?, options: ModelOptions?) -> String {
        guard let model else { return "지금: 프로필 기본" }
        let sources = options?.models.map { ModelRef(provider: $0.ref.provider, id: $0.ref.id) } ?? []
        let name = ModelCatalog.displayName(for: ModelRef(provider: model.provider, id: model.id), among: sources)
        return "지금: \(name) · \(ModelCatalog.providerLabel(for: model.provider))"
    }
}

struct AgentModelChoice: Equatable {
    /// 선택 상자의 한 항목. 두 제공자 밖의 현재 모델은 고를 수 없는 `outside`로 둔다.
    enum Tag: Hashable {
        case model(AgentModelRef)
        case outside(AgentModelRef)
    }

    /// 화면이 보일 모양.
    enum Mode: Equatable {
        /// Hermes가 모델을 하나도 주지 않았다: 기존 직접 입력 칸(제공자·모델 id·적용)을 그대로 둔다.
        case directEntry
        /// Hermes가 모델을 줬지만 Claude·Codex 것이 없다: 선택 상자 대신 안내 한 줄.
        case notice(String)
        /// 시스템 선택 상자.
        case picker
    }

    /// 선택 상자의 구역 하나(`최신` 또는 `이전 모델`). 줄 순서는 Claude → Codex, 제공자 안은 Hermes가 준 순서다.
    struct Group: Equatable, Identifiable {
        var title: String
        var entries: [ModelCatalog.Entry]
        var id: String { title }
    }

    let catalog: ModelCatalog

    /// `current`는 그 직원 설정의 모델(`config.model`)이다. 없으면 `options.current`를 쓴다.
    init(options: ModelOptions?, current: AgentModelRef?) {
        let options = options ?? ModelOptions(current: nil, models: [])
        catalog = ModelCatalog(options: ModelOptions(current: current ?? options.current, models: options.models))
    }

    var mode: Mode {
        if catalog.sourceCount == 0 { return .directEntry }
        if catalog.isEmpty { return .notice(AgentModelChoiceText.noTwoProviders) }
        return .picker
    }

    /// 빈 구역은 뺀다.
    var groups: [Group] {
        [Group(title: AgentModelChoiceText.latestSection, entries: catalog.latestEntries),
         Group(title: AgentModelChoiceText.previousSection, entries: catalog.sections.flatMap(\.previous))]
            .filter { !$0.entries.isEmpty }
    }

    /// 현재 모델이 보이는 목록 밖이면 선택 상자 맨 위의 고를 수 없는 줄과 그 항목.
    var outsideLine: String? { catalog.outsideCurrentLine }
    var outsideTag: Tag? {
        catalog.outsideCurrent.map { .outside(AgentModelRef(provider: $0.provider, id: $0.id)) }
    }

    /// 선택 상자에 표시될 값. 현재 모델이 보이면 그 줄, 밖이면 `현재: <표시 이름>` 줄, 모르면 첫 줄.
    var selection: Tag? {
        if let entry = catalog.currentEntry { return .model(entry.agentRef) }
        if let outsideTag { return outsideTag }
        return catalog.entries.first.map { .model($0.agentRef) }
    }

    /// 선택 상자에서 고른 항목을 `setModel`에 보낼 값으로. 고를 수 없는 줄이나 이미 선택된 항목이면 `nil`(아무것도 보내지 않는다).
    func reference(for tag: Tag) -> AgentModelRef? {
        guard case .model(let ref) = tag, tag != selection else { return nil }
        return catalog.entries.contains { $0.agentRef == ref } ? ref : nil
    }
}
