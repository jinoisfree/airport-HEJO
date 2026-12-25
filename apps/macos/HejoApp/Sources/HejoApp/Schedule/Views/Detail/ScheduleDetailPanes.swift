// 상세 안의 작은 창: 이번만 덧붙여 실행, 다음 실행 시각 정하기, 실행 멈추기, 멈춘 이유. 메모장은 `ScheduleNotesPane`에 있다.
// 쓰는 글은 창이 들고 있고, 창을 닫는 것은 모델이 한다. 요청이 실패하면 창과 글이 그대로 남는다.
import SwiftUI

/// 작은 창의 틀.
struct ScheduleDetailBox<Content: View>: View {
    let title: String
    var note: String?
    let id: String
    @ViewBuilder let content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note).foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(.horizontal, 13).padding(.vertical, 12)
        .skillDetailBox(radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

struct ScheduleRunWithPane: View {
    let id: ScheduleID
    let locked: Bool
    let send: ScheduleSend
    @Local private var words = ""

    private var trimmed: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScheduleDetailBox(title: "이번만 덧붙여 실행", note: "이번 한 번에만 전하고 예약은 바꾸지 않아요. 1분 안에 시작해요.",
                          id: "schedule.pane.runWith") {
            SkillInputField(kind: .singleLine, label: "덧붙일 말", text: $words, showsLabel: false, placeholder: "예: 오늘은 영어로 써 줘",
                            accessibilityID: "schedule.pane.runWith.words", autofocus: true, onSubmit: submit, onCancel: { send(.closePane) })
            HStack(spacing: 6) {
                SchedulePill(title: "실행", id: "schedule.pane.runWith.go", action: submit).disabled(locked || trimmed.isEmpty)
                SchedulePill(title: "닫기", id: "schedule.pane.close") { send(.closePane) }
            }
        }
    }

    private func submit() {
        if !locked, !trimmed.isEmpty { send(.runWith(id, trimmed)) }
    }
}

struct ScheduleAtPane: View {
    let id: ScheduleID
    let revive: Bool
    let now: Date
    let locked: Bool
    let text: ScheduleText
    let send: ScheduleSend
    /// 고를 수 있는 가장 이른 시각. 창을 연 때로 두고, 그 뒤에 지난 시각은 `isPast`가 막는다.
    @Local private var earliest: Date
    @Local private var date: Date
    @Environment(\.palette) private var palette

    init(id: ScheduleID, revive: Bool, now: Date, locked: Bool, text: ScheduleText, send: @escaping ScheduleSend) {
        self.id = id
        self.revive = revive
        self.now = now
        self.locked = locked
        self.text = text
        self.send = send
        let calendar = text.calendar
        _earliest = Local(wrappedValue: calendar.dateInterval(of: .minute, for: now)?.end ?? now)
        // 바로 지나가지 않게 5분은 남은 정각.
        _date = Local(wrappedValue: calendar.dateInterval(of: .hour, for: now.addingTimeInterval(300))?.end ?? now)
    }

    private var isPast: Bool { date <= now }

    var body: some View {
        ScheduleDetailBox(title: revive ? "다시 실행할 시각 정하기" : "다음 실행 시각 정하기",
                          note: revive ? "끝난 예약을 되살려 그때 한 번 실행해요." : "그때 한 번 더 실행해요. 원래 일정은 그대로예요.",
                          id: "schedule.pane.at") {
            DatePicker("날짜와 시각", selection: $date, in: earliest..., displayedComponents: [.date, .hourAndMinute])
                .labelsHidden().datePickerStyle(.stepperField)
                .environment(\.calendar, text.calendar).environment(\.timeZone, text.calendar.timeZone)
                .environment(\.locale, Locale(identifier: "ko_KR"))
                .accessibilityLabel("날짜와 시각")
                .accessibilityIdentifier("schedule.pane.at.date")
            if isPast {
                Text("지금보다 뒤의 시각을 골라 주세요.").foregroundStyle(palette.skillRed)
            }
            HStack(spacing: 6) {
                SchedulePill(title: "정하기", id: "schedule.pane.at.go") { send(.runAt(id, date)) }.disabled(locked || isPast)
                SchedulePill(title: "닫기", id: "schedule.pane.close") { send(.closePane) }
            }
        }
        .onExitCommand { send(.closePane) }
    }
}

struct ScheduleStopPane: View {
    let id: ScheduleID
    let locked: Bool
    let send: ScheduleSend
    @Local private var reason = ""

    var body: some View {
        ScheduleDetailBox(title: "실행 멈추기", note: "지금 하는 실행만 멈춰요. 다음 예약은 그대로예요.", id: "schedule.pane.stop") {
            ScheduleReasonField(label: "멈추는 이유", placeholder: "멈추는 이유(비워도 돼요)", text: $reason, id: "schedule.pane.stop.reason",
                                autofocus: true, onSubmit: submit, onCancel: { send(.closePane) })
            HStack(spacing: 6) {
                SchedulePill(title: "멈추기", destructive: true, id: "schedule.pane.stop.go", action: submit).disabled(!canSubmit)
                SchedulePill(title: "닫기", id: "schedule.pane.close") { send(.closePane) }
            }
        }
    }

    private var canSubmit: Bool { !locked && ScheduleReasonField.fits(reason) }

    private func submit() {
        if canSubmit { send(.stop(id, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))) }
    }
}

/// 멈춘 예약: 이유를 적고 다시 켠다.
struct SchedulePausedPane: View {
    let id: ScheduleID
    let note: String
    let locked: Bool
    let send: ScheduleSend
    /// 아직 저장되지 않은 글.
    @Local private var draft: String?

    private var trimmed: String { (draft ?? note).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !locked && trimmed != note && ScheduleReasonField.fits(trimmed) }

    var body: some View {
        ScheduleDetailBox(title: "멈춘 예약이에요", id: "schedule.pane.paused") {
            ScheduleReasonField(label: "멈춘 이유", placeholder: "멈춘 이유를 적어 둘 수 있어요",
                                text: Binding(get: { draft ?? note }, set: { draft = $0 }), id: "schedule.pane.paused.note", onSubmit: save)
            HStack(spacing: 6) {
                if trimmed != note {
                    SchedulePill(title: "이유 적어 두기", id: "schedule.pane.paused.save", action: save).disabled(!canSave)
                }
                SchedulePill(title: "다시 켜기", id: "schedule.pane.paused.resume") { send(.setOn(id, true)) }.disabled(locked)
            }
        }
        .onChange(of: note) { if trimmed == note { draft = nil } }
    }

    private func save() {
        if canSave { send(.setPauseNote(id, trimmed)) }
    }
}

/// 이유 한 줄. Hermes가 받는 길이를 넘으면 넘은 수를 보인다.
private struct ScheduleReasonField: View {
    static let limit = 200
    static func fits(_ text: String) -> Bool { SkillInputField.overflow(text, limit: limit) == 0 }

    let label: String
    let placeholder: String
    @Binding var text: String
    let id: String
    var autofocus = false
    let onSubmit: () -> Void
    var onCancel: () -> Void = {}

    var body: some View {
        SkillInputField(kind: .singleLine, label: label, text: $text, showsLabel: false, placeholder: placeholder, limit: Self.limit,
                        accessibilityID: id, autofocus: autofocus, onSubmit: onSubmit, onCancel: onCancel)
    }
}
