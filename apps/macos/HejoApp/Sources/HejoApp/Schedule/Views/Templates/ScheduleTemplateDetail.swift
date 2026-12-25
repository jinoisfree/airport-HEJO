// 견본의 오른쪽 카드: 탑승권 머리, 빈칸, 맡길 직원, 결과 받을 곳, 직원에게 전할 문장, 아래쪽 단추.
import HejoCore
import SwiftUI

struct ScheduleTemplateDetail: View {
    let state: ScheduleTemplatesState
    let item: ScheduleTemplateItem
    let staff: [ScheduleStaff]
    let now: Date
    let canChange: Bool
    let text: ScheduleText
    @Binding var form: ScheduleTemplateForm
    let send: ScheduleSend
    @Environment(\.palette) private var palette

    private static let library = SkillTextLibrary.bundled()

    private var zone: TimeZone { text.calendar.timeZone }

    var body: some View {
        let person = form.person(in: staff, topics: state.topics)
        let topic = form.topic(in: state.topics, for: person?.profile ?? "")
        let values = form.values(item.id)
        let draft = item.draft(values, profile: person?.profile ?? "", destination: topic.map { .topic($0.id) } ?? .none, zone: zone)
        VStack(spacing: 0) {
            pass(person, first: ScheduleOccurrences.next(draft.rule, after: now, count: 1, zone: zone)?.first)
                .padding(.horizontal, 12).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if item.korean == nil {
                        Text(item.summary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(item.fields) { field in section(item.label(field)) { blank(field, item.value(field, values)) } }
                    section("맡길 직원") { people(person) }
                    section("결과 받을 곳") { places(topic, for: person?.profile ?? "") }
                    section("직원에게 이렇게 전해요") { message(draft, values) }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(palette.cardBorder).frame(height: 1)
            footer(draft, problem: item.problem(values, draft: draft, now: now))
        }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.cardSubtle).accessibilityAddTraits(.isHeader)
            content()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: 탑승권

    private func pass(_ person: ScheduleStaff?, first: Date?) -> some View {
        SchedulePass(
            caption: "견본", title: item.title, staff: person?.name ?? "", id: "schedule.template.pass",
            stub: .init(label: first == nil ? nil : "첫 실행", word: first.map(text.clock) ?? "–",
                        spoken: first.map { "첫 실행 " + text.full($0) } ?? "첫 실행을 아직 알 수 없어요", id: "schedule.template.first"))
    }

    // MARK: 빈칸

    @ViewBuilder private func blank(_ field: ScheduleBlueprint.Field, _ value: String) -> some View {
        let id = "schedule.template.field.\(field.name)"
        switch field.type {
        case "time":
            DatePicker(item.label(field), selection: time(field, value), displayedComponents: .hourAndMinute)
                .labelsHidden().datePickerStyle(.stepperField).fixedSize()
                .environment(\.calendar, text.calendar).environment(\.timeZone, zone)
                .environment(\.locale, Locale(identifier: "ko_KR"))
                .accessibilityLabel(item.label(field))
                .accessibilityIdentifier(id)
        case "text":
            SkillInputField(
                kind: .singleLine, label: item.label(field),
                text: Binding(get: { item.value(field, form.settled(item.id)) }, set: { form.set($0, for: field.name, in: item.id) }),
                showsLabel: false, placeholder: item.hint(field), accessibilityID: id,
                onLiveText: { form.compose($0, for: field.name, in: item.id) })
        default:
            ArtifactPickFlow {
                ForEach(field.options, id: \.self) { option in
                    ScheduleChoice(item.word(field, option), selected: option == value, id: "\(id).\(option)") {
                        form.set(option, for: field.name, in: item.id)
                    }
                }
            }
        }
    }

    /// 시각만 쓰므로 날짜는 여름 시간이 없는 날로 정해 둔다.
    private func time(_ field: ScheduleBlueprint.Field, _ value: String) -> Binding<Date> {
        let calendar = text.calendar
        return Binding(
            get: {
                let minutes = ScheduleTemplateItem.minutes(value) ?? 0
                return calendar.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: minutes / 60, minute: minutes % 60)) ?? now
            },
            set: { date in
                let part = calendar.dateComponents([.hour, .minute], from: date)
                form.set(ScheduleTemplateItem.clock((part.hour ?? 0) * 60 + (part.minute ?? 0)), for: field.name, in: item.id)
            })
    }

    // MARK: 직원과 받을 곳

    private func people(_ person: ScheduleStaff?) -> some View {
        ArtifactPickFlow {
            ForEach(staff) { one in
                ScheduleChoice(selected: one == person, id: "schedule.template.staff.\(one.profile)") {
                    form.profile = one.profile
                } label: {
                    HStack(spacing: 6) {
                        AvatarView(profile: one.profile, name: one.name, size: 18).accessibilityHidden(true)
                        Text(one.name).lineLimit(1)
                    }
                }
                .accessibilityLabel(one.name)
            }
        }
    }

    private func places(_ topic: ScheduleTopicChoice?, for profile: String) -> some View {
        Menu {
            ForEach(ScheduleTemplateForm.topics(state.topics, for: profile)) { one in
                Button { form.destination = .topic(one.id) } label: { place(title(one), selected: one == topic) }
            }
            Divider()
            Button { form.destination = ScheduleDraft.Destination.none } label: { place(title(nil), selected: topic == nil) }
        } label: {
            HStack(spacing: 8) {
                Text(title(topic)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.cardSubtle)
            }
            .foregroundStyle(palette.cardInk)
            .padding(.horizontal, 11).frame(height: 32)
            .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.composerBorder))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("결과 받을 곳")
        .accessibilityValue(title(topic))
        .accessibilityIdentifier("schedule.template.place")
    }

    private func title(_ topic: ScheduleTopicChoice?) -> String {
        guard let topic else { return "저장만 하기" }
        return topic.isHead ? "관제실, \(topic.title)" : "\(topic.flightCode) \(topic.title), \(topic.projectName)"
    }

    @ViewBuilder private func place(_ title: String, selected: Bool) -> some View {
        if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    // MARK: 전할 말과 단추

    @ViewBuilder private func message(_ draft: ScheduleDraft, _ values: ScheduleTemplateItem.Values) -> some View {
        if !draft.ask.isEmpty {
            Text(draft.ask).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.accent.opacity(0.17), in: UnevenRoundedRectangle(
                    topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14))
                .accessibilityIdentifier("schedule.template.ask")
        }
        let skills = draft.skills.map { Self.library.bundledSkill($0)?.title ?? $0 }
        Text([item.schedule(values, rule: draft.rule, zone: zone), skills.isEmpty ? "" : "스킬 " + skills.joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: ", "))
            .foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("schedule.template.when")
        if item.korean == nil {
            Text("Hermes가 준 원문이에요. 바꾸려면 ‘자세히 고치기’를 눌러 주세요.")
                .foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footer(_ draft: ScheduleDraft, problem: String?) -> some View {
        let ready = problem == nil && canChange && !state.saving
        return VStack(alignment: .leading, spacing: 8) {
            if let error = state.error {
                Text(error).foregroundStyle(palette.skillRed).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("schedule.template.error")
            }
            if let problem {
                Text(problem).foregroundStyle(palette.cardSubtle).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("schedule.template.problem")
            }
            HStack(spacing: 8) {
                button(state.saving ? "예약하는 중" : "예약하기", ink: ready ? TerminalPalette.amberInk : palette.cardSubtle,
                       fill: ready ? Color(hex: 0xF2B01E) : palette.composerHover, id: "schedule.template.create", wide: true) {
                    send(.createFromTemplate(draft))
                }
                .disabled(!ready)
                button("자세히 고치기", ink: palette.cardInk, fill: .clear, id: "schedule.template.edit") { send(.newFromDraft(draft)) }
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.composerBorder))
                    .disabled(!canChange || state.saving)
                    .opacity(canChange && !state.saving ? 1 : 0.45)
            }
        }
        .padding(12)
    }

    private func button(_ title: String, ink: Color, fill: Color, id: String, wide: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: wide ? 14 : 13, weight: wide ? .bold : .semibold)).lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, 14).frame(maxWidth: wide ? .infinity : nil).frame(height: 38)
                .background(fill, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.hejo)
        .accessibilityIdentifier(id)
    }
}
