// Hermes 견본 하나와 그 한국어를 짝지은 것, 그리고 빈칸에 채운 값으로 예약(`ScheduleDraft`)을 만드는 일.
import Foundation
import HejoCore

struct ScheduleTemplateItem: Identifiable, Sendable {
    /// 빈칸 이름마다 고른 값(고르는 칸은 Hermes의 값 그대로).
    typealias Values = [String: String]

    let blueprint: ScheduleBlueprint
    /// 16종에 없거나 빈칸이 달라진 견본이면 `nil`. 원문 그대로 보인다.
    let korean: ScheduleTemplate?

    var id: String { blueprint.key }
    var title: String { korean?.title ?? blueprint.title }
    var summary: String { korean?.summary ?? blueprint.summary }
    var skills: [String] { blueprint.prefill?.skills ?? korean?.fallbackSkills ?? [] }

    /// 여기서 채우는 빈칸. 받을 곳은 따로 고르고, 원문 견본은 문장 틀을 받지 못해 채울 수 없다.
    var fields: [ScheduleBlueprint.Field] { blueprint.fields.filter { korean?.slots[$0.name] != nil } }

    /// 한국어 견본을 정해 둔 순서로 놓고 나머지를 뒤에 둔다. Hermes가 주지 않은 견본은 없다.
    static func list(_ blueprints: [ScheduleBlueprint]) -> [ScheduleTemplateItem] {
        let items = blueprints.map { blueprint in
            let names = Set(blueprint.fields.map(\.name))
            let korean = ScheduleTemplate.all.first { $0.key == blueprint.key && names.isSuperset(of: $0.slots.keys) }
            return ScheduleTemplateItem(blueprint: blueprint, korean: korean)
        }
        return ScheduleTemplate.all.compactMap { template in items.first { $0.korean?.key == template.key } }
            + items.filter { $0.korean == nil }
    }

    func matches(_ query: String) -> Bool {
        let words = { (text: String) in text.filter { !$0.isWhitespace }.lowercased() }
        let query = words(query)
        return query.isEmpty || words(title + summary + (korean?.category ?? blueprint.category)).contains(query)
    }

    // MARK: 빈칸

    func label(_ field: ScheduleBlueprint.Field) -> String { korean?.slots[field.name]?.label ?? field.label }
    func hint(_ field: ScheduleBlueprint.Field) -> String { korean?.slots[field.name]?.hint ?? "" }

    func value(_ field: ScheduleBlueprint.Field, _ values: Values) -> String { values[field.name] ?? initial(field) }

    private func initial(_ field: ScheduleBlueprint.Field) -> String {
        let slot = korean?.slots[field.name]
        switch field.type {
        case "time": return Self.minutes(field.defaultValue) == nil ? "09:00" : field.defaultValue
        case "text": return slot?.initial ?? ""
        default:
            if field.options.contains(field.defaultValue) { return field.defaultValue }
            return field.options.first { $0 == slot?.initial } ?? field.options.first ?? ""
        }
    }

    /// 고를 값의 한국어. 모르는 값은 받은 그대로다.
    func word(_ field: ScheduleBlueprint.Field, _ value: String) -> String {
        guard let slot = korean?.slots[field.name] else { return value }
        return slot.words[value] ?? value + (Int(value) == nil ? "" : slot.unit)
    }

    /// `HH:MM`을 자정부터 센 분으로.
    static func minutes(_ clock: String) -> Int? {
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: 예약 만들기

    /// 시각은 `zone`(이 Mac의 시간대)으로 적는다. 화면이 보여 준 때에 그대로 실행되게 한다.
    func draft(_ values: Values, profile: String, destination: ScheduleDraft.Destination, zone: TimeZone) -> ScheduleDraft {
        var draft = ScheduleDraft()
        draft.name = korean?.title ?? blueprint.prefill?.name ?? blueprint.title
        draft.ask = ask(values)
        draft.text = draft.ask
        draft.rule = rule(values, zone: zone)
        draft.ruleIsManual = true
        draft.profile = profile
        draft.destination = destination
        draft.skills = skills
        draft.remembers = korean?.remembers ?? false
        return draft
    }

    private func ask(_ values: Values) -> String {
        guard let korean else { return blueprint.prefill?.prompt ?? "" }
        return korean.ask { name in
            guard let field = fields.first(where: { $0.name == name }) else { return "" }
            let value = Self.trimmed(value(field, values))
            return value.isEmpty ? hint(field) : word(field, value)
        }
    }

    private func rule(_ values: Values, zone: TimeZone) -> ScheduleRuleDraft {
        guard let korean else {
            return blueprint.prefill.flatMap { ScheduleRule.draft(schedule: $0.schedule, timeZone: zone.identifier) } ?? ScheduleRuleDraft()
        }
        let raw = { (name: String) in fields.first { $0.name == name }.map { value($0, values) } ?? "" }
        var rule = ScheduleRuleDraft(kind: .daily, time: Self.minutes(raw("time")), timeZone: zone.identifier)
        switch korean.rhythm {
        case .daily: break
        case .weekdays: rule.kind = .weekdays
        case .day:
            rule.kind = .weekly
            rule.weekdays = Set(ScheduleTemplate.dayValues.indices.filter { ScheduleTemplate.dayValues[$0] == raw("day") })
        case .recurrence:
            switch raw("recurrence") {
            case "everyday": break
            case "weekdays": rule.kind = .weekdays
            case "weekends":
                rule.kind = .weekly
                rule.weekdays = [0, 6]
            default: rule.kind = nil
            }
        case .every(let unit, let slot):
            // 흐른 시간으로 세는 간격에는 시간대가 없다.
            return ScheduleRuleDraft(kind: .every, interval: Int(raw(slot)) ?? 0, unit: unit)
        case .workHours:
            rule.kind = .cron
            rule.cron = "0 \(raw("start_hour"))-\(raw("end_hour"))/\(raw("interval_hours")) * * 1-5"
        }
        return rule
    }

    /// 바로 예약할 수 없는 까닭.
    func problem(_ values: Values, draft: ScheduleDraft, now: Date) -> String? {
        if let blank = fields.first(where: { $0.type == "text" && Self.trimmed(value($0, values)).isEmpty }) {
            return "‘\(label(blank))’ 칸을 채워 주세요."
        }
        if draft.ask.isEmpty { return "할 일은 ‘자세히 고치기’에서 적어 주세요." }
        return ScheduleRule.problem(draft.rule, now: now).map { $0 + "." }
    }

    /// `매일 오전 8:00`
    func schedule(_ values: Values, rule: ScheduleRuleDraft, zone: TimeZone) -> String {
        guard case .workHours = korean?.rhythm else { return ScheduleRule.words(rule, local: zone) }
        let say = { (name: String) in fields.first { $0.name == name }.map { word($0, value($0, values)) } ?? "" }
        return "평일 \(say("start_hour"))부터 \(say("end_hour"))까지 \(say("interval_hours"))마다"
    }
}

/// 화면이 들고 있는 값: 견본마다 채운 빈칸, 맡길 직원, 결과 받을 곳.
struct ScheduleTemplateForm {
    /// 한글을 조합하는 중인 칸의 지금 글. 조합이 끝나기 전에 예약해도 보이는 글 그대로 간다.
    private struct Composing {
        let key: String
        let name: String
        let text: String
    }

    private var typed: [String: ScheduleTemplateItem.Values] = [:]
    private var composing: Composing?
    /// 고르지 않았으면 헤드.
    var profile: String?
    /// 고르지 않았으면 관제실. 고른 대화를 새 직원이 쓸 수 없어도 관제실로 돌아간다.
    var destination: ScheduleDraft.Destination?

    /// 칸에 확정된 값.
    func settled(_ key: String) -> ScheduleTemplateItem.Values { typed[key] ?? [:] }

    func values(_ key: String) -> ScheduleTemplateItem.Values {
        var values = settled(key)
        if let composing, composing.key == key { values[composing.name] = composing.text }
        return values
    }

    mutating func set(_ value: String, for name: String, in key: String) {
        typed[key, default: [:]][name] = value
        if composing?.key == key, composing?.name == name { composing = nil }
    }

    mutating func compose(_ text: String, for name: String, in key: String) {
        composing = Composing(key: key, name: name, text: text)
    }

    /// 다른 견본으로 옮기면 칸이 사라진다. 조합하던 글도 보이던 그대로 남긴다.
    mutating func settle() {
        if let composing { set(composing.text, for: composing.name, in: composing.key) }
    }

    func person(in staff: [ScheduleStaff], topics: [ScheduleTopicChoice]) -> ScheduleStaff? {
        if let chosen = staff.first(where: { $0.profile == profile }) { return chosen }
        let heads = topics.first(where: \.isHead)?.members ?? []
        return staff.first { heads.contains($0.profile) } ?? staff.first
    }

    /// 그 직원의 결과를 받을 수 있는 대화. 관제실은 누구의 결과든 받는다.
    static func topics(_ topics: [ScheduleTopicChoice], for profile: String) -> [ScheduleTopicChoice] {
        topics.filter { $0.isHead || $0.members.contains(profile) }
    }

    /// 지금 고른 대화. `nil`이면 저장만 한다.
    func topic(in topics: [ScheduleTopicChoice], for profile: String) -> ScheduleTopicChoice? {
        if destination == ScheduleDraft.Destination.none { return nil }
        let allowed = Self.topics(topics, for: profile)
        return allowed.first { destination == .topic($0.id) } ?? allowed.first(where: \.isHead)
    }
}
