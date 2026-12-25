// 예약 화면: 위 머리(탭·찾기·직원·단추)와 본문을 조립한다. 화면마다 값을 나눠 주고 누른 일은 모델에 넘긴다.
import SwiftUI

struct ScheduleView: View {
    let terminal: TerminalModel
    let model: ScheduleModel
    @Environment(\.palette) private var palette

    var body: some View {
        let state = model.state
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                ScheduleHeader(state: state, send: model.send)
                if state.phase == .ready, !state.isOnline { offlineBand }
                content(state)
            }
            .disabled(state.editor != nil)
            .accessibilityHidden(state.editor != nil)
            if let editor = state.editor {
                Color.black.opacity(0.35).contentShape(Rectangle()).accessibilityHidden(true)
                ScheduleEditorView(state: editor, staff: state.staff, now: state.now, canChange: state.isOnline, send: model.send)
                    .id(editor.session)
                    .accessibilityAddTraits(.isModal)
            }
        }
        // 창이 열려 있으면 창 아래쪽의 단추를 가리지 않게 위에 띄운다.
        .overlay(alignment: state.editor == nil ? .bottom : .top) {
            if let toast = state.toast {
                ScheduleToastView(toast: toast, send: model.send).id(toast.id).padding(.bottom, state.editor == nil ? 20 : 0)
            }
        }
        .onAppear { model.setVisible(true) }
        .onDisappear { model.setVisible(false) }
        .alert(promptTitle(state.prompt), isPresented: Binding(
            get: { model.state.prompt != nil }, set: { if !$0, model.state.prompt != nil { model.send(.cancelPrompt) } })
        ) {
            switch state.prompt {
            case .runPaused:
                Button("켜고 실행") { model.send(.confirmPrompt) }
                Button("취소", role: .cancel) { model.send(.cancelPrompt) }
            default:
                Button("버리기", role: .destructive) { model.send(.confirmPrompt) }
                Button("계속 쓰기", role: .cancel) { model.send(.cancelPrompt) }
            }
        } message: {
            Text(promptMessage(state.prompt))
        }
    }

    private func promptTitle(_ prompt: SchedulePrompt?) -> String {
        if case .runPaused(_, let name) = prompt { return "‘\(name)’은 멈춘 예약이에요" }
        return "쓰던 내용을 버릴까요?"
    }

    private func promptMessage(_ prompt: SchedulePrompt?) -> String {
        if case .runPaused = prompt { return "지금 실행하면 예약이 다시 켜지고 원래 일정대로 계속 실행돼요." }
        return "아직 저장하지 않은 내용은 되돌릴 수 없어요."
    }

    @ViewBuilder private func content(_ state: ScheduleState) -> some View {
        switch state.phase {
        case .ready: ready(state)
        case .loading:
            frame { ProgressView("예약을 불러오고 있어요").controlSize(.small) }
        case .offline:
            gate("Hermes와 연결이 끊겼어요", "다시 연결되면 이어서 보여 드려요.", "다시 연결", .reconnect)
        case .unavailable:
            gate("이 Hermes에서는 예약을 쓸 수 없어요", "Hermes를 업데이트한 뒤 다시 확인해 주세요. 다른 화면은 그대로 쓸 수 있어요.", "다시 확인", .reload)
        case .noStaff:
            gate("예약을 맡을 직원이 없어요", "직원을 먼저 고용해 주세요.", "직원 고용하기", .openHire)
        case .failed(let reason):
            gate("예약을 불러오지 못했어요", reason, "다시 확인", .reload)
        }
    }

    @ViewBuilder private func ready(_ state: ScheduleState) -> some View {
        let talk = state.talk
        if state.list.total == 0, talk == nil, state.tab == .list || state.tab == .week {
            frame { ScheduleEmptyView(staff: state.staff, canChange: state.isOnline, send: model.send) }
        } else {
            VStack(spacing: 14) {
                if state.tab == .list {
                    ScheduleBoardView(state: state.board, now: state.now, selected: state.selected, send: model.send)
                }
                HStack(alignment: .top, spacing: 12) {
                    switch state.tab {
                    case .list:
                        ScheduleListView(state: state.list, now: state.now, selected: state.selected,
                                         canChange: state.isOnline, send: model.send)
                    case .week:
                        ScheduleWeekView(state: state.week, selected: state.selected, send: model.send)
                    case .templates:
                        ScheduleTemplatesView(state: state.templates, query: state.query, staff: state.staff, now: state.now,
                                              canChange: state.isOnline, send: model.send)
                    case .check:
                        ScheduleCheckView(state: state.check, now: state.now, canChange: state.isOnline, send: model.send)
                    }
                    if let talk {
                        ScheduleTalkPane(terminal: terminal, talk: talk, send: model.send).frame(width: 448)
                    } else if state.tab != .templates {
                        detail(state).frame(width: 392)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private func detail(_ state: ScheduleState) -> some View {
        if let detail = state.detail {
            ScheduleDetailView(state: detail, now: state.now, canChange: state.isOnline, send: model.send)
                .id(detail.id)
                .scheduleCard()
        } else {
            ScheduleNoticePane(title: "예약을 골라 주세요", message: "왼쪽에서 누르면 자세히 볼 수 있어요.") { EmptyView() }
                .scheduleCard()
        }
    }

    private var offlineBand: some View {
        HStack(spacing: 10) {
            Text("Hermes와 연결이 끊겼어요. 끊기기 전 내용을 보여 드려요. 서버가 켜져 있으면 예약은 그대로 실행돼요.")
            Spacer(minLength: 8)
            SchedulePill(title: "다시 연결", id: "schedule.reconnect") { model.send(.reconnect) }
        }
        .padding(.horizontal, 14).frame(minHeight: 40)
        .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("schedule.offline")
    }

    private func gate(_ title: String, _ message: String, _ button: String, _ action: ScheduleAction) -> some View {
        frame {
            ScheduleNoticePane(title: title, message: message) {
                SchedulePill(title: button, id: "schedule.gate.action") { model.send(action) }
            }
        }
    }

    private func frame(@ViewBuilder _ inner: () -> some View) -> some View {
        inner()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.room, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5))
    }
}

private struct ScheduleHeader: View {
    let state: ScheduleState
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 16) {
            Text("예약").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
            if state.phase == .ready {
                HStack(spacing: 4) {
                    tab("목록", .list)
                    tab("주간", .week)
                    tab("견본", .templates)
                    tab("점검", .check)
                }
                Spacer(minLength: 8)
                if state.tab != .check {
                    SkillInputField(
                        kind: .singleLine, label: state.tab == .templates ? "견본 찾기" : "예약 찾기",
                        text: Binding(get: { state.query }, set: { _ in }), showsLabel: false,
                        placeholder: state.tab == .templates ? "견본 찾기" : "예약 찾기", accessibilityID: "schedule.search",
                        symbol: "magnifyingglass", onLiveText: { send(.setQuery($0)) })
                        .frame(width: 180)
                }
                if state.tab == .list || state.tab == .week { staffMenu }
                SchedulePill(title: "헤드에게 말하기", id: "schedule.talk") { send(.talkToHead) }.disabled(!state.isOnline)
                SchedulePill(title: "새 예약", symbol: "plus", prominent: true, id: "schedule.new") {
                    send(.newSchedule(text: "", profile: state.staffFilter))
                }
                .disabled(!state.isOnline)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(height: 36)
    }

    private func tab(_ title: String, _ tab: ScheduleTab) -> some View {
        let selected = state.tab == tab
        return Button { send(.selectTab(tab)) } label: {
            Text(title)
                .fontWeight(selected ? .semibold : .regular)
                .foregroundStyle(selected ? palette.accent : palette.ink)
                .padding(.horizontal, 11).frame(height: 32)
                .background(selected ? palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.hejo)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("schedule.tab.\(tab.rawValue)")
    }

    private var staffMenu: some View {
        let chosen = state.staff.first { $0.profile == state.staffFilter }
        return Menu {
            Button { send(.filterStaff(nil)) } label: { item("모든 직원", state.list.total, chosen == nil) }
            ForEach(state.staff) { person in
                Button { send(.filterStaff(person.profile)) } label: {
                    item(person.name, state.staffCounts[person.profile] ?? 0, person == chosen)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let chosen { AvatarView(profile: chosen.profile, name: chosen.name, size: 20) }
                Text(chosen?.name ?? "모든 직원").fontWeight(.semibold).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .overlay(Capsule().strokeBorder(palette.line))
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("직원 고르기")
        .accessibilityValue(chosen?.name ?? "모든 직원")
        .accessibilityIdentifier("schedule.staff")
    }

    @ViewBuilder private func item(_ name: String, _ count: Int, _ selected: Bool) -> some View {
        if selected { Label("\(name) \(count)", systemImage: "checkmark") } else { Text("\(name) \(count)") }
    }
}

/// 잠깐 뜨는 알림. 되돌리기가 있으면 모델이 7초 뒤에 거둔다.
private struct ScheduleToastView: View {
    let toast: ScheduleToast
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Text(toast.text)
            if toast.undo {
                Button("되돌리기") { send(.undo) }
                    .buttonStyle(.hejo).foregroundStyle(palette.accent)
                    .accessibilityIdentifier("schedule.toast.undo")
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 16).frame(minHeight: 40)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("schedule.toast")
        .task {
            AccessibilityNotification.Announcement(toast.text).post()
            guard !toast.undo else { return }
            try? await Task.sleep(for: .seconds(4.5))
            if !Task.isCancelled { send(.dismissToast(toast.id)) }
        }
    }
}
