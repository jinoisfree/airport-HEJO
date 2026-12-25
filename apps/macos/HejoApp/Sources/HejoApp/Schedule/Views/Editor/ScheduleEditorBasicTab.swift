// `기본` 칸: 할 일, 언제, 맡길 직원, 결과 받을 대화, 이름.
import SwiftUI

struct ScheduleEditorBasicTab: View {
    @Binding var desk: ScheduleEditorDesk
    let state: ScheduleEditorState
    let staff: [ScheduleStaff]
    let now: Date
    let text: ScheduleText
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScheduleEditorField(
                label: "할 일", text: Binding(get: { desk.draft.text }, set: { desk.write($0, now: now) }), kind: .multiLine(minHeight: 74),
                placeholder: "언제 무엇을 할지 말하듯 적어 주세요. 예: 평일 아침 9시에 오늘 일정을 정리해 줘", id: "schedule.editor.text",
                autofocus: true)
            if let hint = desk.hint {
                Text(hint.text).font(.system(size: 12.5)).foregroundStyle(hint.matched ? palette.ok : palette.cardSubtle)
                    .accessibilityIdentifier("schedule.editor.hint")
            }
            if desk.isNew, desk.draft.text.isEmpty { examples }
        }
        ScheduleEditorRow(label: "언제", note: ruleNote) { ScheduleEditorRulePicker(desk: $desk, now: now) }
        ScheduleEditorRow(label: "맡길 직원", note: desk.movesStaff ? moveNote : nil) {
            ForEach(staff) { person in
                ScheduleChoice(selected: person.profile == desk.draft.profile, id: "schedule.editor.staff.\(person.profile)") {
                    guard person.profile != desk.draft.profile else { return }
                    desk.choose(staff: person.profile, topics: state.topics, projects: state.projects)
                    send(.loadChoices(profile: person.profile))
                } label: {
                    HStack(spacing: 6) {
                        AvatarView(profile: person.profile, name: person.name, size: 18).accessibilityHidden(true)
                        Text(person.name).lineLimit(1)
                    }
                }
                .accessibilityLabel(person.name)
            }
        }
        ScheduleEditorRow(label: "결과 받을 대화") { ScheduleEditorTopicMenu(desk: $desk, state: state) }
        ScheduleEditorRow(label: "이름") {
            ScheduleEditorField(label: "이름", text: $desk.draft.name, placeholder: "비우면 할 일을 보고 붙여요", width: 300,
                                id: "schedule.editor.name")
        }
    }

    private var examples: some View {
        ArtifactPickFlow {
            ForEach(Array(ScheduleEmptyView.examples.enumerated()), id: \.offset) { index, example in
                SchedulePill(title: example.title, id: "schedule.editor.example.\(index)") { desk.write(example.text, now: now) }
                    .help(example.text)
            }
            // 쓰던 것이 있으면 버릴지 묻는 창과 겹친다.
            if !desk.isDirty {
                SchedulePill(title: "헤드와 이야기하며 만들기", id: "schedule.editor.talk") {
                    send(.closeEditor)
                    send(.talkToHead)
                }
            }
        }
    }

    private var ruleNote: String? {
        switch desk.draft.rule.kind {
        case .every where desk.draft.rule.unit == .days:
            "매월 1일부터 세요. 3일마다면 1일, 4일, 7일에 실행하고, 달이 바뀌면 다시 1일부터 세요."
        case .monthly where desk.draft.rule.dayOfMonth > 28: "\(desk.draft.rule.dayOfMonth)일이 없는 달에는 실행하지 않아요."
        case .cron: "분 시 일 월 요일. 예: 0 7,19 * * * 는 매일 7시와 19시"
        default: nil
        }
    }

    private var moveNote: String {
        "지난 기록과 메모장은 옮겨지지 않아요."
            + (desk.draft.script.isEmpty && !usesMonitorScript ? "" : " 스크립트는 새 직원의 scripts 폴더에도 있어야 해요.")
    }

    private var usesMonitorScript: Bool { if case .script = desk.draft.monitor { true } else { false } }
}

/// 반복 고르기와 그에 딸린 칸.
private struct ScheduleEditorRulePicker: View {
    @Binding var desk: ScheduleEditorDesk
    let now: Date

    private var rule: ScheduleRuleDraft { desk.draft.rule }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtifactPickFlow {
                ForEach(ScheduleRuleDraft.Kind.allCases, id: \.self) { kind in
                    ScheduleChoice(ScheduleWords.kind(kind), selected: rule.kind == kind, id: "schedule.editor.kind.\(kind.rawValue)") {
                        desk.choose(kind, now: now)
                    }
                }
            }
            if rule.kind != nil { ArtifactPickFlow { detail } }
        }
    }

    @ViewBuilder private var detail: some View {
        switch rule.kind {
        case nil: EmptyView()
        case .once:
            picker("날짜", .date, id: "schedule.editor.date", Binding(get: { Self.date(rule.date) ?? today }, set: { date in
                desk.choose { $0.date = Self.utc.dateComponents([.year, .month, .day], from: date) }
            }))
            time
        case .daily, .weekdays: time
        case .weekly:
            ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                ScheduleChoice(ScheduleText.dayNames[day], selected: rule.weekdays.contains(day), id: "schedule.editor.day.\(day)") {
                    desk.choose { $0.weekdays.formSymmetricDifference([day]) }
                }
                .accessibilityLabel("\(ScheduleText.dayNames[day])요일")
            }
            time
        case .monthly:
            number(1...31, "일", label: "날짜", value: rule.dayOfMonth, id: "schedule.editor.month") { day in desk.choose { $0.dayOfMonth = day } }
            time
        case .every: every
        case .cron:
            ScheduleEditorField(label: "cron식", text: Binding(get: { rule.cron }, set: { cron in desk.choose { $0.cron = cron } }), width: 190,
                                id: "schedule.editor.cron")
        }
    }

    @ViewBuilder private var every: some View {
        ScheduleEditorNumber(label: "간격", value: Binding(get: { rule.interval }, set: { count in desk.choose { $0.interval = count ?? 0 } }),
                             blank: 0, id: "schedule.editor.interval")
        ForEach(ScheduleRuleDraft.Unit.allCases, id: \.self) { unit in
            ScheduleChoice(ScheduleWords.unit(unit), selected: rule.unit == unit, id: "schedule.editor.unit.\(unit.rawValue)") {
                desk.choose {
                    $0.unit = unit
                    if unit == .days { $0.time = $0.time ?? 9 * 60 }
                }
            }
        }
        if rule.unit == .days {
            time
        } else {
            ScheduleChoice("시간대 정하기", selected: rule.window != nil, id: "schedule.editor.window") {
                desk.choose { $0.window = $0.window == nil ? .init(from: 9, to: 21) : nil }
            }
            if let window = rule.window {
                number(0...23, "시부터", label: "시작 시각", value: window.from, id: "schedule.editor.window.from") { hour in
                    desk.choose { $0.window = .init(from: hour, to: max(hour, window.to)) }
                }
                number(window.from...23, "시까지", label: "끝 시각", value: window.to, id: "schedule.editor.window.to") { hour in
                    desk.choose { $0.window?.to = hour }
                }
            }
        }
    }

    private func number(_ range: ClosedRange<Int>, _ unit: String, label: String, value: Int, id: String,
                        set: @escaping (Int) -> Void) -> some View {
        ScheduleEditorMenu(label: label, value: "\(value)\(unit)", id: id) {
            ForEach(Array(range), id: \.self) { item in
                ScheduleEditorItem("\(item)\(unit)", selected: item == value) { set(item) }
            }
        }
    }

    // MARK: 날짜와 시각

    /// 문장에 시각이 없었으면 정하기 전까지 짐작한 시각을 보이지 않는다.
    @ViewBuilder private var time: some View {
        if let minutes = rule.time {
            picker("시각", .hourAndMinute, id: "schedule.editor.time", Binding(get: { Date(timeIntervalSince1970: Double(minutes * 60)) }, set: { date in
                let part = Self.utc.dateComponents([.hour, .minute], from: date)
                desk.choose { $0.time = (part.hour ?? 0) * 60 + (part.minute ?? 0) }
            }))
        } else {
            ScheduleChoice("시각 정하기", selected: false, id: "schedule.editor.time.set") { desk.choose { $0.time = 9 * 60 } }
        }
    }

    private func picker(_ label: String, _ parts: DatePickerComponents, id: String, _ date: Binding<Date>) -> some View {
        DatePicker(label, selection: date, displayedComponents: parts)
            .labelsHidden().datePickerStyle(.stepperField).fixedSize()
            // 벽시계 값을 그대로 고른다. 시간대와 여름 시간은 `ScheduleRule`이 셈한다.
            .environment(\.calendar, Self.utc).environment(\.timeZone, Self.utc.timeZone)
            .environment(\.locale, Locale(identifier: "ko_KR"))
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func date(_ parts: DateComponents?) -> Date? {
        parts.flatMap { ScheduleWallClock.day($0.year ?? 0, $0.month ?? 0, $0.day ?? 0) }.map { Date(timeIntervalSince1970: Double($0) * 86_400) }
    }

    private var today: Date {
        Date(timeIntervalSince1970: Double(ScheduleEditorDesk.today(in: ScheduleRule.zone(of: rule, fallback: desk.zone) ?? desk.zone, now: now)) * 86_400)
    }
}

/// 결과를 받을 HEJO 대화. `기본`과 `결과 보내기`가 함께 쓴다.
struct ScheduleEditorTopicMenu: View {
    @Binding var desk: ScheduleEditorDesk
    let state: ScheduleEditorState

    var body: some View {
        if desk.draft.scriptOnly {
            ScheduleEditorNote("AI 없이 스크립트만 실행하면 대화 기록이 없어 HEJO 대화로 받을 수 없어요.").padding(.top, 6)
        } else {
            let destination = desk.draft.destination, profile = desk.draft.profile
            let topics = state.topics.filter { ScheduleEditorDesk.canUse($0, profile) }
            let projects = state.projects.filter { $0.members.contains(profile) }
            ScheduleEditorMenu(label: "결과 받을 대화", value: value, id: "schedule.editor.topic") {
                ForEach(topics) { topic in
                    ScheduleEditorItem(ScheduleWords.topic(topic), selected: destination == .topic(topic.id)) {
                        desk.draft.destination = .topic(topic.id)
                    }
                }
                if !projects.isEmpty {
                    Menu("새 대화 만들기") {
                        ForEach(projects) { project in
                            ScheduleEditorItem(project.name, selected: destination == .newTopic(projectID: project.id)) {
                                desk.draft.destination = .newTopic(projectID: project.id)
                            }
                        }
                    }
                }
                Divider()
                ScheduleEditorItem("HEJO 대화로 받지 않기", selected: destination == .none) { desk.draft.destination = .none }
            }
        }
    }

    private var value: String {
        switch desk.draft.destination {
        case .none: "HEJO 대화로 받지 않기"
        case .topic(let id): state.topics.first { $0.id == id }.map(ScheduleWords.topic) ?? "지금 연결된 대화"
        case .newTopic(let id): "새 대화 만들기" + (state.projects.first { $0.id == id }.map { " (\($0.name))" } ?? "")
        }
    }
}
