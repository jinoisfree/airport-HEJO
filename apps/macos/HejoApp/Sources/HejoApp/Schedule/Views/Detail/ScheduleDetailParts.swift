// 상세의 작은 부품: 아래쪽 단추, 밑줄 단추, 알림, 설정 줄, 실행 기록 한 줄.
import SwiftUI

/// 아래쪽 단추. 누를 수 없으면 색을 뺀다.
struct ScheduleDetailButton: View {
    let control: ScheduleDetailPlan.Control
    var fills = false
    let locked: Bool
    let id: String
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        let enabled = control.action != nil && !(control.changes && locked)
        let shape = RoundedRectangle(cornerRadius: 11)
        Button {
            if let action = control.action { send(action) }
        } label: {
            HStack(spacing: 7) {
                if control.action == nil { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Text(control.title).font(.system(size: fills ? 14 : 13, weight: fills ? .bold : .semibold)).lineLimit(1)
            }
            .foregroundStyle(!enabled ? palette.cardSubtle : control.prominent ? TerminalPalette.amberInk : palette.cardInk)
            .padding(.horizontal, 14)
            .frame(maxWidth: fills ? .infinity : nil).frame(height: 38)
            .background(!control.prominent && !fills ? .clear : enabled && control.prominent ? Color(hex: 0xF2B01E) : palette.composerHover, in: shape)
            .overlay(shape.strokeBorder(fills ? .clear : palette.composerBorder))
            .contentShape(shape)
        }
        .buttonStyle(.hejo)
        .fixedSize(horizontal: !fills, vertical: false)
        .disabled(!enabled)
        .accessibilityLabel(control.title)
        .accessibilityIdentifier(id)
    }
}

/// 밑줄 친 글자 단추.
struct ScheduleDetailLink: View {
    let title: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).underline().multilineTextAlignment(.leading)
        }
        .buttonStyle(.hejo)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

/// 확인이 필요한 실행 하나.
struct ScheduleDetailAlert: View {
    let id: ScheduleID
    let alert: ScheduleDetailState.Alert
    let text: ScheduleText
    let now: Date
    let locked: Bool
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        let bad = alert.mark == .failed || alert.mark == .undelivered
        VStack(alignment: .leading, spacing: 2) {
            Text(ScheduleDetailPlan.alertTitle(alert, text: text, now: now))
                .fontWeight(.semibold).foregroundStyle(bad ? palette.skillRed : palette.ticketNumber)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("schedule.detail.alert")
            if !alert.detail.isEmpty { Text(alert.detail).lineSpacing(2) }
            if alert.canSkip {
                SchedulePill(title: "이번은 넘어가기", id: "schedule.detail.skip") { send(.skip(id)) }
                    .disabled(locked).padding(.top, 8)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 13).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(bad ? palette.skillRed : palette.accent))
    }
}

/// 언제, 결과를 받을 곳, 기본값과 다른 설정.
struct ScheduleDetailFacts: View {
    let state: ScheduleDetailState
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 9) {
            row("언제") {
                Text(state.when).accessibilityIdentifier("schedule.detail.when")
                if let days = state.weekdays { dots(days) }
            }
            if !state.places.isEmpty {
                row("결과") { ForEach(state.places) { place($0) } }
            }
            ForEach(state.facts) { fact in
                row(fact.label) { Text(fact.value) }
            }
        }
    }

    private func row(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        GridRow {
            Text(label).foregroundStyle(palette.cardSubtle).frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) { value() }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 요일 점. 같은 말이 `언제`에 있어 VoiceOver는 읽지 않는다.
    private func dots(_ days: Set<Int>) -> some View {
        HStack(spacing: 4) {
            ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                let on = days.contains(day)
                Text(ScheduleText.dayNames[day])
                    .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? TerminalPalette.amberInk : palette.cardSubtle)
                    .frame(width: 24, height: 24)
                    .background(on ? Color(hex: 0xF2B01E) : .clear, in: Circle())
                    .overlay(Circle().strokeBorder(on ? .clear : palette.composerBorder))
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func place(_ place: SchedulePlace) -> some View {
        switch place.kind {
        case .topic:
            ScheduleDetailLink(title: place.title, id: "schedule.detail.place.\(place.id)") { send(.openTopic(state.id)) }
        case .artifact:
            ScheduleDetailLink(title: place.title, id: "schedule.detail.place.\(place.id)") { send(.openArtifact(state.id)) }
        case .lost:
            Text(place.title).foregroundStyle(palette.ticketNumber)
        case .local, .messenger:
            Text(place.title)
        }
        if let warning = place.warning { Text(warning).foregroundStyle(palette.ticketNumber) }
    }
}

/// 실행 기록 한 줄. 답이나 까닭이 있으면 누를 때 펼친다.
struct ScheduleDetailRun: View {
    let run: ScheduleRunRow
    let expanded: Bool
    let text: ScheduleText
    let now: Date
    let toggle: () -> Void
    let openTopic: () -> Void
    let readAnswer: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let note = run.text ?? ""
        let opens = !note.isEmpty || run.opensTopic || run.answer != nil
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 9) {
                    Text("\(text.relativeDay(run.at, now: now)) \(Text(text.clock(run.at)).font(.mono(13)))")
                        .lineLimit(1).frame(width: 112, alignment: .leading)
                    ScheduleMarkLabel(mark: run.mark)
                    Spacer(minLength: 0)
                    if let duration = run.duration {
                        Text(ScheduleText.duration(duration)).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.cardSubtle)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .opacity(opens ? 1 : 0)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.hejo(.row))
            .disabled(!opens)
            .accessibilityLabel(spoken)
            .accessibilityValue(!opens ? "" : expanded ? "펼쳐짐" : "접힘")
            .accessibilityIdentifier("schedule.detail.run.\(run.id)")

            if expanded, opens {
                VStack(alignment: .leading, spacing: 6) {
                    if !note.isEmpty { Text(note).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
                    if let answer = run.answer { answerView(answer) }
                    if run.opensTopic {
                        ScheduleDetailLink(title: "대화에서 보기", id: "schedule.detail.run.topic", action: openTopic)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .skillDetailBox(radius: 10)
                .padding(.bottom, 10)
            }
        }
        .onChange(of: expanded && run.answer == .unread, initial: true) { if $1 { readAnswer() } }
    }

    @ViewBuilder private func answerView(_ answer: ScheduleRunRow.Answer) -> some View {
        switch answer {
        case .unread, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("답을 읽고 있어요").foregroundStyle(palette.cardSubtle)
            }
        case .text(let text):
            Text(text).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("schedule.detail.run.answer")
        case .empty:
            Text("남긴 답이 없어요").foregroundStyle(palette.cardSubtle)
        case .failed(let reason):
            Text(reason).foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true)
            SchedulePill(title: "다시 읽기", id: "schedule.detail.run.answer.retry", action: readAnswer)
        }
    }

    private var spoken: String {
        ["\(text.relativeDay(run.at, now: now)) \(text.koreanClock(run.at))", run.mark.label, run.duration.map(ScheduleText.duration)]
            .compactMap(\.self).joined(separator: ", ")
    }
}
