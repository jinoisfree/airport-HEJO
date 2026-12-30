// 새 예약·고치기의 다섯 칸 창. 쓰는 글은 이 화면이 들고, 모델에는 쓰던 내용이 있는지와 저장할 때의 값만 넘긴다.
import SwiftUI

/// `state.session`이 바뀌면 새로 만든다(`ScheduleView`의 `.id`). 그 밖의 값이 새로 와도 쓰던 글은 그대로다.
struct ScheduleEditorView: View {
    let state: ScheduleEditorState
    let staff: [ScheduleStaff]
    let now: Date
    let canChange: Bool
    let text: ScheduleText
    let send: ScheduleSend
    @Local private var desk: ScheduleEditorDesk
    @Local private var tab: ScheduleEditorState.Tab
    /// 마지막으로 누른 저장이 `멈춘 채 저장`이었는가. `이어서 저장`이 그대로 잇는다.
    @Local private var held = false
    @Local private var pen: ScheduleEditorPen
    @Environment(\.palette) private var palette

    init(state: ScheduleEditorState, staff: [ScheduleStaff], now: Date, canChange: Bool, text: ScheduleText = ScheduleText(),
         send: @escaping ScheduleSend) {
        self.state = state
        self.staff = staff
        self.now = now
        self.canChange = canChange
        self.text = text
        self.send = send
        _desk = Local(wrappedValue: ScheduleEditorDesk(isNew: state.mode == .create, initial: state.initial, now: now,
                                                       zone: text.calendar.timeZone))
        _tab = Local(wrappedValue: state.tab)
        _pen = Local(wrappedValue: ScheduleEditorPen { send(.closeEditor) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            tabs
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if tab != .basic, tab != .rules, choices.phase != .ready {
                        ScheduleEditorChoicesNotice(phase: choices.phase) { send(.loadChoices(profile: desk.draft.profile)) }
                    }
                    content
                }
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(tab)
            Rectangle().fill(palette.agentBubbleBorder).frame(height: 1)
            notices
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.cardInk)
        .frame(maxWidth: 720, maxHeight: 640)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.composerBorder))
        .shadow(color: .black.opacity(0.4), radius: 30, y: 14)
        .environment(\.scheduleEditorPen, pen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("schedule.editor")
        .onAppear {
            let profile = desk.draft.profile
            if !profile.isEmpty, state.choices.profile != profile || state.choices.phase == .idle { send(.loadChoices(profile: profile)) }
        }
        .onChange(of: state.choices, initial: true) { desk.settle(state.choices) }
        .onChange(of: desk.isDirty) { _, dirty in send(.setEditorDirty(dirty)) }
    }

    /// 지금 고른 직원의 선택지. 다른 직원의 것은 쓰지 않는다.
    private var choices: ScheduleChoices {
        state.choices.profile == desk.draft.profile ? state.choices : ScheduleChoices(profile: desk.draft.profile, phase: .loading)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .basic: ScheduleEditorBasicTab(desk: $desk, state: state, staff: staff, now: now, text: text, send: send)
        case .results: ScheduleEditorResultsTab(desk: $desk, state: state, choices: choices, staff: staff)
        case .materials: ScheduleEditorMaterialsTab(desk: $desk, choices: choices)
        case .ai: ScheduleEditorAITab(desk: $desk, choices: choices, wipesTools: state.toolsCannotInherit && !desk.movesStaff)
        case .rules: ScheduleEditorRulesTab(desk: $desk, now: now)
        }
    }

    // MARK: 머리

    private var title: String { desk.isNew ? "새 예약" : "예약 고치기" }

    private var header: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { send(.closeEditor) } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.hejo).keyboardShortcut(.cancelAction)
            .help("닫기 (Esc)")
            .accessibilityLabel("닫기")
            .accessibilityIdentifier("schedule.editor.close")
        }
        .padding(.leading, 24).padding(.trailing, 16).padding(.top, 14)
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(ScheduleEditorState.Tab.allCases, id: \.self) { item in
                let selected = item == tab, changed = desk.isChanged(item)
                Button { tab = item } label: {
                    HStack(spacing: 6) {
                        Text(ScheduleWords.tab(item)).fontWeight(selected ? .semibold : .regular)
                        if changed { Circle().fill(palette.accent).frame(width: 6, height: 6) }
                    }
                    .foregroundStyle(selected ? palette.cardInk : palette.cardSubtle)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(selected ? palette.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.hejo)
                .accessibilityLabel(ScheduleWords.tab(item))
                .accessibilityValue(changed ? "바꾼 설정 있음" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("schedule.editor.tab.\(item.rawValue)")
            }
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    // MARK: 알림

    @ViewBuilder private var notices: some View {
        if !desk.dropped.isEmpty {
            band("\(staffName)에게 없는 것은 뺐어요: \(desk.dropped.joined(separator: ", "))", SkillBrowseColors.accentInk(palette),
                 id: "schedule.editor.dropped")
        }
        if let error = state.error, !error.isEmpty { band(error, palette.skillRed, id: "schedule.editor.error") }
        if state.canContinue {
            band("멈춘 예약이 남아 있어요. ‘이어서 저장’을 누르면 같은 예약으로 이어 가요.", SkillBrowseColors.accentInk(palette),
                 id: "schedule.editor.continue.note")
        }
    }

    private func band(_ words: String, _ color: Color, id: String) -> some View {
        Text(words)
            .font(.system(size: 12.5)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 10)
            .accessibilityIdentifier(id)
            .onAppear { AccessibilityNotification.Announcement(words).post() }
    }

    private var staffName: String { staff.first { $0.profile == desk.draft.profile }?.name ?? "이 직원" }

    // MARK: 바닥

    private var problem: ScheduleEditorDesk.Problem? {
        if let problem = desk.problem(now: now, staff: staff, choices: state.choices) { return problem }
        guard desk.draft.choiceOnly else { return nil }
        let canDisconnect = !desk.isNew && state.initial.choiceOnly && !desk.movesStaff
        return desk.payload.choiceProblem(topics: state.topics, projects: state.projects, canDisconnect: canDisconnect)
            .map { .init(tab: .results, text: $0) }
    }

    private var footer: some View {
        let problem = problem, locked = problem != nil || !canChange || state.saving
        return HStack(spacing: 8) {
            Group {
                if state.saving {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text("저장하고 있어요")
                    }
                } else if !canChange {
                    summary("연결이 끊겨 지금은 저장할 수 없어요", sub: ["쓴 글은 그대로 남아 있어요."])
                } else if let problem {
                    reason(problem)
                } else {
                    first
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SchedulePill(title: "닫기", id: "schedule.editor.cancel") { send(.closeEditor) }
            if desk.isNew, !state.canContinue {
                SchedulePill(title: "멈춘 채 저장", id: "schedule.editor.hold") { save(paused: true) }.disabled(locked)
            }
            SchedulePill(title: state.canContinue ? "이어서 저장" : desk.isNew ? "예약하기" : "저장", prominent: true, id: "schedule.editor.save") {
                save(paused: state.canContinue ? held : !desk.isNew && state.paused)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(locked)
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
    }

    private func save(paused: Bool) {
        pen.settle()
        // 마지막 글자가 들어가면서 저장할 수 없는 값이 될 수 있다.
        guard problem == nil else { return }
        held = paused
        send(.save(desk.payload, paused: paused))
    }

    /// 저장할 수 없는 까닭. 누르면 그 칸으로 간다. 아직 아무것도 적지 않았으면 붉게 보이지 않는다.
    private func reason(_ problem: ScheduleEditorDesk.Problem) -> some View {
        Button { tab = problem.tab } label: {
            VStack(alignment: .leading, spacing: 2) {
                ScheduleEditorNote(ScheduleWords.tab(problem.tab))
                Text(problem.text).fontWeight(.semibold)
                    .foregroundStyle(desk.isDirty || !desk.draft.text.isEmpty ? palette.skillRed : palette.cardInk)
                    .multilineTextAlignment(.leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("저장하려면: \(problem.text)")
        .accessibilityHint("\(ScheduleWords.tab(problem.tab)) 칸으로 가요")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("schedule.editor.problem")
    }

    private var first: some View {
        let preview = desk.preview(now: now, text: text)
        let stays = !desk.isNew && state.paused ? ["멈춘 예약이라 저장해도 켜지지 않아요."] : []
        return summary(preview.main, title: preview.title, sub: preview.sub + stays)
    }

    private func summary(_ main: String, title: String? = nil, sub: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title { ScheduleEditorNote(title) }
            Text(main).fontWeight(.semibold)
            ForEach(sub, id: \.self) { ScheduleEditorNote($0) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("schedule.editor.first")
    }
}
