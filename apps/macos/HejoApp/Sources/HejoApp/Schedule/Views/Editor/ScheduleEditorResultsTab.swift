// `결과 보내기` 칸: 받을 곳, 실패했을 때, 머리말, 답장.
import HejoCore
import SwiftUI

struct ScheduleEditorResultsTab: View {
    @Binding var desk: ScheduleEditorDesk
    let state: ScheduleEditorState
    let choices: ScheduleChoices
    let staff: [ScheduleStaff]

    private var deliver: [String] { desk.draft.deliver }
    private var messengers: [DeliveryTarget] { choices.targets.filter { !["local", "bot-chat"].contains(ScheduleWords.platform($0.id)) } }
    private var bots: [DeliveryTarget] { choices.targets.filter { ScheduleWords.platform($0.id) == "bot-chat" } }

    private func place(_ token: String) -> String { ScheduleWords.place(token, targets: choices.targets, staff: staff) }

    var body: some View {
        ScheduleEditorRow(label: "받을 곳", note: placeNote) {
            ScheduleChoice("HEJO 대화", selected: desk.toHejo, id: "schedule.editor.to.hejo") {
                desk.toggleHejo(topics: state.topics, projects: state.projects)
            }
            .disabled(desk.draft.scriptOnly || !canReceive)
            ScheduleChoice("저장만", selected: desk.savesOnly, id: "schedule.editor.to.local") { desk.saveOnly() }
            option("inbox")
            ForEach(messengers) { option($0.id) }
            option("all")
            ScheduleChoice("단체 대화방", selected: desk.room != nil, id: "schedule.editor.to.room") { desk.room = desk.room == nil ? "" : nil }
            ScheduleChoice("다른 주소", selected: desk.address != nil, id: "schedule.editor.to.address") {
                desk.address = desk.address == nil ? "" : nil
            }
            let left = bots.filter { !deliver.contains($0.id) }
            if !left.isEmpty {
                ScheduleEditorMenu(label: "직원의 봇 대화 더하기", value: "직원의 봇 대화", id: "schedule.editor.to.bot") {
                    ForEach(left) { bot in ScheduleEditorItem(place(bot.id)) { desk.toggle(bot.id) } }
                }
            }
            // 단추가 따로 없는 것: 봇 대화, 단체 대화방, 다른 주소, 이 화면이 모르는 값.
            ForEach(deliver.filter { token in !["local", "inbox", "all"].contains(token) && !messengers.contains { $0.id == token } }, id: \.self) { token in
                ScheduleEditorPicked(title: place(token), id: "schedule.editor.place.\(token)") { desk.toggle(token) }
            }
        }
        if desk.toHejo || desk.draft.scriptOnly {
            ScheduleEditorRow(label: "HEJO 대화") { ScheduleEditorTopicMenu(desk: $desk, state: state) }
        }
        if state.choiceSupported {
            ScheduleEditorRow(label: "고르기 카드", note: cardNote) {
                ScheduleChoice("카드로만 받기", selected: desk.draft.choiceOnly, id: "schedule.editor.choiceOnly") {
                    desk.draft.choiceOnly.toggle()
                }
            }
        }
        if desk.room != nil {
            ScheduleEditorRow(label: "단체 대화방", note: "Hermes 단체 대화방의 번호를 적어 주세요.") {
                ScheduleEditorField(label: "방 번호", text: Binding(get: { desk.room ?? "" }, set: { desk.room = $0 }), placeholder: "방 번호", width: 300,
                                    id: "schedule.editor.room") { desk.addRoom() }
                SchedulePill(title: "더하기", id: "schedule.editor.room.add") { desk.addRoom() }
            }
        }
        if desk.address != nil {
            ScheduleEditorRow(label: "다른 주소") {
                ScheduleEditorField(label: "받을 주소", text: Binding(get: { desk.address ?? "" }, set: { desk.address = $0 }),
                                    placeholder: "예: telegram:대화방 번호", width: 300, id: "schedule.editor.address") { desk.addAddress() }
                SchedulePill(title: "더하기", id: "schedule.editor.address.add") { desk.addAddress() }
            }
        }
        ScheduleEditorRow(label: "실패하면") { failure }
        ScheduleEditorRow(label: "머리말과 꼬리말") {
            wrap("기본", nil, id: "auto")
            wrap("붙이기", true, id: "on")
            wrap("빼고 답만", false, id: "off")
        }
        if desk.reachesMessenger || desk.draft.attach {
            ScheduleEditorRow(label: "답장", note: "메신저에서 결과에 답장하면 이어서 대화해요. HEJO 대화에서는 항상 이어져요.") {
                ScheduleChoice("답장하면 이어서 대화하기", selected: desk.draft.attach, id: "schedule.editor.attach") { desk.draft.attach.toggle() }
            }
        }
    }

    private var canReceive: Bool { desk.toHejo || desk.defaultDestination(topics: state.topics, projects: state.projects) != .none }

    private var cardNote: String {
        if state.initial.choiceOnly && !desk.draft.choiceOnly {
            return "끄면 기다리던 카드가 닫히고, 연결한 대화에 다음 예약부터 결과 원문이 올라와요."
        }
        if state.initial.choiceOnly && desk.draft.destination != state.initial.destination {
            return "받을 대화를 바꾸거나 연결을 끊으면 이전 대화에서 기다리던 카드가 닫혀요."
        }
        return "예약 결과 원문을 올리지 않고 직원이 준비한 카드만 일반 대화 한 곳에 올려요."
    }

    private func option(_ token: String) -> some View {
        ScheduleChoice(place(token), selected: deliver.contains(token), id: "schedule.editor.to.\(token)") { desk.toggle(token) }
    }

    private func wrap(_ title: String, _ value: Bool?, id: String) -> some View {
        ScheduleChoice(title, selected: desk.draft.wrap == value, id: "schedule.editor.wrap.\(id)") { desk.draft.wrap = value }
    }

    private var placeNote: String {
        var notes: [String] = []
        if !desk.draft.scriptOnly, !canReceive { notes.append("이 직원이 있는 HEJO 대화가 없어요.") }
        for token in deliver {
            if messengers.contains(where: { $0.id == token && !$0.ready }) {
                notes.append("\(place(token)): 받을 채널을 아직 정하지 않아서 지금은 보내지 못해요.")
            } else if choices.phase == .ready, !token.contains(":"), !["local", "inbox", "all", "origin", "bot-chat"].contains(token),
                      !messengers.contains(where: { $0.id == token }) {
                notes.append("\(place(token)): 이 직원에게 연결되어 있지 않아요.")
            }
        }
        return (notes + ["여러 곳을 함께 고를 수 있어요."]).joined(separator: " ")
    }

    // MARK: 실패했을 때

    private var failure: some View {
        let now = desk.draft.failure
        var places = ["inbox"] + messengers.map(\.id) + bots.map(\.id)
        places += deliver.filter { !places.contains($0) && !["local", "all"].contains($0) }
        if case .to(let token) = now, !places.contains(token) { places.append(token) }
        let value = switch now {
        case .same: "같은 곳에 알리기"
        case .silent: "알리지 않기"
        case .to(let token): place(token)
        }
        return ScheduleEditorMenu(label: "실패하면", value: value, id: "schedule.editor.failure") {
            ScheduleEditorItem("같은 곳에 알리기", selected: now == .same) { desk.draft.failure = .same }
            ScheduleEditorItem("알리지 않기", selected: now == .silent) { desk.draft.failure = .silent }
            Divider()
            ForEach(places, id: \.self) { token in
                ScheduleEditorItem(place(token), selected: now == .to(token)) { desk.draft.failure = .to(token) }
            }
        }
    }
}
