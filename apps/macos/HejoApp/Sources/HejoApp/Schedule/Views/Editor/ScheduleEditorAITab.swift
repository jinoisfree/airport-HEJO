// `AI` 칸(제공자, 모델, 생각 깊이, 도구, 주소)과 `실행 규칙` 칸(놓쳤을 때, 늦어도 되는 시간, 횟수, 시간대).
import HejoCore
import SwiftUI

struct ScheduleEditorAITab: View {
    @Binding var desk: ScheduleEditorDesk
    let choices: ScheduleChoices
    /// 저장된 도구 목록이 비어 있어 `직원 설정 그대로`로 되돌릴 수 없다.
    let wipesTools: Bool

    private static let own = "직원 설정 그대로"

    private var providers: [(id: String, name: String)] {
        var found: [(id: String, name: String)] = []
        for model in choices.models where !found.contains(where: { $0.id == model.provider }) { found.append((model.provider, model.providerName)) }
        for id in ["custom", desk.draft.provider] where !id.isEmpty && !found.contains(where: { $0.id == id }) {
            found.append((id, id == "custom" ? "직접 연결한 서버" : id))
        }
        return found
    }

    var body: some View {
        ScheduleEditorRow(label: "모델 제공자", note: providerNote) {
            ScheduleEditorMenu(label: "모델 제공자", value: providers.first { $0.id == desk.draft.provider }?.name ?? Self.own,
                               id: "schedule.editor.provider") {
                ScheduleEditorItem(Self.own, selected: desk.draft.provider.isEmpty) { desk.choose(provider: "") }
                ForEach(providers, id: \.id) { provider in
                    ScheduleEditorItem(provider.name, selected: provider.id == desk.draft.provider) { desk.choose(provider: provider.id) }
                }
            }
        }
        ScheduleEditorRow(label: "모델", note: desk.draft.model == .pinCurrent ? "저장하면 지금 쓰는 모델의 이름으로 바뀌어요." : nil) { model }
        ScheduleEditorRow(label: "생각 깊이") {
            ScheduleEditorMenu(label: "생각 깊이", value: desk.draft.effort.map(ScheduleWords.effort) ?? Self.own, id: "schedule.editor.effort") {
                ScheduleEditorItem(Self.own, selected: desk.draft.effort == nil) { desk.draft.effort = nil }
                ForEach(ScheduleDraft.Effort.allCases, id: \.self) { effort in
                    ScheduleEditorItem(ScheduleWords.effort(effort), selected: desk.draft.effort == effort) { desk.draft.effort = effort }
                }
            }
        }
        ScheduleEditorRow(label: "쓸 수 있는 도구", note: toolsNote) { tools }
        ScheduleEditorRow(label: "모델 서버 주소", note: "직접 연결한 서버를 쓸 때 적어요.") {
            ScheduleEditorField(label: "모델 서버 주소", text: $desk.draft.baseURL, placeholder: "비우면 기본", width: 300, id: "schedule.editor.baseURL")
        }
    }

    private var providerNote: String? {
        desk.draft.provider.isEmpty || desk.draft.model != .inherit ? nil : "모델도 골라 주세요. 고르지 않으면 직원의 기본 모델 이름을 이 제공자에게 보내요."
    }

    // MARK: 모델

    @ViewBuilder private var model: some View {
        let now = desk.draft.model, provider = desk.draft.provider
        ScheduleEditorMenu(label: "모델", value: modelName, id: "schedule.editor.model") {
            ScheduleEditorItem(Self.own, selected: now == .inherit) { desk.choose(model: .inherit, provider: "") }
            ScheduleEditorItem("지금 모델로 고정", selected: now == .pinCurrent) { desk.choose(model: .pinCurrent) }
            Divider()
            if provider.isEmpty {
                ForEach(providers.filter { item in choices.models.contains { $0.provider == item.id } }, id: \.id) { item in
                    Menu(item.name) { models(of: item.id) }
                }
            } else {
                models(of: provider)
            }
            Divider()
            ScheduleEditorItem("직접 적기", selected: desk.typesModel) {
                if case .named = now {} else { desk.choose(model: .named("")) }
                desk.typesModel = true
            }
        }
        if desk.typesModel, case .named(let name) = now {
            ScheduleEditorField(label: "모델 이름", text: Binding(get: { name }, set: { desk.draft.model = .named($0) }), placeholder: "모델 이름", width: 260,
                                id: "schedule.editor.model.name")
        }
    }

    private func models(of provider: String) -> some View {
        ForEach(choices.models.filter { $0.provider == provider }, id: \.id) { option in
            ScheduleEditorItem(ModelCatalog.displayName(for: option.id),
                               selected: desk.draft.model == .named(option.id) && desk.draft.provider == provider) {
                // 이름만 보내면 직원의 기본 제공자가 모르는 모델일 수 있다.
                desk.choose(model: .named(option.id), provider: provider)
            }
        }
    }

    private var modelName: String {
        switch desk.draft.model {
        case .inherit: Self.own
        case .pinCurrent: "지금 모델로 고정"
        case .named(let name): desk.typesModel ? "직접 적기" : ModelCatalog.displayName(for: name)
        }
    }

    // MARK: 도구

    private var picked: [String]? { if case .only(let names) = desk.draft.tools { names } else { nil } }

    private var toolsNote: String? {
        if let picked { return picked.isEmpty ? "하나도 고르지 않으면 도구 없이 답만 해요." : nil }
        return wipesTools ? "지금은 도구가 모두 꺼져 있어요. 저장하면 직원이 켜 둔 도구를 모두 골라 적고, 나중에 직원 설정을 바꿔도 따라가지 않아요." : nil
    }

    @ViewBuilder private var tools: some View {
        ScheduleChoice(Self.own, selected: picked == nil, id: "schedule.editor.tools.inherit") { desk.draft.tools = .inherit }
        ScheduleChoice("골라서", selected: picked != nil, id: "schedule.editor.tools.only") { if picked == nil { desk.draft.tools = .only([]) } }
        if let picked {
            let known = choices.tools.filter { $0.configured || $0.enabled }
            ForEach(known.map(\.name) + picked.filter { name in !known.contains { $0.name == name } }, id: \.self) { name in
                ScheduleChoice(ScheduleWords.tool(name), selected: picked.contains(name), id: "schedule.editor.tool.\(name)") {
                    desk.draft.tools = .only(picked.contains(name) ? picked.filter { $0 != name } : picked + [name])
                }
                .help(choices.tools.first { $0.name == name }?.description ?? "")
            }
        }
    }
}

struct ScheduleEditorRulesTab: View {
    @Binding var desk: ScheduleEditorDesk
    let now: Date

    var body: some View {
        ScheduleEditorRow(label: "놓쳤을 때", note: "기본은 반복 예약이면 한 번 실행하고, 한 번짜리는 건너뛰어요.") {
            catchUp("기본", nil, id: "auto")
            catchUp("켜지면 한 번 실행", true, id: "run")
            catchUp("건너뛰기", false, id: "skip")
        }
        ScheduleEditorRow(label: "늦어도 되는 시간", note: desk.hasClock
            ? "이보다 늦으면 놓친 것으로 봐요. 0이면 조금만 늦어도 건너뛰어요."
            : "매일, 매주처럼 시각을 정한 예약에만 쓸 수 있어요.") {
            if desk.hasClock {
                ScheduleEditorNumber(label: "늦어도 되는 시간(분)", value: $desk.draft.graceMinutes, blank: nil, placeholder: "자동", id: "schedule.editor.grace")
                ScheduleEditorNote("분 (0~1440)", size: 13).padding(.top, 6)
            } else {
                ScheduleEditorNote("자동", size: 13).padding(.top, 6)
            }
        }
        ScheduleEditorRow(label: "실행 횟수") {
            if desk.draft.rule.kind == .once {
                ScheduleEditorNote("한 번만 실행하는 예약이에요.", size: 13).padding(.top, 6)
            } else {
                ScheduleChoice("계속", selected: desk.draft.repeatTimes == nil, id: "schedule.editor.repeat.forever") { desk.draft.repeatTimes = nil }
                ScheduleChoice("정한 만큼만", selected: desk.draft.repeatTimes != nil, id: "schedule.editor.repeat.count") {
                    desk.draft.repeatTimes = desk.draft.repeatTimes ?? 5
                }
                if desk.draft.repeatTimes != nil {
                    // 빈 칸은 `계속`이 아니라 아직 적지 않은 것이다.
                    ScheduleEditorNumber(label: "실행 횟수", value: $desk.draft.repeatTimes, blank: 0, id: "schedule.editor.repeat.times")
                    ScheduleEditorNote("번", size: 13).padding(.top, 6)
                }
            }
        }
        ScheduleEditorRow(label: "시간대") {
            ScheduleEditorMenu(label: "시간대", value: ScheduleWords.zone(desk.draft.rule.timeZone), id: "schedule.editor.zone") {
                ForEach(zones, id: \.self) { zone in
                    ScheduleEditorItem(ScheduleWords.zone(zone), selected: zone == desk.draft.rule.timeZone) { desk.setTimeZone(zone, now: now) }
                }
                Divider()
                ScheduleEditorItem(ScheduleWords.zone(nil), selected: desk.draft.rule.timeZone == nil) { desk.setTimeZone(nil, now: now) }
            }
        }
    }

    /// 이 Mac의 시간대가 맨 앞이다.
    private var zones: [String] {
        var zones = [desk.zone.identifier]
        for zone in [desk.draft.rule.timeZone].compactMap(\.self) + ScheduleWords.zones where !zones.contains(zone) { zones.append(zone) }
        return zones
    }

    private func catchUp(_ title: String, _ value: Bool?, id: String) -> some View {
        ScheduleChoice(title, selected: desk.draft.catchUp == value, id: "schedule.editor.catchUp.\(id)") { desk.draft.catchUp = value }
    }
}
