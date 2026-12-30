// 다섯 칸 창의 값과 Hermes 칸 사이의 변환(핸드오프 4.2절 표). 통신하지 않는다.
import Foundation
import HejoCore

enum ScheduleFields {
    // MARK: 저장된 예약 → 창

    static func draft(of job: ScheduleJob, link: ScheduleLink?) -> ScheduleDraft {
        var draft = ScheduleDraft()
        draft.text = job.prompt
        draft.ask = job.prompt
        draft.rule = ScheduleRule.draft(of: job)
        // 할 일에 적힌 시각을 일정으로 읽어 저장된 일정을 덮지 않게 한다.
        draft.ruleIsManual = true
        draft.profile = job.profile
        draft.name = job.name
        if let topic = link?.topicID, link?.destination == .topic { draft.destination = .topic(topic) }
        draft.choiceOnly = link?.choiceOnly == true
        draft.deliver = targets(job.deliver)
        draft.failure = switch job.failureDeliver ?? "" {
        case "": .same
        case "local": .silent
        case let place: .to(place)
        }
        draft.wrap = job.wrapResponse
        draft.attach = job.attachToSession
        draft.skills = job.skills
        draft.remembers = job.contextFrom.contains("self")
        draft.references = job.contextFrom.filter { $0 != "self" }
        if let url = job.monitorURL, !url.isEmpty {
            draft.monitor = .url(url)
        } else if let script = job.monitorScript, !script.isEmpty {
            draft.monitor = .script(script)
        }
        draft.script = job.script ?? ""
        draft.scriptOnly = job.noAgent
        draft.interpreter = job.interpreter ?? ""
        draft.workdir = job.workdir ?? ""
        draft.provider = job.provider ?? ""
        if let model = job.model, !model.isEmpty { draft.model = .named(model) }
        draft.baseURL = job.baseURL ?? ""
        draft.effort = job.reasoningEffort.flatMap(ScheduleDraft.Effort.init(rawValue:))
        draft.tools = job.enabledToolsets.map { .only($0) } ?? .inherit
        draft.catchUp = job.catchUp
        draft.graceMinutes = job.graceMinutes
        draft.repeatTimes = job.timing.kind == .once ? nil : job.repeatTimes
        return draft
    }

    /// `저장만`을 뺀 받을 곳.
    static func targets(_ deliver: String) -> [String] {
        deliver.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "local" }
    }

    /// 이름을 비웠으면 할 일, 스크립트, 스킬에서 짓는다.
    static func name(_ draft: ScheduleDraft) -> String {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let source = [draft.ask, draft.script, draft.skills.first ?? ""].first { !$0.allSatisfy(\.isWhitespace) }
        return ScheduleSentence.title(source ?? "")
    }

    // MARK: 창 → Hermes 칸

    /// 창의 값이 뜻하는 모든 칸. 비우는 칸은 `.null`이다. 두 창을 이것으로 견주면 바꾼 칸만 남는다.
    static func all(_ draft: ScheduleDraft) -> ScheduleChanges {
        let once = draft.rule.kind == .once
        var fields: ScheduleChanges = [
            .name: .string(name(draft)), .prompt: .string(draft.ask), .timezone: text(draft.rule.timeZone),
            .deliver: .string(draft.deliver.isEmpty ? "local" : draft.deliver.joined(separator: ",")),
            .wrapResponse: flag(draft.wrap), .attachToSession: .bool(draft.attach),
            .skills: list(draft.skills), .script: text(draft.script), .noAgent: .bool(draft.scriptOnly),
            .interpreter: text(draft.interpreter), .workdir: text(draft.workdir),
            .provider: text(draft.provider), .baseURL: text(draft.baseURL), .reasoningEffort: text(draft.effort?.rawValue),
            .catchUp: flag(draft.catchUp), .repeatTimes: once ? .number(1) : number(draft.repeatTimes),
            .graceMinutes: .null, .monitorURL: .null, .monitorScript: .null,
        ]
        // 지난 한 번짜리도 견줄 수 있게 여기서는 지난 시각을 거절하지 않는다. 저장할 수 있는지는 모델이 따로 본다.
        if let schedule = ScheduleRule.hermes(draft.rule, now: Date(timeIntervalSince1970: 0)) {
            fields[.schedule] = .string(schedule)
            if isCron(schedule) { fields[.graceMinutes] = number(draft.graceMinutes) }
        }
        fields[.failureDeliver] = switch draft.failure {
        case .same: .null
        case .silent: .string("local")
        case .to(let place): .string(place)
        }
        let context = (draft.remembers ? ["self"] : []) + draft.references
        fields[.contextFrom] = context.isEmpty ? .null : list(context)
        switch draft.monitor {
        case .off: break
        case .url(let url): fields[.monitorURL] = text(url)
        case .script(let script): fields[.monitorScript] = text(script)
        }
        switch draft.model {
        case .inherit: fields[.model] = .null
        case .named(let model): fields[.model] = text(model)
        case .pinCurrent:
            // 고정은 직원의 지금 제공자와 모델을 적는 동작이다. 예약의 모델이 비어 있을 때만 된다.
            fields[.model] = .null
            fields[.provider] = .null
            fields[.pinned] = .bool(true)
        }
        fields[.enabledToolsets] = switch draft.tools {
        case .inherit: .null
        case .only(let names): list(names)
        }
        return fields
    }

    /// 만들기 요청에 넣을 칸. 나머지는 만든 뒤 `requests`로 보낸다.
    static func creation(_ fields: ScheduleChanges) -> ScheduleChanges {
        fields.filter { $0.value != .null && !ScheduleField.updateOnly.contains($0.key) }
    }

    /// 만들기가 끝났을 때 Hermes에 들어 있는 값.
    static func stored(afterCreating fields: ScheduleChanges) -> ScheduleChanges {
        var stored = fields
        for field in ScheduleField.updateOnly { stored[field] = .null }
        stored[.attachToSession] = .bool(false)
        stored[.pinned] = nil
        return stored
    }

    /// 저장된 값에서 `fields`로 가는 고치기 요청. 바꾼 칸만 있고, 고정은 모델을 비운 뒤에 따로 보낸다.
    static func requests(from stored: ScheduleChanges, to fields: ScheduleChanges) -> [ScheduleChanges] {
        var changes = fields.filter { stored[$0.key] != $0.value }
        if fields[.pinned] != nil, stored[.pinned] == fields[.pinned] {
            changes[.model] = nil
            changes[.provider] = nil
        }
        if case .string(let schedule)? = changes[.schedule], !isCron(schedule) { changes[.graceMinutes] = .null }
        let pin = changes.removeValue(forKey: .pinned)
        return [changes, pin.map { [.pinned: $0] } ?? [:]].filter { !$0.isEmpty }
    }

    /// 새 예약에는 `origin`이 없어 `origin`으로 보낼 수 없다.
    static func withoutOrigin(_ fields: ScheduleChanges) -> ScheduleChanges {
        var fields = fields
        if case .string(let deliver)? = fields[.deliver] {
            let places = targets(deliver).filter { $0 != "origin" }
            fields[.deliver] = .string(places.isEmpty ? "local" : places.joined(separator: ","))
        }
        if fields[.failureDeliver] == .string("origin") { fields[.failureDeliver] = .null }
        return fields
    }

    /// 같은 설정으로 `date`에 한 번만 도는 예약. `extra`는 이번에만 덧붙이는 말이다.
    static func copy(of job: ScheduleJob, at date: Date, adding extra: String? = nil, zone: TimeZone) -> ScheduleChanges {
        var fields = withoutOrigin(all(draft(of: job, link: nil)))
        fields[.name] = .string(copyName(job.name))
        fields[.schedule] = .string(date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: zone)))
        fields[.repeatTimes] = .number(1)
        fields[.graceMinutes] = .null
        // 이 앱이 모르는 생각 깊이도 그대로 옮긴다.
        fields[.reasoningEffort] = text(job.reasoningEffort)
        // `self`는 사본 자신을 가리키게 되므로 원래 예약의 번호로 바꾼다.
        let context = job.contextFrom.map { $0 == "self" ? job.id : $0 }
        fields[.contextFrom] = context.isEmpty ? .null : list(context)
        if let extra { fields[.prompt] = .string("\(job.prompt)\n\n이번 실행에만 덧붙이는 말: \(extra)") }
        return fields
    }

    static func copyName(_ name: String) -> String { "\(name) (한 번)" }

    // MARK: 값

    private static func isCron(_ schedule: String) -> Bool { ScheduleCron.fields(schedule).count >= 5 }

    private static func text(_ value: String?) -> JSONValue {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? .null : .string(text)
    }

    private static func flag(_ value: Bool?) -> JSONValue { value.map(JSONValue.bool) ?? .null }
    private static func number(_ value: Int?) -> JSONValue { value.map { .number(Double($0)) } ?? .null }
    private static func list(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }
}
