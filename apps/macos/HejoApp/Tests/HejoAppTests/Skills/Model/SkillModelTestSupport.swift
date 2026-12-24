// T3(모델) 시험의 가짜 SkillHubService와 도우미. 다른 갈래와 겹치지 않게 이름 앞에 M1을 붙인다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 가짜 서버가 돌려줄 자료. 시험이 `edit`로 바꾼다.
struct M1Script {
    var agents = [AgentSummary(profile: "atlas", displayName: "아틀라스"), AgentSummary(profile: "nova", displayName: "노바")]
    var official = M1.catalog
    var sources = [
        HubSource(id: "official", label: "Official catalog"), HubSource(id: "skills-sh", label: "skills.sh"),
        HubSource(id: "clawhub", label: "ClawHub"), HubSource(id: "github", label: "GitHub", searchable: false),
    ]
    /// 직원별 설치 장부.
    var ledger: [String: [String: HubInstalledEntry]] = [:]
    var installed: [String: [InstalledSkill]] = [:]
    /// 없으면 식별자 끝 이름으로 만든다.
    var previews: [String: HubPreview] = [:]
    var scans: [String: HubScan] = [:]
    /// `직원/이름` → 글.
    var contents: [String: String] = [:]
    /// 작업 이름 → 차례로 줄 상태. 마지막 것은 되풀이한다. 없으면 종료 코드 0.
    var statuses: [String: [HubActionStatus]] = [:]
    var pid = 4242
    var search: [String: HubSearchResult] = [:]
    var updates: [String: [HubUpdate]] = [:]
    var env: [String: [String: HubKeyState]] = [:]
    var messaging: Set<String> = []
    var requirements = SkillRequirements()
    var explainGenerated = SkillExplainReply()
    var explainSaved = SkillExplainReply()
    var toolsets: [String: [AgentToolset]] = [:]
    /// `catalogSkills`가 없을 때 그대로 돌려줄 쪽. 요청의 묶음·출처로 거르지 않는다.
    var catalog = SkillCatalogPage()
    /// 공식을 뺀 전체 목록. 있으면 계약 6절처럼 묶음·출처·커서로 답한다. `catalogVersion`이 바뀌면 앞서 준 커서는 `invalid_cursor`다.
    var catalogSkills: [HubSkill]?
    var catalogVersion = 1
    var terms: [String: SkillTerms] = [:]
    /// `generate: true`의 답. 없으면 `terms`와 같다.
    var termsAI: [String: SkillTerms] = [:]
    /// 요청 이름 → 던질 오류.
    var failures: [String: any Error] = [:]
    /// 요청이 성공할 때 서버에서 일어나는 일(예: 설치하면 장부와 목록에 생김).
    var effects: [String: @Sendable (inout M1Script, _ profile: String) -> Void] = [:]

    func catalogPage(groups: [[String]], source: String?, cursor: String?, limit: Int) throws -> SkillCatalogPage {
        guard let all = catalogSkills else { return catalog }
        // 계약의 한도를 넘는 요청은 실제 서버처럼 거절한다.
        guard (1...100).contains(limit), groups.count <= 6,
              groups.allSatisfy({ (1...8).contains($0.count) && $0.allSatisfy { (1...64).contains($0.unicodeScalars.count) } }) else {
            throw HejoError.invalidRequest(ServerMessage(code: "invalid_request"))
        }
        let condition = "\(catalogVersion)|\(groups)|\(source ?? "-")|"
        var start = 0
        if let cursor {
            guard cursor.hasPrefix(condition), let offset = Int(cursor.dropFirst(condition.count)) else {
                throw HejoError.invalidCursor(ServerMessage(code: "invalid_cursor"))
            }
            start = offset
        }
        func has(_ skill: HubSkill, _ group: [String]) -> Bool {
            group.contains { (skill.name + " " + skill.description).lowercased().contains($0.lowercased()) }
        }
        let scoped = all.filter { source == nil || $0.source == source }
        let found = groups.isEmpty ? scoped : scoped.filter { skill in groups.allSatisfy { has(skill, $0) } }
        let end = min(start + limit, found.count)
        var counts: [String: Int] = [:]
        for skill in all { counts[skill.source, default: 0] += 1 }
        return SkillCatalogPage(
            generatedAt: "v\(catalogVersion)", items: Array(found[start..<end]), total: found.count,
            next: end < found.count ? condition + String(end) : nil, match: groups.isEmpty ? nil : .all,
            sources: counts.map { SkillCatalogSource(id: $0.key, count: $0.value) }.sorted { ($1.count, $0.id) < ($0.count, $1.id) })
    }
}

final class M1FakeHub: SkillHubService, @unchecked Sendable {
    private let lock = NSLock()
    private var script = M1Script()
    private var log: [String] = []
    private var held: Set<String> = []
    private var parked: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// 저장 요청으로 받은 값(키). 시험이 그대로 갔는지 볼 때만 쓴다.
    private var secrets: [String] = []

    init(_ setup: (inout M1Script) -> Void = { _ in }) { setup(&script) }

    func edit(_ change: (inout M1Script) -> Void) { lock.withLock { change(&script) } }
    var calls: [String] { lock.withLock { log } }
    func calls(_ method: String) -> [String] { calls.filter { $0 == method || $0.hasPrefix(method + " ") } }
    func count(_ method: String) -> Int { calls(method).count }
    var savedSecrets: [String] { lock.withLock { secrets } }

    /// 이 요청은 `release`할 때까지 답하지 않는다.
    func hold(_ method: String) { lock.withLock { _ = held.insert(method) } }
    func release(_ method: String) {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            held.remove(method)
            return parked.removeValue(forKey: method) ?? []
        }
        waiting.forEach { $0.resume() }
    }
    /// 가장 나중에 붙잡힌 것 하나만 먼저 답하게 한다(앞 요청의 답이 더 늦게 오는 경우).
    func releaseLast(_ method: String) {
        let last = lock.withLock { parked[method]?.popLast() }
        last?.resume()
    }
    func waiting(_ method: String) -> Int { lock.withLock { parked[method]?.count ?? 0 } }
    /// 붙잡혀 있는 요청 전부.
    var waiting: Int { lock.withLock { parked.values.reduce(0) { $0 + $1.count } } }

    private func enter<T>(_ method: String, _ detail: String = "", profile: String = "", _ reply: (inout M1Script) throws -> T) async throws -> T {
        lock.withLock { log.append(detail.isEmpty ? method : method + " " + detail) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let park = lock.withLock {
                guard held.contains(method) else { return false }
                parked[method, default: []].append(continuation)
                return true
            }
            if !park { continuation.resume() }
        }
        return try lock.withLock {
            if let error = script.failures[method] { throw error }
            script.effects[method]?(&script, profile)
            return try reply(&script)
        }
    }

    func officialSkills(profile: String) async throws -> [HubSkill] { try await enter("official", profile) { $0.official } }
    func sources(profile: String) async throws -> HubSourcesState {
        try await enter("sources", profile) { HubSourcesState(sources: $0.sources, installed: $0.ledger[profile] ?? [:]) }
    }
    func search(query: String, source: String, profile: String) async throws -> HubSearchResult {
        try await enter("search", "\(query) \(source) \(profile)") { $0.search[query] ?? HubSearchResult(results: []) }
    }
    func preview(identifier: String, profile: String) async throws -> HubPreview {
        try await enter("preview", "\(identifier) \(profile)") {
            // Hermes처럼 공식 식별자일 때만 출처가 `official`이다(자료형의 기본값은 언제나 `official`).
            let official = identifier.hasPrefix("official/")
            return $0.previews[identifier] ?? HubPreview(identifier: identifier, name: SkillLedger.tail(identifier),
                                                  source: official ? "official" : "github", trustLevel: official ? "builtin" : "community",
                                                  skillMD: "---\nname: \(SkillLedger.tail(identifier))\ndescription: d\n---\n\n# Body of \(identifier)\n")
        }
    }
    func scan(identifier: String, profile: String) async throws -> HubScan {
        try await enter("scan", "\(identifier) \(profile)") { $0.scans[identifier] ?? HubScan(name: SkillLedger.tail(identifier), identifier: identifier) }
    }
    func install(identifier: String, profile: String) async throws -> HubAction {
        try await enter("install", "\(identifier) \(profile)", profile: profile) { HubAction(name: "skills-install-" + SkillLedger.tail(identifier), pid: $0.pid) }
    }
    func uninstall(name: String, profile: String) async throws -> HubAction {
        try await enter("uninstall", "\(name) \(profile)", profile: profile) { HubAction(name: "skills-uninstall-" + name, pid: $0.pid) }
    }
    func updateAll(profile: String) async throws -> HubAction {
        try await enter("updateAll", profile, profile: profile) { HubAction(name: "skills-update", pid: $0.pid) }
    }
    func updates(profile: String) async throws -> [HubUpdate] { try await enter("updates", profile) { $0.updates[profile] ?? [] } }
    func actionStatus(name: String) async throws -> HubActionStatus {
        try await enter("status", name) { script in
            guard var queue = script.statuses[name], !queue.isEmpty else {
                return HubActionStatus(name: name, running: false, exitCode: 0, pid: script.pid, lines: ["done"])
            }
            let next = queue[0]
            if queue.count > 1 {
                queue.removeFirst()
                script.statuses[name] = queue
            }
            return next
        }
    }
    func installedSkills(profile: String) async throws -> [InstalledSkill] { try await enter("installed", profile) { $0.installed[profile] ?? [] } }
    func setLocked(name: String, locked: Bool, profile: String) async throws {
        try await enter("setLocked", "\(name) \(locked) \(profile)", profile: profile) { script in
            guard let index = script.installed[profile]?.firstIndex(where: { $0.name == name }) else { return }
            script.installed[profile]?[index].locked = locked
        }
    }
    func content(name: String, profile: String) async throws -> String? {
        try await enter("content", "\(name) \(profile)") { $0.contents[profile + "/" + name] }
    }
    func updateContent(name: String, content: String, profile: String) async throws {
        try await enter("updateContent", "\(name) \(profile)", profile: profile) { $0.contents[profile + "/" + name] = content }
    }
    func createSkill(name: String, content: String, category: String?, profile: String) async throws {
        try await enter("createSkill", "\(name) \(category ?? "-") \(profile)", profile: profile) { script in
            script.contents[profile + "/" + name] = content
            script.installed[profile, default: []].append(InstalledSkill(name: name, description: "", category: category, provenance: "agent"))
        }
    }
    func keys(profile: String) async throws -> [String: HubKeyState] { try await enter("keys", profile) { $0.env[profile] ?? [:] } }
    func messagingKeyNames(profile: String) async throws -> Set<String> { try await enter("messaging", profile) { $0.messaging } }
    func saveKey(name: String, value: String, profile: String) async throws {
        // 값은 기록(log)에 넣지 않는다.
        lock.withLock { secrets.append(value) }
        try await enter("saveKey", "\(name) \(profile)", profile: profile) { script in
            script.env[profile, default: [:]][name] = HubKeyState(isSet: true, category: "custom")
        }
    }
    func requirements(agent: String, skillMD: String) async throws -> SkillRequirements {
        try await enter("requirements", agent) { $0.requirements }
    }
    func explain(identifier: String, name: String, generate: Bool) async throws -> SkillExplainReply {
        try await enter(generate ? "explain" : "explainSaved", "\(identifier) \(name)") { generate ? $0.explainGenerated : $0.explainSaved }
    }
    func catalog(groups: [[String]], source: String?, cursor: String?, limit: Int) async throws -> SkillCatalogPage {
        try await enter("catalog", "\(groups) \(source ?? "-") \(cursor ?? "-") \(limit)") {
            try $0.catalogPage(groups: groups, source: source, cursor: cursor, limit: limit)
        }
    }
    func terms(query: String, generate: Bool) async throws -> SkillTerms {
        try await enter(generate ? "termsAI" : "terms", query) {
            (generate ? $0.termsAI[query] : nil) ?? $0.terms[query] ?? SkillTerms(groups: query.split(separator: " ").map { [String($0)] })
        }
    }
    func agents() async throws -> [AgentSummary] { try await enter("agents") { $0.agents } }
    func agentConfig(profile: String) async throws -> AgentConfig {
        try await enter("agentConfig", profile) {
            AgentConfig(profile: profile, approvals: ApprovalConfig(mode: .manual, timeout: 60), toolsets: $0.toolsets[profile] ?? [])
        }
    }
    func setSkill(profile: String, name: String, enabled: Bool) async throws -> AgentSkill {
        try await enter("setSkill", "\(name) \(enabled) \(profile)", profile: profile) { script in
            if let index = script.installed[profile]?.firstIndex(where: { $0.name == name }) { script.installed[profile]?[index].enabled = enabled }
            return AgentSkill(name: name, enabled: enabled)
        }
    }
    func setToolset(profile: String, name: String, enabled: Bool) async throws -> AgentToolset {
        try await enter("setToolset", "\(name) \(enabled) \(profile)", profile: profile) { script in
            script.toolsets[profile] = [AgentToolset(name: name, configured: true, enabled: enabled)]
            return AgentToolset(name: name, configured: true, enabled: enabled)
        }
    }
}

/// 주입하는 기다리기. 실제로 기다리지 않고 요청한 시간만 적는다. `hold`면 `release`까지 멈춘다.
/// 멈춘 동안에는 가짜 시계가 있어 `wakeNext(until:)`가 먼저 끝날 것부터 하나씩 깨운다(여러 기다리기의 순서를 가른다).
final class M1Sleep: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Duration] = []
    private var holding = false
    private var clock = Duration.zero
    private var parked: [(due: Duration, continuation: CheckedContinuation<Void, Never>)] = []

    var durations: [Duration] { lock.withLock { asked } }
    func hold() { lock.withLock { holding = true } }
    func release() {
        let waiting = lock.withLock {
            holding = false
            defer { parked = [] }
            return parked
        }
        waiting.forEach { $0.continuation.resume() }
    }
    var waiting: Int { lock.withLock { parked.count } }
    var now: Duration { lock.withLock { clock } }

    /// `target`까지 끝날 기다리기 가운데 가장 이른 것 하나를 깨운다. 없으면 시계만 `target`으로 옮기고 거짓.
    func wakeNext(until target: Duration) -> Bool {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            guard let index = parked.indices.min(by: { parked[$0].due < parked[$1].due }), parked[index].due <= target else {
                clock = target
                return nil
            }
            clock = max(clock, parked[index].due)
            return parked.remove(at: index).continuation
        }
        next?.resume()
        return next != nil
    }

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let park = lock.withLock {
                asked.append(duration)
                guard holding else { return false }
                parked.append((clock + duration, continuation))
                return true
            }
            if !park { continuation.resume() }
        }
        await Task.yield()
    }
}

enum M1 {
    static let stocks = "official/finance/stocks"
    static let sheet = "official/productivity/spreadsheet"
    static let sketch = "official/creative/sketch"
    /// 앱 묶음에 설명이 없는 공식 스킬(새로 생긴 스킬).
    static let fresh = "official/research/paper-finder"

    static let catalog = [
        HubSkill(identifier: stocks, name: "stocks", description: "Look up stock prices.", tags: ["Finance"], category: "finance"),
        HubSkill(identifier: sheet, name: "spreadsheet", description: "Read and edit workbook files.", tags: ["Charts"], category: "productivity"),
        HubSkill(identifier: sketch, name: "sketch", description: "Generate images from text.", tags: ["Art"], category: "creative"),
    ]

    /// 사람이 정한 설명(시험 안에서 만든 것). 앱 묶음 자료에 기대지 않는다.
    static let texts = SkillTextLibrary(entries: [
        stocks: SkillExplanation(title: "주식 시세 보기", does: "종목의 지금 가격을 알려 줘요.", uses: ["배당 일정을 확인해요."], say: "삼성전자 주가 알려 줘", needs: "따로 필요 없어요."),
        sheet: SkillExplanation(title: "엑셀 표 다루기", does: "표 파일을 읽고 고쳐요.", uses: ["합계를 내요."], say: "이 표의 합계를 내 줘", needs: "따로 필요 없어요."),
        sketch: SkillExplanation(title: "그림 그리기", does: "글로 설명하면 그림을 만들어요.", uses: ["포스터를 만들어요."], say: "고양이 그림 그려 줘", needs: "이미지 키가 필요해요."),
        "bundled/notes": SkillExplanation(title: "메모 정리", does: "메모를 정리해요.", uses: ["회의록을 써요."], say: "메모 정리해 줘", needs: "따로 필요 없어요."),
    ])

    static let connectionFailure = HejoError.connectionFailed(.refused)
    static let serverFailure = HejoError.http(status: 500, ServerMessage(message: "boom at /srv/hermes/skills/x.py"))

    static func hubID(_ identifier: String) -> String { SkillItem.hubID(identifier) }

    static let stocksJob = "skills-install-stocks"

    static func status(_ name: String = stocksJob, running: Bool = false, exit: Int? = 0, pid: Int? = 4242, lines: [String] = []) -> HubActionStatus {
        HubActionStatus(name: name, running: running, exitCode: running ? nil : exit, pid: pid, lines: lines)
    }

    /// 설치하면 서버의 장부와 목록에 생긴다.
    static func installs(_ identifier: String, name: String, enabled: Bool = true, listed: Bool = true) -> @Sendable (inout M1Script, String) -> Void {
        { script, profile in
            script.ledger[profile, default: [:]][identifier] = HubInstalledEntry(name: name)
            if listed { script.installed[profile, default: []].append(InstalledSkill(name: name, enabled: enabled, provenance: "hub")) }
        }
    }

    /// 이미 설치된 상태로 시작.
    static func preinstall(_ script: inout M1Script, _ identifier: String, name: String, profile: String = "atlas", enabled: Bool = true) {
        script.ledger[profile, default: [:]][identifier] = HubInstalledEntry(name: name)
        script.installed[profile, default: []].append(InstalledSkill(name: name, enabled: enabled, provenance: "hub"))
    }
}

/// 닫힌 함수가 불린 횟수를 세는 상자.
@MainActor
final class M1Flag {
    var count = 0
}

/// 모델과 그 주변. 연결하고 첫 목록까지 읽은 상태로 돌려준다.
@MainActor
final class M1Rig {
    let hub: M1FakeHub
    let clock = M1Sleep()
    let model: SkillMarketModel
    let defaults: UserDefaults
    private let defaultsName: String
    var opened: [(profile: String, text: String, replacing: Bool)] = []
    var topicResults: [SkillMarketHost.TopicResult] = [.opened]
    var hires = 0

    init(_ hub: M1FakeHub = M1FakeHub(), texts: SkillTextLibrary = M1.texts) {
        self.hub = hub
        let made = TestDefaults.make("skill-model")
        defaults = made.defaults
        defaultsName = made.name
        let clock = self.clock
        model = SkillMarketModel(texts: texts, defaults: made.defaults, sleep: { await clock.sleep($0) })
        model.host = SkillMarketHost(
            openNewTopic: { [unowned self] profile, text, replacing in
                self.opened.append((profile, text, replacing))
                return self.topicResults.count > 1 ? self.topicResults.removeFirst() : self.topicResults[0]
            },
            openHire: { [unowned self] in self.hires += 1 })
    }

    deinit { TestDefaults.remove(defaultsName) }

    var state: SkillMarketState { model.state }
    var detail: SkillDetailState? { model.state.detail }

    func start() async {
        model.connect(hub, connectionID: "c1")
        await model.settled()
    }

    func send(_ action: SkillMarketAction) async {
        model.send(action)
        await model.settled()
    }

    /// 더 나아갈 일이 없을 때까지 기다린다: 남은 일이 모두 가짜 시계나 붙잡힌 요청에서 멈춰 있다.
    func quiet(sourceLocation: SourceLocation = #_sourceLocation) async {
        let still = await waitUntil { self.model.tasks.count <= self.clock.waiting + self.hub.waiting + self.model.waiters.count }
        #expect(still, "일이 끝나지 않았다", sourceLocation: sourceLocation)
    }

    /// 가짜 시계를 옮긴다(`clock.hold()` 뒤에만 뜻이 있다). 깨울 때마다 그 일이 끝나거나 다시 멈출 때까지 기다린다.
    func advance(_ duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async {
        await quiet(sourceLocation: sourceLocation)
        let target = clock.now + duration
        while clock.wakeNext(until: target) { await quiet(sourceLocation: sourceLocation) }
    }

    /// 검색칸에 쓴다. 기다리는 시간은 흐르지 않는다.
    func type(_ text: String) { model.send(.setBrowseQuery(text)) }

    /// 전체 목록 묶음의 줄.
    var catalogItems: [SkillItem] { model.state.browse.groups.first { $0.id == "catalog" }?.items ?? [] }

    func open(_ identifier: String) async { await send(.select(itemID: M1.hubID(identifier))) }

    /// 가짜 서버가 그 요청을 붙잡고 있을 때까지 기다린다.
    func parked(_ method: String, _ count: Int = 1) async -> Bool {
        await waitUntil { self.hub.waiting(method) >= count }
    }

    func job(_ kind: SkillJob.Kind) -> SkillJob? { model.state.jobs.first { $0.kind == kind } }

    func browseItem(_ identifier: String) -> SkillItem? {
        model.state.browse.groups.flatMap(\.items).first { $0.identifier == identifier }
    }

    func libraryItem(_ name: String) -> SkillItem? {
        model.state.library.groups.flatMap(\.items).first { $0.name == name }
    }

    func key(_ name: String) -> SkillKeyState? { model.state.detail?.keys.first { $0.name == name }?.state }

    /// 화면 값과 저장소 어디에도 그 글이 없는가.
    func leaks(_ marker: String) -> Bool {
        if String(describing: model.state).contains(marker) { return true }
        if hub.calls.joined(separator: "\n").contains(marker) { return true }
        return defaults.dictionaryRepresentation().contains { "\($0.key)=\($0.value)".contains(marker) }
    }
}
