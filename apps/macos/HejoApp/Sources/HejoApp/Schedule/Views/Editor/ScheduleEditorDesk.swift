// 다섯 칸 창이 들고 있는 값과 규칙: 문장 읽기, 손으로 고른 일정, 직원 바꾸기, 저장할 수 없는 까닭, 저장할 값.
import Foundation
import HejoCore

struct ScheduleEditorDesk {
    typealias Tab = ScheduleEditorState.Tab

    struct Problem: Equatable {
        let tab: Tab
        let text: String
    }

    var draft: ScheduleDraft
    /// 더하려고 적는 중인 단체 대화방 번호와 다른 주소. `nil`이면 칸이 닫혀 있다. 저장하면 함께 들어간다.
    var room: String?
    var address: String?
    /// 모델 이름을 직접 적는 중이다.
    var typesModel = false
    /// 직원을 바꾸면서 뺀 것.
    private(set) var dropped: [String] = []

    let isNew: Bool
    /// 이 Mac의 시간대.
    let zone: TimeZone
    private var start: ScheduleDraft
    private var reading: ScheduleSentence?
    /// 저장된 할 일에 처음부터 있던 때의 말은 일정이 아니다. 그런 글이면 문장을 읽지 않는다.
    private let readsSentence: Bool
    /// 직원마다 골라 둔 것. 되돌아오면 다시 쓴다.
    private var kept: [String: StaffBound] = [:]
    /// 고른 것이 그 직원에게 있는지 확인을 마친 직원.
    private var checked: Set<String>

    init(isNew: Bool, initial: ScheduleDraft, now: Date, zone: TimeZone) {
        var first = initial
        if first.text.isEmpty { first.text = first.ask }
        if isNew, first.rule.timeZone == nil { first.rule.timeZone = zone.identifier }
        let known = ScheduleSentence.read(first.text, base: first.rule, now: now, zone: zone)
        readsSentence = first.ask.isEmpty || first.text != first.ask || !(known.found || known.ambiguous)
        self.isNew = isNew
        self.zone = zone
        // 견본이 채운 스킬은 이 직원에게 있는지 아직 모른다.
        checked = isNew && Self.hasStaffBound(first) ? [] : [first.profile]
        draft = first
        start = first
        if first.ask.isEmpty, !first.text.isEmpty {
            write(first.text, now: now)
            start = draft
            startRule = first.rule
        }
    }

    var isDirty: Bool { draft != start || room != nil || address != nil }

    // MARK: 문장과 일정

    /// 문장에서 읽은 일정을 덧쓸 바탕. 문장으로 연 창에서는 읽기 전의 일정이다.
    private var startRule: ScheduleRuleDraft?

    mutating func write(_ text: String, now: Date) {
        draft.text = text
        guard readsSentence else {
            draft.ask = text
            return
        }
        var base = startRule ?? start.rule
        base.timeZone = draft.rule.timeZone
        let read = ScheduleSentence.read(text, base: base, now: now, zone: zone)
        reading = read
        draft.ask = read.rest
        if !draft.ruleIsManual { setRule(read.rule) }
    }

    /// 손으로 고른다. 이 뒤로는 문장을 고쳐도 일정이 바뀌지 않는다.
    mutating func choose(_ change: (inout ScheduleRuleDraft) -> Void) {
        var rule = draft.rule
        change(&rule)
        draft.ruleIsManual = true
        setRule(rule)
    }

    mutating func choose(_ kind: ScheduleRuleDraft.Kind, now: Date) {
        let tomorrow = Self.today(in: ScheduleRule.zone(of: draft.rule, fallback: zone) ?? zone, now: now) + 1
        choose { rule in
            rule.kind = kind
            rule.time = rule.time ?? 9 * 60
            if kind == .once, rule.date == nil {
                let day = ScheduleWallClock.civil(tomorrow)
                rule.date = DateComponents(year: day.year, month: day.month, day: day.day)
            }
        }
    }

    /// `30분 뒤`처럼 지금부터 센 시각은 시간대가 바뀌면 다시 읽어야 한다.
    mutating func setTimeZone(_ identifier: String?, now: Date) {
        draft.rule.timeZone = identifier
        if !draft.ruleIsManual { write(draft.text, now: now) }
    }

    private mutating func setRule(_ rule: ScheduleRuleDraft) {
        // 한 번짜리의 횟수 1이 반복 예약에 남으면 한 번만 돌고 끝난다.
        if draft.rule.kind == .once, rule.kind != .once, draft.repeatTimes == 1 { draft.repeatTimes = nil }
        draft.rule = rule
    }

    static func today(in zone: TimeZone, now: Date) -> Int {
        ScheduleWallClock.floorDiv(ScheduleWallClock(zone: zone).minute(of: now), 1440)
    }

    /// 정한 시각에 도는 일정(cron식)인가. `늦어도 되는 시간`은 여기에만 쓸 수 있다.
    var hasClock: Bool {
        switch draft.rule.kind {
        case .once: false
        case .every: draft.rule.unit == .days || draft.rule.window != nil
        default: true
        }
    }

    private var needsTime: Bool {
        switch draft.rule.kind {
        case nil, .cron: false
        case .every: draft.rule.unit == .days
        default: true
        }
    }

    /// 할 일 아래의 한 줄. `matched`면 문장대로 맞췄다는 뜻이다.
    var hint: (text: String, matched: Bool)? {
        if draft.text.isEmpty { return isNew ? ("견본을 눌러 시작할 수도 있어요.", false) : nil }
        guard let reading else { return nil }
        if draft.ruleIsManual {
            return reading.found && reading.rule != draft.rule ? ("문장의 시각 대신 아래에서 고른 일정으로 실행해요.", false) : nil
        }
        if reading.ambiguous { return ("언제 할지 정확히 읽지 못했어요. 아래에서 골라 주세요.", false) }
        guard draft.rule.kind != nil else {
            let clock = reading.found ? draft.rule.time.map { ScheduleText.koreanClock(minutes: $0) } : nil
            return (clock.map { "\($0)까지 읽었어요. 한 번인지 매일인지 골라 주세요." } ?? "언제 할지 아래에서 골라 주세요.", false)
        }
        guard reading.found else { return nil }
        if needsTime, draft.rule.time == nil { return ("몇 시에 할지 아래에서 정해 주세요.", false) }
        return ("‘\(ScheduleRule.words(draft.rule, local: zone))’ 일정으로 맞췄어요.", true)
    }

    // MARK: 직원

    /// 직원에게 딸린 값. 다른 직원에게는 없을 수 있다.
    private struct StaffBound {
        var skills: [String], references: [String], provider: String, model: ScheduleDraft.Model, baseURL: String
        var tools: ScheduleDraft.Tools, destination: ScheduleDraft.Destination

        init(_ draft: ScheduleDraft) {
            (skills, references, provider, model) = (draft.skills, draft.references, draft.provider, draft.model)
            (baseURL, tools, destination) = (draft.baseURL, draft.tools, draft.destination)
        }

        func put(into draft: inout ScheduleDraft) {
            (draft.skills, draft.references, draft.provider, draft.model) = (skills, references, provider, model)
            (draft.baseURL, draft.tools, draft.destination) = (baseURL, tools, destination)
        }
    }

    mutating func choose(staff profile: String, topics: [ScheduleTopicChoice], projects: [ScheduleProjectChoice]) {
        guard profile != draft.profile else { return }
        kept[draft.profile] = StaffBound(draft)
        dropped = []
        draft.profile = profile
        if let mine = kept[profile] { return mine.put(into: &draft) }
        if !draft.references.isEmpty {
            dropped.append("참고할 예약 \(draft.references.count)개")
            draft.references = []
        }
        switch draft.destination {
        case .none: break
        case .topic(let id):
            let topic = topics.first { $0.id == id }
            if topic.map({ Self.canUse($0, profile) }) == true { break }
            dropped.append("받을 대화" + (topic.map { " ‘\(ScheduleWords.topic($0))’" } ?? ""))
            draft.destination = .none
        case .newTopic(let id):
            let project = projects.first { $0.id == id }
            if project?.members.contains(profile) == true { break }
            dropped.append("새 대화" + (project.map { " ‘\($0.name)’" } ?? ""))
            draft.destination = .none
        }
    }

    /// 관제실은 어느 직원의 결과든 받는다.
    static func canUse(_ topic: ScheduleTopicChoice, _ profile: String) -> Bool { topic.isHead || topic.members.contains(profile) }

    /// 새 직원의 선택지가 오면 없는 것을 뺀다. 바꾸지 않은 직원의 모르는 값은 건드리지 않는다.
    mutating func settle(_ choices: ScheduleChoices) {
        guard choices.phase == .ready, choices.profile == draft.profile, !checked.contains(draft.profile) else { return }
        checked.insert(draft.profile)
        let skills = draft.skills.filter { !choices.skills.contains($0) }
        dropped += skills.map { "스킬 ‘\($0)’" }
        draft.skills.removeAll(where: skills.contains)

        let provider = draft.provider
        if case .named(let name) = draft.model,
           !choices.models.contains(where: { $0.id == name && (provider.isEmpty || $0.provider == provider) }) {
            dropped.append("모델 ‘\(ModelCatalog.displayName(for: name))’")
            draft.model = .inherit
            (draft.provider, draft.baseURL, typesModel) = ("", "", false)
        } else if !provider.isEmpty, !choices.models.contains(where: { $0.provider == provider }) {
            dropped.append("모델 제공자 ‘\(provider)’")
            (draft.provider, draft.baseURL) = ("", "")
        }
        if case .only(let names) = draft.tools {
            let missing = names.filter { name in !choices.tools.contains { $0.name == name } }
            dropped += missing.map { "도구 ‘\(ScheduleWords.tool($0))’" }
            // 고른 도구가 모두 없어도 `직원 설정 그대로`로 넓히지 않는다.
            draft.tools = .only(names.filter { !missing.contains($0) })
        }
    }

    /// 새 직원에게 있는지 아직 모르는 값이 있다.
    private var awaitsCheck: Bool { !checked.contains(draft.profile) && Self.hasStaffBound(draft) }

    private static func hasStaffBound(_ draft: ScheduleDraft) -> Bool {
        if case .named = draft.model { return true }
        if case .only(let names) = draft.tools, !names.isEmpty { return true }
        return !draft.skills.isEmpty || !draft.provider.isEmpty
    }

    /// 고치는 중에 직원을 바꿨다. 새 직원에게 새 예약을 만들고 옛 예약을 지우게 된다.
    var movesStaff: Bool { !isNew && draft.profile != start.profile }

    // MARK: 받을 곳

    /// 스크립트만 실행하면 대화 기록이 없어 HEJO가 결과를 읽을 수 없다.
    var toHejo: Bool { draft.destination != .none && !draft.scriptOnly }
    var savesOnly: Bool { !toHejo && room == nil && address == nil && draft.deliver.allSatisfy { $0 == "local" } }

    mutating func toggleHejo(topics: [ScheduleTopicChoice], projects: [ScheduleProjectChoice]) {
        draft.destination = toHejo ? .none : defaultDestination(topics: topics, projects: projects)
    }

    func defaultDestination(topics: [ScheduleTopicChoice], projects: [ScheduleProjectChoice]) -> ScheduleDraft.Destination {
        let usable = topics.filter { Self.canUse($0, draft.profile) }
        if let topic = usable.first(where: \.isHead) ?? usable.first { return .topic(topic.id) }
        return projects.first { $0.members.contains(draft.profile) }.map { .newTopic(projectID: $0.id) } ?? .none
    }

    mutating func saveOnly() {
        draft.destination = .none
        draft.deliver = []
        (room, address) = (nil, nil)
    }

    mutating func toggle(_ token: String) {
        if draft.deliver.contains(token) { draft.deliver.removeAll { $0 == token } } else { draft.deliver.append(token) }
    }

    /// 적던 번호나 주소를 고른 곳으로 옮긴다. 형식이 틀리면 칸을 그대로 둔다.
    mutating func addRoom() {
        guard let tokens = Self.rooms(room ?? "") else { return }
        add(tokens)
        room = nil
    }

    mutating func addAddress() {
        guard let tokens = Self.addresses(address ?? "") else { return }
        add(tokens)
        address = nil
    }

    private mutating func add(_ tokens: [String]) {
        for token in tokens where !draft.deliver.contains(token) { draft.deliver.append(token) }
    }

    /// 메신저로 보낼 때만 답장으로 이어서 대화할 수 있다. 연결된 곳 전부로 보낸 글에는 이어지지 않는다.
    var reachesMessenger: Bool {
        (draft.deliver + (Self.addresses(address ?? "") ?? [])).contains {
            !["local", "inbox", "all", "origin", "room", "bot-chat"].contains(ScheduleWords.platform($0))
        }
    }

    /// `room:<번호>` 또는 `room:<번호>@<직원>`. 형식이 틀리면 `nil`.
    private static func rooms(_ text: String) -> [String]? {
        var id = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.hasPrefix("room:") { id.removeFirst(5) }
        return id.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._:-]*(@[A-Za-z0-9_-]+)?/#) == nil ? nil : ["room:" + id]
    }

    private static func addresses(_ text: String) -> [String]? {
        let tokens = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let sound = tokens.allSatisfy {
            // `hejo_app`과 `local:…`은 Hermes가 예약 실행까지 막는다.
            $0.wholeMatch(of: #/[A-Za-z0-9_-]+(:\S.*)?/#) != nil
                && !["hejo_app", "local", "origin"].contains(ScheduleWords.platform($0))
        }
        return tokens.isEmpty || !sound ? nil : tokens
    }

    // MARK: 모델

    mutating func choose(provider: String) {
        guard provider != draft.provider || provider.isEmpty else { return }
        draft.provider = provider
        // 다른 제공자의 모델 이름을 그대로 보내지 않는다.
        if draft.model != .inherit { draft.model = .inherit }
        typesModel = false
        if provider.isEmpty { draft.baseURL = "" }
    }

    mutating func choose(model: ScheduleDraft.Model, provider: String? = nil) {
        draft.model = model
        typesModel = false
        if let provider {
            if draft.provider != provider { draft.baseURL = "" }
            draft.provider = provider
        }
        // 고정은 제공자까지 지금 것으로 적는다.
        if model == .pinCurrent { (draft.provider, draft.baseURL) = ("", "") }
    }

    // MARK: 칸

    /// 기본값과 다른 설정이 있다.
    func isChanged(_ tab: Tab) -> Bool {
        let d = draft, plain = ScheduleDraft()
        return switch tab {
        case .basic: false
        case .results: !d.deliver.isEmpty || room != nil || address != nil || d.failure != plain.failure || d.wrap != nil || d.attach
        case .materials:
            !d.skills.isEmpty || d.remembers || !d.references.isEmpty || d.monitor != plain.monitor || !d.script.isEmpty || d.scriptOnly
                || !d.interpreter.isEmpty || !d.workdir.isEmpty
        case .ai: !d.provider.isEmpty || d.model != plain.model || !d.baseURL.isEmpty || d.effort != nil || d.tools != plain.tools
        case .rules:
            d.catchUp != nil || (d.graceMinutes != nil && hasClock) || (d.repeatTimes != nil && d.rule.kind != .once)
                || (d.rule.timeZone != nil && d.rule.timeZone != zone.identifier)
        }
    }

    // MARK: 저장할 수 없는 까닭

    /// Hermes가 거절할 조합은 보내기 전에 막는다. 고치기에서 손대지 않은 칸은 이미 저장된 값이므로 막지 않는다.
    func problem(now: Date, staff: [ScheduleStaff], choices: ScheduleChoices) -> Problem? {
        basicProblem(now: now, staff: staff) ?? resultsProblem ?? materialsProblem(choices) ?? aiProblem ?? rulesProblem ?? checkProblem(choices)
    }

    private func changed<Value: Equatable>(_ path: KeyPath<ScheduleDraft, Value>) -> Bool { isNew || draft[keyPath: path] != start[keyPath: path] }

    private func basicProblem(now: Date, staff: [ScheduleStaff]) -> Problem? {
        func say(_ text: String) -> Problem { Problem(tab: .basic, text: text) }
        if !staff.contains(where: { $0.profile == draft.profile }) { return say("맡길 직원을 골라 주세요") }
        if reading?.ambiguous == true, !draft.ruleIsManual { return say("언제 할지 골라 주세요") }
        // 이 앱이 읽지 못하는 옛 일정도 손대지 않았으면 다른 칸을 고칠 수 있다.
        if changed(\.rule) || draft.rule.kind != .cron, let reason = ScheduleRule.problem(draft.rule, now: now) { return say(reason) }
        let hasWork = !Self.trim(draft.ask).isEmpty || !draft.skills.isEmpty || !Self.trim(draft.script).isEmpty
        return hasWork ? nil : say("할 일을 적어 주세요")
    }

    private var resultsProblem: Problem? {
        func say(_ text: String) -> Problem { Problem(tab: .results, text: text) }
        if let room, Self.rooms(room) == nil { return say(Self.trim(room).isEmpty ? "단체 대화방 번호를 적어 주세요" : "단체 대화방 번호를 확인해 주세요") }
        if let address, Self.addresses(address) == nil {
            return say(Self.trim(address).isEmpty ? "받을 주소를 적어 주세요" : "받을 주소를 ‘telegram:번호’처럼 적어 주세요")
        }
        return nil
    }

    private func materialsProblem(_ choices: ScheduleChoices) -> Problem? {
        func say(_ text: String) -> Problem { Problem(tab: .materials, text: text) }
        if choices.phase == .ready, choices.profile == draft.profile, changed(\.references),
           draft.references.contains(where: { id in !choices.jobs.contains { $0.id == id } }) {
            return say("지워진 예약을 참고에서 빼 주세요")
        }
        switch draft.monitor {
        case .off: break
        case .url(let value), .script(let value):
            if draft.scriptOnly { return say("AI 없이 실행할 때는 ‘바뀔 때만 실행’을 꺼 주세요") }
            if Self.trim(value).isEmpty { return say("지켜볼 주소나 스크립트를 적어 주세요") }
            if case .url = draft.monitor, changed(\.monitor), !Self.isWebAddress(value) { return say("지켜볼 주소를 https://로 시작하게 적어 주세요") }
        }
        if draft.scriptOnly, Self.trim(draft.script).isEmpty { return say("실행할 스크립트를 적어 주세요") }
        if changed(\.interpreter), !Self.isFullPath(draft.interpreter) { return say("파이썬 위치를 /로 시작하게 적어 주세요") }
        if changed(\.workdir), !Self.isFullPath(draft.workdir) { return say("작업 폴더를 /로 시작하게 적어 주세요") }
        return nil
    }

    private var aiProblem: Problem? {
        func say(_ text: String) -> Problem { Problem(tab: .ai, text: text) }
        if case .named(let name) = draft.model, Self.trim(name).isEmpty { return say("모델 이름을 적어 주세요") }
        guard !Self.trim(draft.baseURL).isEmpty, changed(\.baseURL) || changed(\.provider) else { return nil }
        if draft.provider.isEmpty { return say("모델 서버 주소를 쓰려면 제공자를 골라 주세요") }
        return Self.isWebAddress(draft.baseURL) ? nil : say("모델 서버 주소를 https://로 시작하게 적어 주세요")
    }

    private var rulesProblem: Problem? {
        if hasClock, let grace = draft.graceMinutes, !(0...1440).contains(grace) {
            return Problem(tab: .rules, text: "늦어도 되는 시간을 0에서 1440 사이로 적어 주세요")
        }
        if draft.rule.kind != .once, let times = draft.repeatTimes, times < 1 { return Problem(tab: .rules, text: "실행 횟수를 1 이상으로 적어 주세요") }
        return nil
    }

    private func checkProblem(_ choices: ScheduleChoices) -> Problem? {
        guard awaitsCheck else { return nil }
        if case .failed = choices.phase, choices.profile == draft.profile {
            return Problem(tab: .materials, text: "이 직원에게 있는 스킬과 모델을 확인하지 못했어요")
        }
        return Problem(tab: .materials, text: "이 직원에게 있는 스킬과 모델을 확인하고 있어요")
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func isWebAddress(_ text: String) -> Bool {
        guard let url = URL(string: trim(text)), let host = url.host() else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased()) && !host.isEmpty
    }

    /// 비었거나, 서버에서 어디인지 분명한 경로.
    private static func isFullPath(_ text: String) -> Bool {
        let path = trim(text)
        return path.isEmpty || path.hasPrefix("/") || path.hasPrefix("~")
    }

    // MARK: 저장할 값

    /// 손대지 않은 칸은 한 글자도 바꾸지 않는다(바꾼 칸만 Hermes로 간다).
    var payload: ScheduleDraft {
        var saved = draft
        for path in [\ScheduleDraft.ask, \.name, \.script, \.interpreter, \.workdir, \.provider, \.baseURL] where changed(path) {
            saved[keyPath: path] = Self.trim(saved[keyPath: path])
        }
        if changed(\.monitor) {
            switch saved.monitor {
            case .off: break
            case .url(let value): saved.monitor = .url(Self.trim(value))
            case .script(let value): saved.monitor = .script(Self.trim(value))
            }
        }
        if case .named(let name) = saved.model, changed(\.model) { saved.model = .named(Self.trim(name)) }
        if saved.name.isEmpty {
            let title = ScheduleSentence.title(saved.ask)
            saved.name = !title.isEmpty ? title : saved.skills.first ?? saved.script
        }
        for token in (room.flatMap(Self.rooms) ?? []) + (address.flatMap(Self.addresses) ?? []) where !saved.deliver.contains(token) {
            saved.deliver.append(token)
        }
        if saved.scriptOnly { saved.destination = .none }
        if !hasClock { saved.graceMinutes = nil }
        // 반복에서 바꾼 한 번짜리에 횟수가 없으면 Hermes에서 끝나지 않는다.
        if saved.rule.kind == .once, isNew || start.rule.kind != .once { saved.repeatTimes = 1 }
        return saved
    }

    // MARK: 첫 실행

    struct Preview: Equatable {
        let title: String
        let main: String
        var sub: [String] = []
    }

    func preview(now: Date, text: ScheduleText) -> Preview {
        let rule = draft.rule, title = isNew ? "첫 실행" : "다음 실행", words = ScheduleRule.words(rule, local: zone)
        // 돌고 있는 간격 예약의 다음 시각은 지금부터 세지 않는다.
        if !isNew, !hasClock, rule.kind == .every, rule == start.rule {
            return Preview(title: "일정", main: words, sub: ["일정은 그대로예요."])
        }
        guard let dates = ScheduleOccurrences.next(rule, after: now, count: isNew ? min(3, draft.repeatTimes ?? 3) : 3, zone: zone),
              let first = dates.first
        else { return Preview(title: title, main: words, sub: ["실행 시각은 저장한 뒤에 볼 수 있어요."]) }
        var sub: [String] = []
        if dates.count > 1 {
            let often = ScheduleRule.repeatsWithinDay(rule)
            sub.append("그다음 " + dates.dropFirst().map {
                often ? "\(text.relativeDay($0, now: now)) \(text.koreanClock($0))" : text.day($0)
            }.joined(separator: ", "))
        }
        if hasClock, rule.timeZone == nil {
            sub.append("직원의 기본 시간대가 이 Mac과 같을 때의 시각이에요.")
        } else if let name = rule.timeZone, name != zone.identifier, hasClock || rule.kind == .once {
            sub.append("이 Mac의 시각으로 바꿔 적었어요.")
        }
        return Preview(title: title, main: text.full(first), sub: sub)
    }
}
