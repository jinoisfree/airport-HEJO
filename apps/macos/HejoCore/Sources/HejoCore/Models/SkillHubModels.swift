import Foundation

// 스킬 장터의 응답 자료형과 요청 규약(계약 1.1절의 선택 표면, 6절 **스킬 준비물과 쉬운 설명**).
// 키의 가린 값(`redacted_value`)과 스킬 파일의 서버 경로(`path`)는 읽지 않는다. 화면과 로그로 갈 길을 없앤다.

/// 스킬 장터에서만 구별하는 실패. 그 밖의 실패는 `HejoError` 그대로 던진다.
public enum SkillHubError: Error, Equatable, Sendable {
    /// 연결한 Hermes에 장터 경로가 없다(404). 스킬 장터만 끈다.
    case marketUnavailable
    /// 플러그인이 예전 판이라 전체 목록·검색어 풀이 경로가 없다(404, Hermes 웹앱에서는 405). 공식 장터는 그대로 쓴다.
    case catalogUnavailable
}

/// 장터 목록·검색 결과의 한 줄.
public struct HubSkill: Decodable, Sendable, Equatable, Identifiable {
    public var identifier: String
    public var name: String
    public var description: String
    public var source: String
    public var trustLevel: String
    public var repo: String?
    public var tags: [String]
    /// 공식 목록에만 있다.
    public var category: String?
    public var id: String { identifier }

    public init(identifier: String, name: String, description: String = "", source: String = "official",
                trustLevel: String = "builtin", repo: String? = nil, tags: [String] = [], category: String? = nil) {
        self.identifier = identifier; self.name = name; self.description = description; self.source = source
        self.trustLevel = trustLevel; self.repo = repo; self.tags = tags; self.category = category
    }

    enum CodingKeys: String, CodingKey {
        case identifier, name, description, source, repo, tags, category
        case trustLevel = "trust_level"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try c.decode(String.self, forKey: .identifier)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        trustLevel = try c.decodeIfPresent(String.self, forKey: .trustLevel) ?? "community"
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        category = try c.decodeIfPresent(String.self, forKey: .category)
    }
}

/// 장터 출처 하나. `searchable`이 거짓이면 따로 검색할 필요가 없다(모든 출처 검색에 이미 들어 있다).
public struct HubSource: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var searchable: Bool
    public var rateLimited: Bool

    public init(id: String, label: String, searchable: Bool = true, rateLimited: Bool = false) {
        self.id = id; self.label = label; self.searchable = searchable; self.rateLimited = rateLimited
    }

    enum CodingKeys: String, CodingKey { case id, label, searchable, rateLimited = "rate_limited" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        searchable = try c.decodeIfPresent(Bool.self, forKey: .searchable) ?? true
        rateLimited = try c.decodeIfPresent(Bool.self, forKey: .rateLimited) ?? false
    }
}

/// 설치 장부의 한 줄. 장부는 식별자 → 이 값이다.
public struct HubInstalledEntry: Decodable, Sendable, Equatable {
    public var name: String?
    public init(name: String?) { self.name = name }
}

public struct HubSourcesState: Decodable, Sendable, Equatable {
    public var sources: [HubSource]
    /// 설치 장부(식별자 → 설치된 이름). 설치·제거 판정의 근거다(핸드오프 4.1절).
    public var installed: [String: HubInstalledEntry]
    public init(sources: [HubSource], installed: [String: HubInstalledEntry]) { self.sources = sources; self.installed = installed }
}

public struct HubSearchResult: Decodable, Sendable, Equatable {
    public var results: [HubSkill]
    public var timedOut: [String]
    public init(results: [HubSkill], timedOut: [String] = []) { self.results = results; self.timedOut = timedOut }
    enum CodingKeys: String, CodingKey { case results, timedOut = "timed_out" }
}

/// 설치 전 미리보기.
public struct HubPreview: Decodable, Sendable, Equatable {
    public var identifier: String
    public var name: String
    public var description: String
    public var source: String
    public var trustLevel: String
    public var repo: String?
    public var skillMD: String
    public var files: [String]

    public init(identifier: String, name: String, description: String = "", source: String = "official", trustLevel: String = "builtin",
                repo: String? = nil, skillMD: String = "", files: [String] = []) {
        self.identifier = identifier; self.name = name; self.description = description; self.source = source
        self.trustLevel = trustLevel; self.repo = repo; self.skillMD = skillMD; self.files = files
    }

    enum CodingKeys: String, CodingKey {
        case identifier, name, description, source, repo, files
        case trustLevel = "trust_level", skillMD = "skill_md"
    }
}

public struct HubFinding: Decodable, Sendable, Equatable {
    public var severity: String
    public var category: String
    public var file: String
    public var line: Int?
    public var description: String
    public init(severity: String, category: String = "", file: String, line: Int? = nil, description: String) {
        self.severity = severity; self.category = category; self.file = file; self.line = line; self.description = description
    }
}

/// 보안 검사 결과. `policy`가 `allow`일 때만 설치할 수 있다.
public struct HubScan: Decodable, Sendable, Equatable {
    public var name: String
    public var identifier: String
    public var trustLevel: String
    /// `safe`·`caution`·`dangerous`.
    public var verdict: String
    /// `allow`·`ask`·`block`.
    public var policy: String
    public var policyReason: String
    public var findings: [HubFinding]
    public var isAllowed: Bool { policy == "allow" }

    public init(name: String, identifier: String, trustLevel: String = "builtin", verdict: String = "safe", policy: String = "allow",
                policyReason: String = "", findings: [HubFinding] = []) {
        self.name = name; self.identifier = identifier; self.trustLevel = trustLevel; self.verdict = verdict
        self.policy = policy; self.policyReason = policyReason; self.findings = findings
    }

    enum CodingKeys: String, CodingKey {
        case name, identifier, verdict, policy, findings
        case trustLevel = "trust_level", policyReason = "policy_reason"
    }
}

/// 시작한 뒤 작업(설치·제거·업데이트). 이름과 pid가 모두 같아야 같은 작업이다.
public struct HubAction: Decodable, Sendable, Equatable {
    public var name: String
    public var pid: Int
    public init(name: String, pid: Int) { self.name = name; self.pid = pid }
}

public struct HubActionStatus: Decodable, Sendable, Equatable {
    public var name: String
    public var running: Bool
    public var exitCode: Int?
    public var pid: Int?
    public var lines: [String]
    public init(name: String, running: Bool, exitCode: Int? = nil, pid: Int? = nil, lines: [String] = []) {
        self.name = name; self.running = running; self.exitCode = exitCode; self.pid = pid; self.lines = lines
    }
    enum CodingKeys: String, CodingKey { case name, running, pid, lines, exitCode = "exit_code" }
}

public struct HubUpdate: Decodable, Sendable, Equatable {
    public var name: String
    public var identifier: String
    public init(name: String, identifier: String) { self.name = name; self.identifier = identifier }
}

/// 직원의 스킬 한 줄(`GET /api/skills`).
public struct InstalledSkill: Decodable, Sendable, Equatable, Identifiable {
    public var name: String
    public var description: String
    public var category: String?
    public var locked: Bool
    public var enabled: Bool
    /// `hub`(장터)·`bundled`(기본 제공)·`external`(다른 폴더)·`agent`(직접 만들었거나 직원이 익힘).
    public var provenance: String
    public var id: String { name }

    public init(name: String, description: String = "", category: String? = nil, locked: Bool = false, enabled: Bool = true, provenance: String = "hub") {
        self.name = name; self.description = description; self.category = category; self.locked = locked
        self.enabled = enabled; self.provenance = provenance
    }
}

/// 키 하나의 있음·없음과 소유(`GET /api/env`). 값은 가린 것도 읽지 않는다.
public struct HubKeyState: Decodable, Sendable, Equatable {
    public var isSet: Bool
    public var category: String
    public var url: String?
    /// 모델 제공자가 쓰는 키(`provider` 또는 `provider_profiles`가 비어 있지 않음).
    public var ownedByProvider: Bool
    /// 메신저 화면이 소유한 키.
    public var channelManaged: Bool

    public init(isSet: Bool, category: String = "skill", url: String? = nil, ownedByProvider: Bool = false, channelManaged: Bool = false) {
        self.isSet = isSet; self.category = category; self.url = url; self.ownedByProvider = ownedByProvider; self.channelManaged = channelManaged
    }

    enum CodingKeys: String, CodingKey {
        case category, url, provider
        case isSet = "is_set", providerProfiles = "provider_profiles", channelManaged = "channel_managed"
    }

    /// 소유를 가르는 항목(`is_set`·`category`·`provider`·`provider_profiles`·`channel_managed`)이 하나라도 없으면 해석 실패다.
    /// 빠진 값을 "소유 아님"으로 짐작하지 않는다(핸드오프 4.2절: 확인하지 못하면 막는다).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isSet = try c.decode(Bool.self, forKey: .isSet)
        category = try c.decode(String.self, forKey: .category)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        channelManaged = try c.decode(Bool.self, forKey: .channelManaged)
        let provider = try c.decode(String.self, forKey: .provider)
        let profiles = try c.nestedUnkeyedContainer(forKey: .providerProfiles)
        ownedByProvider = !provider.isEmpty || !profiles.isAtEnd
    }
}

public struct SkillKeyRequirement: Decodable, Sendable, Equatable {
    public enum Block: String, Decodable, Sendable { case reserved, referenced, unverified }
    public var name: String
    public var prompt: String
    public var help: String?
    public var optional: Bool
    public var blocked: Block?
    public init(name: String, prompt: String = "", help: String? = nil, optional: Bool = false, blocked: Block? = nil) {
        self.name = name; self.prompt = prompt; self.help = help; self.optional = optional; self.blocked = blocked
    }
}

/// 스킬 머리말의 준비물(`POST /skills/requirements`).
public struct SkillRequirements: Decodable, Sendable, Equatable {
    public var keys: [SkillKeyRequirement]
    public var commands: [String]
    public init(keys: [SkillKeyRequirement] = [], commands: [String] = []) { self.keys = keys; self.commands = commands }
}

/// 쉬운 한국어 설명. 앱 묶음(`Resources/Skills/ko-*.json`)과 플러그인 응답이 같은 모양이다.
public struct SkillExplanation: Codable, Sendable, Equatable {
    public var title: String
    public var does: String
    public var uses: [String]
    public var say: String
    public var needs: String
    public init(title: String, does: String, uses: [String], say: String, needs: String) {
        self.title = title; self.does = does; self.uses = uses; self.say = say; self.needs = needs
    }
}

public struct SkillExplainReply: Decodable, Sendable, Equatable {
    public enum Reason: String, Decodable, Sendable { case notPublic = "not_public", unreachable }
    public var explanation: SkillExplanation?
    public var reason: Reason?
    public init(explanation: SkillExplanation? = nil, reason: Reason? = nil) { self.explanation = explanation; self.reason = reason }
}

/// 공식을 뺀 전체 스킬 목록의 한 쪽(`POST /skills/catalog`, 계약 6절 **스킬 전체 목록과 한글 검색**).
public struct SkillCatalogPage: Decodable, Sendable, Equatable {
    public enum State: String, Decodable, Sendable { case ready, preparing, unavailable }
    /// `any`는 낱말 묶음을 모두 만족하는 줄이 없어 하나라도 맞는 줄을 찾은 것이다.
    public enum Match: String, Decodable, Sendable { case all, any }
    public var state: State
    public var refreshing: Bool
    public var generatedAt: String?
    public var items: [HubSkill]
    /// 조건에 맞는 전체 수(이 쪽의 줄 수가 아니다). 공식은 들어 있지 않다.
    public var total: Int
    public var next: String?
    public var match: Match?
    /// 검색과 관계없는 출처별 전체 수.
    public var sources: [SkillCatalogSource]

    public init(state: State = .ready, refreshing: Bool = false, generatedAt: String? = nil, items: [HubSkill] = [], total: Int = 0,
                next: String? = nil, match: Match? = nil, sources: [SkillCatalogSource] = []) {
        self.state = state; self.refreshing = refreshing; self.generatedAt = generatedAt; self.items = items
        self.total = total; self.next = next; self.match = match; self.sources = sources
    }

    enum CodingKeys: String, CodingKey {
        case state, refreshing, items, total, next, match, sources
        case generatedAt = "generated_at"
    }
}

public struct SkillCatalogSource: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var count: Int
    public init(id: String, count: Int) { self.id = id; self.count = count }
}

/// 말하듯 쓴 검색어를 푼 낱말 묶음(`POST /skills/terms`). 묶음의 첫 낱말은 사용자가 쓴 말이다.
public struct SkillTerms: Decodable, Sendable, Equatable {
    public enum Origin: String, Decodable, Sendable { case words, saved, ai }
    public var groups: [[String]]
    public var origin: Origin
    /// 거짓이면 풀지 못한 한글 낱말이 남아 있다(`generate: true`로 AI에 물을 수 있다).
    public var complete: Bool
    public init(groups: [[String]], origin: Origin = .words, complete: Bool = true) {
        self.groups = groups; self.origin = origin; self.complete = complete
    }
}

/// 스킬 장터가 쓰는 요청 전부. `profile`은 언제나 고른 직원이다. 실제 구현은 `SkillHubClient` 하나이고 시험은 가짜를 넣는다.
public protocol SkillHubService: Sendable {
    /// 404면 `SkillHubError.marketUnavailable`(모르는 직원의 404는 그대로 던진다).
    func officialSkills(profile: String) async throws -> [HubSkill]
    func sources(profile: String) async throws -> HubSourcesState
    /// 제한 40초.
    func search(query: String, source: String, profile: String) async throws -> HubSearchResult
    func preview(identifier: String, profile: String) async throws -> HubPreview
    /// 제한 90초.
    func scan(identifier: String, profile: String) async throws -> HubScan
    func install(identifier: String, profile: String) async throws -> HubAction
    func uninstall(name: String, profile: String) async throws -> HubAction
    func updateAll(profile: String) async throws -> HubAction
    func updates(profile: String) async throws -> [HubUpdate]
    func actionStatus(name: String) async throws -> HubActionStatus
    func installedSkills(profile: String) async throws -> [InstalledSkill]
    func setLocked(name: String, locked: Bool, profile: String) async throws
    /// 그 이름의 스킬이 없다고 Hermes가 확인한 404일 때만 `nil`. 직원이 없거나 경로가 없는 404는 던진다(없음으로 오해하면 덮어쓴다).
    func content(name: String, profile: String) async throws -> String?
    func updateContent(name: String, content: String, profile: String) async throws
    func createSkill(name: String, content: String, category: String?, profile: String) async throws
    func keys(profile: String) async throws -> [String: HubKeyState]
    /// 메신저가 쓰는 키 이름.
    func messagingKeyNames(profile: String) async throws -> Set<String>
    /// 비어 있는 새 키 저장(`PUT /api/env`). 던지는 오류의 글에 `value`가 들어 있으면 가린다.
    func saveKey(name: String, value: String, profile: String) async throws
    func requirements(agent: String, skillMD: String) async throws -> SkillRequirements
    func explain(identifier: String, name: String, generate: Bool) async throws -> SkillExplainReply
    /// 공식을 뺀 전체 목록. 예전 플러그인이면 `SkillHubError.catalogUnavailable`.
    func catalog(groups: [[String]], source: String?, cursor: String?, limit: Int) async throws -> SkillCatalogPage
    /// 검색어 풀이. `generate`면 AI를 부를 수 있어 제한 40초. 예전 플러그인이면 `SkillHubError.catalogUnavailable`.
    func terms(query: String, generate: Bool) async throws -> SkillTerms
    func agents() async throws -> [AgentSummary]
    func agentConfig(profile: String) async throws -> AgentConfig
    func setSkill(profile: String, name: String, enabled: Bool) async throws -> AgentSkill
    func setToolset(profile: String, name: String, enabled: Bool) async throws -> AgentToolset
}
