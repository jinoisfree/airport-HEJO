import SwiftUI

/// 오른쪽 상세(392pt 카드의 안쪽). 단추와 말의 판정은 `ScheduleDetailPlan`에 있다.
struct ScheduleDetailView: View {
    let state: ScheduleDetailState
    let now: Date
    let canChange: Bool
    var text = ScheduleText()
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    /// 바꾸는 단추를 잠근다.
    private var locked: Bool { !canChange || state.busy }

    var body: some View {
        VStack(spacing: 0) {
            pass.padding([.horizontal, .top], 12)
            if let error = state.error, !error.isEmpty { errorBanner(error) }
            // 다른 예약으로 바뀌면 쓰던 글, 펼친 기록, 스크롤을 처음으로 돌린다.
            ScheduleDetailBody(state: state, now: now, locked: locked, text: text, send: send).id(state.id)
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.cardInk)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("예약 자세히")
        .accessibilityIdentifier("schedule.detail")
    }

    private var pass: some View {
        let stub = ScheduleDetailPlan.stub(state, text: text, now: now)
        return SchedulePass(
            caption: state.caption, title: state.name, staff: state.staff.name, id: "schedule.detail.pass",
            stub: .init(label: stub.label, word: stub.word, trouble: state.condition == .broken || state.condition == .stalled,
                        spoken: stub.spoken, id: "schedule.detail.stub"))
    }

    private func errorBanner(_ error: String) -> some View {
        Text(error)
            .fontWeight(.semibold).foregroundStyle(palette.skillRed)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.skillRed.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
            .padding([.horizontal, .top], 12)
            .accessibilityLabel("오류: " + error)
            .accessibilityIdentifier("schedule.detail.error")
    }

    @ViewBuilder private var footer: some View {
        let primary = ScheduleDetailPlan.primary(state)
        let secondary = ScheduleDetailPlan.secondary(state)
        if primary != nil || secondary != nil || !state.menu.isEmpty {
            HStack(spacing: 8) {
                if let primary {
                    ScheduleDetailButton(control: primary, fills: true, locked: locked, id: "schedule.detail.primary", send: send)
                }
                if let secondary {
                    ScheduleDetailButton(control: secondary, fills: primary == nil, locked: locked, id: "schedule.detail.secondary", send: send)
                }
                if !state.menu.isEmpty { menu }
            }
            .padding(12)
            .overlay(alignment: .top) { Rectangle().fill(palette.cardBorder).frame(height: 1) }
        }
    }

    private var menu: some View {
        Menu {
            ForEach(state.menu, id: \.self) { item in
                let control = ScheduleDetailPlan.menu(item, id: state.id)
                if item == .delete, state.menu.count > 1 { Divider() }
                Button(control.title, role: item == .delete ? .destructive : nil) {
                    if let action = control.action { send(action) }
                }
                .disabled(control.changes && locked)
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.cardInk)
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.composerBorder))
                .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("더 보기")
        .accessibilityIdentifier("schedule.detail.menu")
    }
}

/// 스크롤되는 가운데: 작은 창, 알림, 할 일, 설정, 최근 실행.
private struct ScheduleDetailBody: View {
    let state: ScheduleDetailState
    let now: Date
    let locked: Bool
    let text: ScheduleText
    let send: ScheduleSend
    @Environment(\.palette) private var palette
    @Local private var openRun: String?
    @Local private var notesDraft = ScheduleNotesDraft()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let pane = state.pane { paneView(pane) }
                    if state.condition == .paused, state.menu.contains(.resume) {
                        SchedulePausedPane(id: state.id, note: state.pauseNote, locked: locked, send: send)
                    }
                    if let alert = state.alert {
                        ScheduleDetailAlert(id: state.id, alert: alert, text: text, now: now, locked: locked, send: send)
                    }
                    if !state.ask.isEmpty { ask }
                    ScheduleDetailFacts(state: state, send: send)
                    if state.runsPhase != .idle || !state.runs.isEmpty { runs }
                }
                .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
            }
            .scrollIndicators(.never)
            .onChange(of: paneKind) { _, kind in
                if kind != nil { proxy.scrollTo("top", anchor: .top) }
            }
            .onChange(of: requestedRun, initial: true) { _, run in
                guard let run else { return }
                openRun = run
                proxy.scrollTo(run, anchor: .center)
            }
        }
    }

    // MARK: 작은 창

    /// 메모를 읽거나 저장할 때마다 위로 올라가지 않게 종류만 본다.
    private var paneKind: Int? {
        switch state.pane {
        case .runWith: 0
        case .at: 1
        case .notes: 2
        case .stop: 3
        case nil: nil
        }
    }

    @ViewBuilder private func paneView(_ pane: SchedulePane) -> some View {
        switch pane {
        case .runWith:
            ScheduleRunWithPane(id: state.id, locked: locked, send: send)
        case .at(let revive):
            ScheduleAtPane(id: state.id, revive: revive, now: now, locked: locked, text: text, send: send)
        case .notes(let notes):
            ScheduleNotesPane(state: notes, locked: locked, draft: $notesDraft, send: send)
        case .stop:
            ScheduleStopPane(id: state.id, locked: locked || state.primary != .stop, send: send)
        }
    }

    private var ask: some View {
        Text(state.ask)
            .font(.system(size: 14)).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.accent.opacity(0.17),
                        in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                                   bottomTrailingRadius: 4, topTrailingRadius: 14))
            .accessibilityLabel("할 일: " + state.ask)
            .accessibilityIdentifier("schedule.detail.ask")
    }

    // MARK: 최근 실행

    /// 점검에서 고른 실행. 기록을 다 읽은 뒤에야 옮겨 갈 자리가 있다.
    private var requestedRun: String? {
        state.openRun.flatMap { id in state.runs.contains { $0.id == id } ? id : nil }
    }

    private var runs: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("최근 실행").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.cardSubtle)
                .padding(.top, 4).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(state.runs) { run in
                if run.id != state.runs.first?.id { Rectangle().fill(palette.agentBubbleBorder).frame(height: 1) }
                ScheduleDetailRun(run: run, expanded: openRun == run.id, text: text, now: now) {
                    openRun = openRun == run.id ? nil : run.id
                } openTopic: {
                    send(.openTopic(state.id))
                } readAnswer: {
                    send(.readAnswer(runID: run.id))
                }
            }
            runsTail.padding(.top, state.runs.isEmpty ? 0 : 10)
        }
    }

    @ViewBuilder private var runsTail: some View {
        switch state.runsPhase {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("기록을 불러오고 있어요").foregroundStyle(palette.cardSubtle)
            }
        case .failed(let reason):
            HStack(spacing: 9) {
                Text(reason).foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("schedule.detail.runs.error")
                SchedulePill(title: "다시 읽기", id: "schedule.detail.runs.retry") { send(.retryRuns) }
            }
        case .idle, .ready:
            if state.runs.isEmpty {
                Text("아직 실행한 적이 없어요." + (state.next.map { " 첫 실행은 \(text.full($0))이에요." } ?? ""))
                    .foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
            } else if state.canLoadMoreRuns {
                ScheduleDetailLink(title: "최근 실행 더 보기", id: "schedule.detail.runs.more") { send(.loadMoreRuns) }
            }
        }
    }
}
