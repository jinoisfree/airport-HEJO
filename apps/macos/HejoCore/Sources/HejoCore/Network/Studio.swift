import Foundation
import CryptoKit

public struct StudioPackage: Codable, Sendable, Hashable {
    public let kind, name, version, description: String
    public let features, dependencies: [String]
    public let service: String
    public let scopes: [String]
    public let sha256, commit: String
}
public struct StudioGrant: Codable, Sendable, Hashable {
    public let kind, name, version: String
    public let previous: String?

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        try values.encode(name, forKey: .name)
        try values.encode(version, forKey: .version)
        try values.encode(previous, forKey: .previous)
    }
}
public struct StudioConnection: Codable, Sendable, Hashable {
    public let service: String
    public let scopes: [String]
}
public struct StudioList<Item: Codable & Sendable>: Codable, Sendable {
    public let items: [Item]
    public let revision: Int
}

extension PluginClient {
    /// 서버 주소나 로그인 자격을 키체인 항목 이름에 노출하지 않는다.
    public var studioServerID: String {
        let url = core.baseURL
        let scope = [url.scheme?.lowercased(), url.host?.lowercased(), url.port.map(String.init), url.path]
            .map { $0 ?? "" }.joined(separator: "\u{0}")
        return Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }

    private struct Catalog: Decodable { let items: [StudioPackage] }
    public func studioPackages() async throws -> [StudioPackage] {
        try await core.getJSON(Catalog.self, path: "/studio/packages").items
    }
    public func registerStudioPackage(_ package: StudioPackage) async throws -> [StudioPackage] {
        try await core.sendJSON(Catalog.self, method: "POST", path: "/studio/packages", body: package).items
    }
    private func studioPath(_ profile: String, _ endpoint: String) -> String {
        "/agents/" + pathSegment(profile) + "/studio/" + endpoint
    }
    public func studioGrants(profile: String) async throws -> StudioList<StudioGrant> {
        try await core.getJSON(StudioList<StudioGrant>.self, path: studioPath(profile, "grants"))
    }
    /// 서명에 쓸 일회 번호와 등록된 기기를 받는다. 등록됐는지도 이 응답으로 확인한다.
    public func studioConsent() async throws -> StudioConsentTicket {
        struct Body: Encodable {}
        return try await core.sendJSON(StudioConsentTicket.self, method: "POST", path: "/studio/consent", body: Body())
    }
    /// consent는 같은 인자로 만든 `StudioConsent.Body.grant`의 서명이다. 없거나 맞지 않으면 서버가 403으로 거절한다.
    public func changeStudioGrant(profile: String, package: StudioPackage, action: String, revision: Int,
                                  consent: StudioConsentProof?) async throws -> StudioList<StudioGrant> {
        struct Body: Encodable { let kind, name, version, action: String; let revision: Int; let consent: StudioConsentProof? }
        return try await core.sendJSON(StudioList<StudioGrant>.self, method: "PUT", path: studioPath(profile, "grants"),
            body: Body(kind: package.kind, name: package.name, version: package.version, action: action, revision: revision,
                       consent: consent))
    }
    public func studioConnections(profile: String) async throws -> StudioList<StudioConnection> {
        try await core.getJSON(StudioList<StudioConnection>.self, path: studioPath(profile, "connections"))
    }
    /// scopes가 nil이면 해제다. consent는 같은 인자로 만든 `StudioConsent.Body.connection`(해제는 `disconnection`)의 서명이다.
    public func changeStudioConnection(profile: String, service: String, scopes: [String]?, revision: Int,
                                       consent: StudioConsentProof?) async throws -> StudioList<StudioConnection> {
        struct Body: Encodable { let service: String; let scopes: [String]?; let revision: Int; let consent: StudioConsentProof? }
        return try await core.sendJSON(StudioList<StudioConnection>.self, method: scopes == nil ? "DELETE" : "PUT",
            path: studioPath(profile, "connections"),
            body: Body(service: service, scopes: scopes, revision: revision, consent: consent))
    }
    /// 서버가 모델 목록을 Paseo에서 새로 읽는다(최대 60초). 그 답을 기다린다.
    static let studioDefaultsTimeout: TimeInterval = 60
    /// choices면 고를 수 있는 모델 목록까지 읽는다. 몇 초 걸릴 수 있어 고르는 화면만 쓴다.
    public func studioDefaults(choices: Bool = false) async throws -> StudioDevDefaults {
        try await core.getJSON(StudioDevDefaults.self, path: "/studio/defaults", query: choices ? [("choices", "true")] : [],
                               timeout: choices ? Self.studioDefaultsTimeout : HTTPCore.requestTimeout)
    }
    /// 읽어 둔 기본값(`current`)에서 `values`로 바꾼다. 달라진 항목만 보내고 새 전체 값을 받는다.
    /// 그사이 바뀌었으면 409, 쓸 수 없는 값이면 400, 모델 목록을 읽지 못하면 503이고 어느 쪽도 저장되지 않는다.
    public func changeStudioDefaults(from current: StudioDevDefaults,
                                     to values: StudioDevDefaults.Values) async throws -> StudioDevDefaults {
        struct Body: Encodable { let revision: Int; let values: StudioDevDefaultsChange }
        return try await core.sendJSON(StudioDevDefaults.self, method: "PUT", path: "/studio/defaults",
            body: Body(revision: current.revision, values: StudioDevDefaultsChange(before: current.values, after: values)),
            timeout: Self.studioDefaultsTimeout)
    }
}

// MARK: - 개발 작업 (/studio/jobs)

public struct StudioDevModel: Codable, Sendable, Hashable, Identifiable {
    public struct Reasoning: Codable, Sendable, Hashable, Identifiable {
        public let id, label: String
        public init(id: String, label: String) { self.id = id; self.label = label }
    }
    public let id, label: String
    public let reasoning: [Reasoning]
    public let defaultReasoning: String?
    enum CodingKeys: String, CodingKey { case id, label, reasoning; case defaultReasoning = "default_reasoning" }
    public init(id: String, label: String, reasoning: [Reasoning], defaultReasoning: String?) {
        self.id = id; self.label = label; self.reasoning = reasoning; self.defaultReasoning = defaultReasoning
    }
}
public struct StudioDevUsage: Codable, Sendable, Hashable {
    public let used, max: Int
    public init(used: Int, max: Int) { self.used = used; self.max = max }
    /// 분모가 0이거나 값이 범위를 벗어나면 비율을 만들지 않는다.
    public var fraction: Double? { max > 0 && used >= 0 && used <= max ? Double(used) / Double(max) : nil }
}

/// 해당 작업의 주 실행에서 관측한 제공자·모델·추론. job.model, job.reasoning 및 흐름의 선택과 별개다.
public struct StudioDevExecution: Codable, Sendable, Hashable {
    public let provider, model: String
    public let reasoning: String?
    public let source: String

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(provider, forKey: .provider)
        try values.encode(model, forKey: .model)
        try values.encode(reasoning, forKey: .reasoning)
        try values.encode(source, forKey: .source)
    }
}

/// 제품의 구독 한도. job.usage의 문맥 토큰 사용량과 별개다.
public struct StudioDevUsageGauge: Codable, Sendable, Hashable {
    private static let freshnessWindow: TimeInterval = 300  // 서버가 따르는 Paseo 기본 보고서 캐시 시간
    public let product: String
    public let remainingPercent: Double
    public let observedAt, resetsAt: String

    enum CodingKeys: String, CodingKey {
        case product, remainingPercent = "remaining_percent", observedAt = "observed_at", resetsAt = "resets_at"
    }

    /// 읽은 뒤 화면에 계속 남아 있더라도 유효하지 않거나 초기화된 창의 수치는 표시하지 않는다.
    public func canDisplay(at date: Date) -> Bool {
        guard !product.isEmpty, (0...100).contains(remainingPercent),
              let observed = Timestamp.date(from: observedAt), let resets = Timestamp.date(from: resetsAt) else { return false }
        return (0...Self.freshnessWindow).contains(date.timeIntervalSince(observed)) && date < resets
    }
}

/// 주제의 세션 탭 하나(계약 job.tabs). id는 세션 식별자이고 main은 주 세션(개발 흐름의 계획 대화)이다.
public struct StudioDevTab: Codable, Sendable, Hashable, Identifiable {
    public let id, title: String
    public let main: Bool
    /// queued, running, waiting, failed, unknown.
    public let state: String
    /// 그 세션이 기다리는 질문·권한 요청 수.
    public let pending: Int
    public init(id: String, title: String, main: Bool, state: String, pending: Int) {
        self.id = id; self.title = title; self.main = main; self.state = state; self.pending = pending
    }
    public var isRunning: Bool { state == "running" || state == "queued" }
}
public struct StudioDevJob: Codable, Sendable, Hashable, Identifiable {
    public let jobID, requestID: String
    /// 개정이 없는 조회도 요청 순서로 비교한다. 명령에는 유효한 개정 0을 지어내지 않는다.
    public let reportedRevision: Int?
    public var revision: Int { reportedRevision ?? -1 }
    public let developer, beneficiary, target, title, preview, state: String
    public let busy, completed: Bool
    /// 푸시할 것 없이 끝난 lead 작업인지(`state`는 그대로다). 서버는 끝났을 때만 싣고, 없으면 거짓이다.
    public let finished: Bool
    /// 작업의 최종 커밋이 원격에 있는 것을 서버가 확인했는지(계약 6절 **푸시 완료**). 화면이 푸시 완료를 말하는 근거는 이것 하나다.
    /// 서버는 확인했을 때만 싣고, 없으면 거짓이다.
    public let pushed: Bool
    public let capabilities: [String]
    public let model, reasoning: String?
    public let models: [StudioDevModel]
    public let usage: StudioDevUsage?
    public let execution: StudioDevExecution?
    public let usageGauge: StudioDevUsageGauge?
    public let session, workflow: String?
    /// develop(개발 세션) 또는 chat(개발 준비가 안 된 동안의 일반 대화). 이전 서버 응답에 없으면 develop이다.
    public let mode: String
    /// chat이면 연결된 일반 주제 id, develop이면 nil.
    public let topicID: String?
    /// approve(사용자 승인) 또는 auto(자동 허용). 이전 서버 응답에 없으면 approve다.
    public let access: String
    /// 격리 개발의 파일 범위. 이전 서버 응답에 없으면 none이다.
    public let scope: StudioDevScope
    /// paseo(Paseo 세션 그대로), isolated(이전 격리 실행), chat 작업은 nil. 이전 서버 응답의 develop 작업은 isolated다.
    public let runtime: String?
    /// 그 서버 Paseo의 개발 흐름(role-workflow) 상태. 플러그인이 없거나 등록 전이면 nil.
    public let flow: StudioDevFlow?
    /// 플러그인이 없어 일반 Paseo 채팅으로 진행할 때의 한 줄 안내.
    public let flowNote: String?
    /// 세션이 사용자 응답을 기다리는 요청(질문 도구·권한).
    public let questions: [StudioDevQuestionRequest]
    /// lead 작업의 개발팀장. 다른 작업은 nil.
    public let lead: StudioDevLead?
    /// 사용자 결정이 필요한 것: start, question, review, push 또는 nil.
    public let attention: String?
    /// 팀장 제안(grant 등록·부여, trial 시험 과제).
    public let proposals: [StudioDevProposal]
    /// 보관 여부. 응답에 필드가 없으면(이전 서버) nil이다.
    public let archived: Bool?
    /// 주제의 세션 탭. 응답에 필드가 없으면(이전 서버) nil이다.
    public let tabs: [StudioDevTab]?
    public let updatedAt: String
    public var id: String { jobID }
    public var isArchived: Bool { archived == true }
    public var isChat: Bool { mode == "chat" }
    public var isPaseo: Bool { runtime == "paseo" }
    public var isLead: Bool { mode == "lead" }
    public func can(_ command: String) -> Bool { capabilities.contains(command) }
    enum CodingKeys: String, CodingKey {
        case jobID = "job_id", requestID = "request_id", revision, developer, beneficiary, target, title, preview, state
        case busy, completed, finished, pushed, capabilities, model, reasoning, models, usage, session, workflow, mode
        case execution, usageGauge = "usage_gauge"
        case topicID = "topic_id", access, scope, runtime, flow, flowNote = "flow_note", questions, lead, attention, proposals
        case archived, tabs
        case updatedAt = "updated_at"
    }
    public init(from decoder: Decoder) throws {
        let v = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try v.decode(String.self, forKey: .jobID); requestID = try v.decode(String.self, forKey: .requestID)
        reportedRevision = try v.decodeIfPresent(Int.self, forKey: .revision)
        developer = try v.decode(String.self, forKey: .developer); beneficiary = try v.decode(String.self, forKey: .beneficiary)
        target = try v.decode(String.self, forKey: .target); title = try v.decode(String.self, forKey: .title)
        preview = try v.decode(String.self, forKey: .preview); state = try v.decode(String.self, forKey: .state)
        busy = try v.decode(Bool.self, forKey: .busy); completed = try v.decode(Bool.self, forKey: .completed)
        finished = try v.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        pushed = try v.decodeIfPresent(Bool.self, forKey: .pushed) ?? false
        capabilities = try v.decode([String].self, forKey: .capabilities)
        model = try v.decodeIfPresent(String.self, forKey: .model); reasoning = try v.decodeIfPresent(String.self, forKey: .reasoning)
        models = try v.decode([StudioDevModel].self, forKey: .models)
        usage = try v.decodeIfPresent(StudioDevUsage.self, forKey: .usage)
        execution = try? v.decode(StudioDevExecution.self, forKey: .execution)
        usageGauge = try? v.decode(StudioDevUsageGauge.self, forKey: .usageGauge)
        session = try v.decodeIfPresent(String.self, forKey: .session); workflow = try v.decodeIfPresent(String.self, forKey: .workflow)
        mode = try v.decodeIfPresent(String.self, forKey: .mode) ?? "develop"
        topicID = try v.decodeIfPresent(String.self, forKey: .topicID)
        access = try v.decodeIfPresent(String.self, forKey: .access) ?? "approve"
        scope = try v.decodeIfPresent(StudioDevScope.self, forKey: .scope) ?? .none
        if v.contains(.runtime) { runtime = try v.decodeIfPresent(String.self, forKey: .runtime) }
        else { runtime = mode == "chat" ? nil : "isolated" }
        flow = try v.decodeIfPresent(StudioDevFlow.self, forKey: .flow)
        flowNote = try v.decodeIfPresent(String.self, forKey: .flowNote)
        questions = try v.decodeIfPresent([StudioDevQuestionRequest].self, forKey: .questions) ?? []
        lead = try v.decodeIfPresent(StudioDevLead.self, forKey: .lead)
        attention = try v.decodeIfPresent(String.self, forKey: .attention)
        proposals = try v.decodeIfPresent([StudioDevProposal].self, forKey: .proposals) ?? []
        archived = try v.decodeIfPresent(Bool.self, forKey: .archived)
        tabs = try v.decodeIfPresent([StudioDevTab].self, forKey: .tabs)
        updatedAt = try v.decode(String.self, forKey: .updatedAt)
    }
    /// 계약은 값이 없는 칸을 null로 싣는다. 생략하지 않는다.
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(jobID, forKey: .jobID); try v.encode(requestID, forKey: .requestID)
        try v.encodeIfPresent(reportedRevision, forKey: .revision)
        try v.encode(developer, forKey: .developer); try v.encode(beneficiary, forKey: .beneficiary); try v.encode(target, forKey: .target)
        try v.encode(title, forKey: .title); try v.encode(preview, forKey: .preview); try v.encode(state, forKey: .state)
        try v.encode(busy, forKey: .busy); try v.encode(completed, forKey: .completed); try v.encode(capabilities, forKey: .capabilities)
        try v.encode(model, forKey: .model); try v.encode(reasoning, forKey: .reasoning); try v.encode(models, forKey: .models)
        try v.encode(usage, forKey: .usage); try v.encode(session, forKey: .session); try v.encode(workflow, forKey: .workflow)
        try v.encode(mode, forKey: .mode); try v.encode(topicID, forKey: .topicID)
        try v.encode(access, forKey: .access); try v.encode(scope, forKey: .scope)
        try v.encode(runtime, forKey: .runtime); try v.encode(flow, forKey: .flow); try v.encode(flowNote, forKey: .flowNote)
        try v.encode(questions, forKey: .questions); try v.encode(lead, forKey: .lead)
        try v.encode(attention, forKey: .attention); try v.encode(proposals, forKey: .proposals)
        // 이전 서버 응답에는 없는 칸이라 값이 있을 때만 싣는다.
        try v.encodeIfPresent(archived, forKey: .archived); try v.encodeIfPresent(tabs, forKey: .tabs)
        try v.encodeIfPresent(execution, forKey: .execution); try v.encodeIfPresent(usageGauge, forKey: .usageGauge)
        if finished { try v.encode(true, forKey: .finished) }
        if pushed { try v.encode(true, forKey: .pushed) }
        try v.encode(updatedAt, forKey: .updatedAt)
    }
}

// MARK: - 개발팀장(계약 "개발팀장과 외주" 문단)

public struct StudioDevLead: Codable, Sendable, Hashable {
    public let profile, displayName: String
    enum CodingKeys: String, CodingKey { case profile, displayName = "display_name" }
    public init(profile: String, displayName: String) { self.profile = profile; self.displayName = displayName }
}
/// kind는 grant 또는 trial, state는 open, accepted, dismissed.
public struct StudioDevProposal: Codable, Sendable, Hashable, Identifiable {
    public let id, kind, state, title: String
    public let data: [String: JSONValue]
    public var isOpen: Bool { state == "open" }
}

// MARK: - 개발 기본값(계약 "개발 기본값" 문단)

/// 서버마다 하나인 개발 기본값. 설정 칸과 시작 카드의 처음 값이 쓴다.
public struct StudioDevDefaults: Codable, Sendable, Hashable {
    /// 계획 모델. 제공자는 Claude로 고정이라 싣지 않는다.
    public struct Plan: Codable, Sendable, Hashable {
        public let model: String
        public let thinking: String?
        public init(model: String, thinking: String?) { self.model = model; self.thinking = thinking }
        public func encode(to encoder: Encoder) throws {
            var v = encoder.container(keyedBy: CodingKeys.self)
            try v.encode(model, forKey: .model); try v.encode(thinking, forKey: .thinking)
        }
    }
    public struct Values: Codable, Sendable, Hashable {
        /// solo, parallel, cross.
        public var method: String
        /// cross일 때 single 또는 parallel, 아니면 nil.
        public var build: String?
        public var plan: Plan
        /// solo는 쓰지 않지만 값은 남아 있다.
        public var implement: StudioDevWorker
        /// nil은 검증 끔이다.
        public var review: StudioDevWorker?
        enum CodingKeys: String, CodingKey { case method, build, plan, implement, review }
        public init(method: String, build: String?, plan: Plan, implement: StudioDevWorker, review: StudioDevWorker?) {
            self.method = method; self.build = build; self.plan = plan; self.implement = implement; self.review = review
        }
        public func encode(to encoder: Encoder) throws {
            var v = encoder.container(keyedBy: CodingKeys.self)
            try v.encode(method, forKey: .method); try v.encode(build, forKey: .build); try v.encode(plan, forKey: .plan)
            try v.encode(implement, forKey: .implement); try v.encode(review, forKey: .review)
        }
    }
    /// 한 제공자의 실제 모델 목록. 읽지 못했으면 목록이 비고 error에 까닭이 있다.
    public struct Choice: Codable, Sendable, Hashable {
        public let provider: String
        public let models: [StudioDevFlowModel]
        public let error: String?
        public func encode(to encoder: Encoder) throws {
            var v = encoder.container(keyedBy: CodingKeys.self)
            try v.encode(provider, forKey: .provider); try v.encode(models, forKey: .models); try v.encode(error, forKey: .error)
        }
    }
    public let values: Values
    public let revision: Int
    /// `studioDefaults(choices: true)`로 읽었을 때만 있다.
    public let choices: [Choice]?
    public init(values: Values, revision: Int, choices: [Choice]? = nil) {
        self.values = values; self.revision = revision; self.choices = choices
    }
}
/// 바꾸는 요청의 `values`. 달라진 항목만 싣는다: 없앤 build·review는 null이고, 그대로인 항목은 키가 없다.
private struct StudioDevDefaultsChange: Encodable {
    let before, after: StudioDevDefaults.Values
    func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: StudioDevDefaults.Values.CodingKeys.self)
        if after.method != before.method { try v.encode(after.method, forKey: .method) }
        if after.build != before.build { try v.encode(after.build, forKey: .build) }
        if after.plan != before.plan { try v.encode(after.plan, forKey: .plan) }
        if after.implement != before.implement { try v.encode(after.implement, forKey: .implement) }
        if after.review != before.review { try v.encode(after.review, forKey: .review) }
    }
}

// MARK: - Paseo 개발 흐름(계약 "Paseo 개발 흐름" 문단). 값은 플러그인 상태를 옮긴 것이고 앱은 모르는 값을 무시한다.

/// 구현·검토 모델 선택. provider는 claude 또는 codex.
public struct StudioDevWorker: Codable, Sendable, Hashable {
    public let provider, model: String
    public let thinking: String?
    public init(provider: String, model: String, thinking: String?) { self.provider = provider; self.model = model; self.thinking = thinking }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(provider, forKey: .provider); try v.encode(model, forKey: .model); try v.encode(thinking, forKey: .thinking)
    }
}
/// 개발 시작 화면의 선택. method는 solo, parallel, cross. build는 교차개발에서만 single 또는 parallel.
public struct StudioDevFlowChoice: Codable, Sendable, Hashable {
    public let method: String
    public let build: String?
    public let model, review: StudioDevWorker?
    public let placement: String
    public init(method: String, build: String?, model: StudioDevWorker?, review: StudioDevWorker?, placement: String) {
        self.method = method; self.build = build; self.model = model; self.review = review; self.placement = placement
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(method, forKey: .method); try v.encode(build, forKey: .build); try v.encode(model, forKey: .model)
        try v.encode(review, forKey: .review); try v.encode(placement, forKey: .placement)
    }
}
public struct StudioDevFlowStart: Codable, Sendable, Hashable {
    public let scope: String
    /// 지금 시작할 수 없는 이유(비어 있으면 바로 시작 가능).
    public let wait: [String]
    public let choice: StudioDevFlowChoice?
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(scope, forKey: .scope); try v.encode(wait, forKey: .wait); try v.encode(choice, forKey: .choice)
    }
}
/// 실행 담당(selection)·계획 검토(review_selection) 선택 진행. enabled는 검토 선택에만 있다.
public struct StudioDevFlowSelection: Codable, Sendable, Hashable {
    public let stage: String
    public let provider, model, thinking, error: String?
    public let enabled: Bool?
}
public struct StudioDevFlowHeld: Codable, Sendable, Hashable {
    public let id: Int
    public let summary: String
}
public struct StudioDevFlowPlanReview: Codable, Sendable, Hashable {
    public let stage: String
    public let round, maxRounds: Int
    public let verdict, outcome, error: String?
    enum CodingKeys: String, CodingKey { case stage, round, maxRounds = "max_rounds", verdict, outcome, error }
}
public struct StudioDevFlowFollowUp: Codable, Sendable, Hashable {
    public let generation: Int
    public let stage: String
    public let round, maxRounds: Int
    public let hash, reason, action: String
    public let step: Int
    public let steps: [String]
    public let waiting, skippable, renewable, blockedVerdict: Bool
    enum CodingKeys: String, CodingKey {
        case generation, stage, round, maxRounds = "max_rounds", hash, reason, action, step, steps, waiting, skippable, renewable
        case blockedVerdict = "blocked_verdict"
    }
    public init(from decoder: Decoder) throws {
        let v = try decoder.container(keyedBy: CodingKeys.self)
        generation = try v.decode(Int.self, forKey: .generation); stage = try v.decode(String.self, forKey: .stage)
        round = try v.decodeIfPresent(Int.self, forKey: .round) ?? 0; maxRounds = try v.decodeIfPresent(Int.self, forKey: .maxRounds) ?? 0
        hash = try v.decodeIfPresent(String.self, forKey: .hash) ?? ""; reason = try v.decodeIfPresent(String.self, forKey: .reason) ?? ""
        action = try v.decodeIfPresent(String.self, forKey: .action) ?? ""; step = try v.decodeIfPresent(Int.self, forKey: .step) ?? 0
        steps = try v.decodeIfPresent([String].self, forKey: .steps) ?? []
        waiting = try v.decodeIfPresent(Bool.self, forKey: .waiting) ?? false
        skippable = try v.decodeIfPresent(Bool.self, forKey: .skippable) ?? false
        renewable = try v.decodeIfPresent(Bool.self, forKey: .renewable) ?? false
        blockedVerdict = try v.decodeIfPresent(Bool.self, forKey: .blockedVerdict) ?? false
    }
}
public struct StudioDevFlow: Codable, Sendable, Hashable {
    public let workflowID: String
    public let contract: Int
    /// undecided, general, federated
    public let mode: String
    /// solo, parallel, cross 또는 nil
    public let method: String?
    public let phase, status, progress, detail: String
    public let brainstorm, federationAvailable: Bool
    public let start: StudioDevFlowStart
    public let selection: StudioDevFlowSelection?
    public let held: StudioDevFlowHeld?
    public let planReview: StudioDevFlowPlanReview?
    public let reviewSelection: StudioDevFlowSelection?
    public let followUp: StudioDevFlowFollowUp?
    public let pushState: String?
    /// 아직 개발 방식을 고르지 않아 시작 카드가 살아 있다.
    public var awaitsStart: Bool { mode == "undecided" && !brainstorm && start.choice == nil }
    enum CodingKeys: String, CodingKey {
        case workflowID = "workflow_id", contract, mode, method, phase, status, progress, detail, brainstorm
        case federationAvailable = "federation_available", start, selection, held, planReview = "plan_review"
        case reviewSelection = "review_selection", followUp = "follow_up", pushState = "push_state"
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(workflowID, forKey: .workflowID); try v.encode(contract, forKey: .contract); try v.encode(mode, forKey: .mode)
        try v.encode(method, forKey: .method); try v.encode(phase, forKey: .phase); try v.encode(status, forKey: .status)
        try v.encode(progress, forKey: .progress); try v.encode(detail, forKey: .detail); try v.encode(brainstorm, forKey: .brainstorm)
        try v.encode(federationAvailable, forKey: .federationAvailable); try v.encode(start, forKey: .start)
        try v.encode(selection, forKey: .selection); try v.encode(held, forKey: .held); try v.encode(planReview, forKey: .planReview)
        try v.encode(reviewSelection, forKey: .reviewSelection); try v.encode(followUp, forKey: .followUp)
        try v.encode(pushState, forKey: .pushState)
    }
}
/// 타임라인의 플러그인 카드. kind는 mode-picker, executor-picker, placement-picker, follow-up-wait, push-approval,
/// general-agent, executor-coordination, report, unknown.
public struct StudioDevCard: Codable, Sendable, Hashable {
    public let kind, id: String
    public let data: [String: JSONValue]
    public init(kind: String, id: String, data: [String: JSONValue]) { self.kind = kind; self.id = id; self.data = data }
}
public struct StudioDevQuestionOption: Codable, Sendable, Hashable {
    public let label: String
    public let description: String?
}
public struct StudioDevQuestion: Codable, Sendable, Hashable {
    public let question: String
    public let header: String?
    public let multiSelect: Bool
    public let options: [StudioDevQuestionOption]
    enum CodingKeys: String, CodingKey { case question, header, multiSelect = "multi_select", options }
}
public struct StudioDevQuestionAction: Codable, Sendable, Hashable {
    public let id, label, behavior: String
}
/// kind는 question, tool, plan, mode, other.
public struct StudioDevQuestionRequest: Codable, Sendable, Hashable, Identifiable {
    public let id, kind: String
    public let title: String?
    public let questions: [StudioDevQuestion]
    public let actions: [StudioDevQuestionAction]
}
public struct StudioDevFlowResult: Codable, Sendable, Hashable {
    public let ok: Bool
    public let detail: String
}
public struct StudioDevFlowThinking: Codable, Sendable, Hashable {
    public let id, label: String
    public let isDefault: Bool
    enum CodingKeys: String, CodingKey { case id, label, isDefault = "is_default" }
}
public struct StudioDevFlowModel: Codable, Sendable, Hashable, Identifiable {
    public let id, label: String
    public let isDefault: Bool
    public let thinking: [StudioDevFlowThinking]
    enum CodingKeys: String, CodingKey { case id, label, isDefault = "is_default", thinking }
}
public struct StudioDevReviewProvider: Codable, Sendable, Hashable {
    public let provider, mode: String
    public let reason: String?
    public let models: [StudioDevFlowModel]
}
/// flow_options 응답. what models면 models·error, review_options면 providers.
public struct StudioDevFlowOptions: Codable, Sendable, Hashable {
    public let models: [StudioDevFlowModel]?
    public let error: String?
    public let providers: [StudioDevReviewProvider]?
    /// models 응답은 error를 null로라도 싣고, review_options 응답은 providers만 싣는다.
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        if let models { try v.encode(models, forKey: .models); try v.encode(error, forKey: .error) }
        try v.encodeIfPresent(providers, forKey: .providers)
    }
}
/// 격리 개발의 파일 범위. state는 none, proposed, approved. problem은 확정할 수 없는 이유 코드.
public struct StudioDevScope: Codable, Sendable, Hashable {
    public let state: String
    public let files: [String]
    public let reason, generation, proposalSHA256, problem: String?
    public static let none = StudioDevScope(state: "none", files: [], reason: nil, generation: nil, proposalSHA256: nil, problem: nil)
    public var isApproved: Bool { state == "approved" && generation != nil }
    public var awaitsApproval: Bool { state == "proposed" && proposalSHA256 != nil && problem == nil }
    enum CodingKeys: String, CodingKey { case state, files, reason, generation, proposalSHA256 = "proposal_sha256", problem }
    public init(state: String, files: [String], reason: String?, generation: String?, proposalSHA256: String?, problem: String?) {
        self.state = state; self.files = files; self.reason = reason; self.generation = generation
        self.proposalSHA256 = proposalSHA256; self.problem = problem
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(state, forKey: .state); try v.encode(files, forKey: .files); try v.encode(reason, forKey: .reason)
        try v.encode(generation, forKey: .generation); try v.encode(proposalSHA256, forKey: .proposalSHA256)
        try v.encode(problem, forKey: .problem)
    }
}
/// seed·apply가 주고받는 파일 하나. content는 UTF-8 본문이다.
public struct StudioDevFile: Codable, Sendable, Hashable {
    public let path, sha256, content: String
    public init(path: String, sha256: String, content: String) { self.path = path; self.sha256 = sha256; self.content = content }
}
public struct StudioDevSeed: Codable, Sendable, Hashable {
    public let generation: String
    public let files: [StudioDevFile]
}
public struct StudioDevApplied: Codable, Sendable { public let job: StudioDevJob; public let commit: String }
/// 개발 준비 상태. state는 paseo_missing, daemon_stopped, paseo_denied, paseo_unsupported, provider_missing,
/// isolation_unavailable, targets_missing, ready 중 하나다. guideURL은 서버가 준 공식 안내 주소만 쓴다.
public struct StudioDevReadiness: Codable, Sendable, Hashable {
    public let state, message: String
    public let guideURL: String?
    public var isReady: Bool { state == "ready" }
    enum CodingKeys: String, CodingKey { case state, message, guideURL = "guide_url" }
    public init(state: String, message: String, guideURL: String?) {
        self.state = state; self.message = message; self.guideURL = guideURL
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(state, forKey: .state); try v.encode(message, forKey: .message); try v.encode(guideURL, forKey: .guideURL)
    }
}
/// list 응답 전체. readiness가 없는 이전 서버 응답이면 nil이다.
public struct StudioDevCatalog: Sendable {
    public let jobs: [StudioDevJob]
    public let models: [StudioDevModel]
    public let readiness: StudioDevReadiness?
    /// 지정된 개발팀장. 이전 서버 응답이거나 없으면 nil.
    public let lead: StudioDevLead?
    public init(jobs: [StudioDevJob], models: [StudioDevModel], readiness: StudioDevReadiness?, lead: StudioDevLead? = nil) {
        self.jobs = jobs; self.models = models; self.readiness = readiness; self.lead = lead
    }
}
/// 개발실 사진 보내기(계약 **개발실 사진**): create·message·tab_create의 images 항목 하나.
public struct StudioDevImageUpload: Codable, Sendable, Hashable {
    public let mime: String
    public let data: Data
    enum CodingKeys: String, CodingKey { case mime, data = "data_base64" }
    public init(mime: String, data: Data) { self.mime = mime; self.data = data }
    public init(from decoder: Decoder) throws {
        let v = try decoder.container(keyedBy: CodingKeys.self)
        mime = try v.decode(String.self, forKey: .mime)
        guard let bytes = Data(base64Encoded: try v.decode(String.self, forKey: .data)) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: v, debugDescription: "base64가 아님")
        }
        data = bytes
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(mime, forKey: .mime); try v.encode(data.base64EncodedString(), forKey: .data)
    }
}
/// status timeline의 user_message에 붙은 사진(경로 없음). 바이트는 image 명령으로 읽는다.
public struct StudioDevTimelineImage: Codable, Sendable, Hashable, Identifiable {
    public let id, name, mime: String
    public let size: Int
    public init(id: String, name: String, mime: String, size: Int) {
        self.id = id; self.name = name; self.mime = mime; self.size = size
    }
}
/// image 명령의 응답 사진. 앱은 메모리에만 둔다.
public struct StudioDevImage: Codable, Sendable, Hashable {
    public let id, name, mime: String
    public let size: Int
    public let data: Data
    enum CodingKeys: String, CodingKey { case id, name, mime, size, data = "data_base64" }
    public init(id: String, name: String, mime: String, size: Int, data: Data) {
        self.id = id; self.name = name; self.mime = mime; self.size = size; self.data = data
    }
    public init(from decoder: Decoder) throws {
        let v = try decoder.container(keyedBy: CodingKeys.self)
        id = try v.decode(String.self, forKey: .id); name = try v.decode(String.self, forKey: .name)
        mime = try v.decode(String.self, forKey: .mime); size = try v.decode(Int.self, forKey: .size)
        guard let bytes = Data(base64Encoded: try v.decode(String.self, forKey: .data)) else {
            throw DecodingError.dataCorruptedError(forKey: .data, in: v, debugDescription: "base64가 아님")
        }
        data = bytes
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(id, forKey: .id); try v.encode(name, forKey: .name); try v.encode(mime, forKey: .mime)
        try v.encode(size, forKey: .size); try v.encode(data.base64EncodedString(), forKey: .data)
    }
}
public struct StudioDevTimelineItem: Codable, Sendable, Hashable, Identifiable {
    public let seq: Int
    public let kind, actor, summary: String
    public let callID, status: String?
    /// 메시지 전문(user_message, assistant_message, reasoning). 이전 서버 응답이면 nil.
    public let text: String?
    /// kind card 항목의 플러그인 카드.
    public let card: StudioDevCard?
    /// 시각(ISO 문자열). 모르면 nil. lead 작업의 timeline은 이 순서다.
    public let at: String?
    /// user_message의 출처: hejo(HEJO가 보냄), lead(개발팀장이 보냄), workflow(개발 흐름 플러그인 자동 지시), paseo(그 밖, 대개 Paseo 앱에서 직접).
    /// 다른 항목·이전 서버 응답이면 nil. 앱은 모르는 값을 nil처럼 다룬다.
    public let origin: String?
    /// 사진이 붙은 user_message의 사진 목록. 없으면 nil(사진 없음, 이전 서버 응답 포함).
    public let images: [StudioDevTimelineImage]?
    public var id: Int { seq }
    /// Paseo 앱에서 사용자가 같은 세션에 직접 보낸 메시지.
    public var isFromPaseoApp: Bool { kind == "user_message" && origin == "paseo" }
    /// 개발 흐름 플러그인이 보낸 자동 지시.
    public var isWorkflowInstruction: Bool { kind == "user_message" && origin == "workflow" }
    /// 개발팀장이 hejo_devroom(order·tell)으로 Paseo 세션에 보낸 메시지.
    public var isFromLead: Bool { kind == "user_message" && origin == "lead" }
    enum CodingKeys: String, CodingKey { case seq, kind, actor, summary, callID = "call_id", status, text, card, at, origin, images }
    public init(seq: Int, kind: String, actor: String, summary: String, callID: String? = nil, status: String? = nil,
                text: String? = nil, card: StudioDevCard? = nil, at: String? = nil, origin: String? = nil,
                images: [StudioDevTimelineImage]? = nil) {
        self.seq = seq; self.kind = kind; self.actor = actor; self.summary = summary
        self.callID = callID; self.status = status; self.text = text; self.card = card; self.at = at
        self.origin = origin; self.images = images
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(seq, forKey: .seq); try v.encode(kind, forKey: .kind); try v.encode(actor, forKey: .actor)
        try v.encode(summary, forKey: .summary); try v.encode(callID, forKey: .callID); try v.encode(status, forKey: .status)
        try v.encode(text, forKey: .text); try v.encode(card, forKey: .card); try v.encode(at, forKey: .at)
        try v.encode(origin, forKey: .origin)
        try v.encodeIfPresent(images, forKey: .images)
    }
}
public struct StudioDevChanges: Codable, Sendable, Hashable {
    public let files, commits: [String]
}
public struct StudioDevStatus: Codable, Sendable {
    public let job: StudioDevJob
    public let timeline: [StudioDevTimelineItem]
    public let changes: StudioDevChanges
    /// tab을 준 조회에서만: 조회한 탭 id와 그 세션이 기다리는 요청. 그 밖에는 nil이다.
    public let tab: String?
    public let tabQuestions: [StudioDevQuestionRequest]?
    enum CodingKeys: String, CodingKey { case job, timeline, changes, tab, tabQuestions = "tab_questions" }
    public init(job: StudioDevJob, timeline: [StudioDevTimelineItem], changes: StudioDevChanges,
                tab: String? = nil, tabQuestions: [StudioDevQuestionRequest]? = nil) {
        self.job = job; self.timeline = timeline; self.changes = changes; self.tab = tab; self.tabQuestions = tabQuestions
    }
}
public struct StudioDevCheck: Codable, Sendable, Hashable {
    public let name: String
    public let passed: Bool
}
/// 푸시가 막힌 이유 하나. 409의 `details.reasons` 항목도 같은 모양이다. 문장은 서버가 만들고 code는 화면에 보이지 않는다.
public struct StudioDevPushReason: Codable, Sendable, Hashable {
    /// title은 무엇이 막혔는지, action은 사용자가 할 일이다.
    public let code, title, action: String
    /// 그 Paseo 대화에 붙여 넣을 문장.
    public let say: String?
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(code, forKey: .code); try v.encode(title, forKey: .title)
        try v.encode(action, forKey: .action); try v.encode(say, forKey: .say)
    }
}
/// prepare_push 응답의 검토 대상(계약 6절 **푸시 검토**). 이 값 자체는 승인이 아니다.
public struct StudioDevPush: Codable, Sendable, Hashable {
    public let target, remote, branch: String
    /// commit은 못 읽으면, base는 기준이 없으면 nil이다.
    public let commit, base: String?
    public let files: [String]
    public let summary: String
    public let checks: [StudioDevCheck]
    public let checksSHA256: String
    public let conflicts: [String]
    public let reasons: [StudioDevPushReason]
    /// 서명할 기록. conflicts가 비고 checks가 모두 통과할 때만 있다. 기기 등록에 관한 reasons는 기록이 있어도 올 수 있다.
    public let approval: StudioApproval?
    public let expiresAt: String?
    enum CodingKeys: String, CodingKey {
        case target, remote, branch, commit, base, files, summary, checks
        case checksSHA256 = "checks_sha256", conflicts, reasons, approval, expiresAt = "expires_at"
    }
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(target, forKey: .target); try v.encode(remote, forKey: .remote); try v.encode(branch, forKey: .branch)
        try v.encode(commit, forKey: .commit); try v.encode(base, forKey: .base); try v.encode(files, forKey: .files)
        try v.encode(summary, forKey: .summary); try v.encode(checks, forKey: .checks)
        try v.encode(checksSHA256, forKey: .checksSHA256); try v.encode(conflicts, forKey: .conflicts)
        try v.encode(reasons, forKey: .reasons); try v.encode(approval, forKey: .approval)
        try v.encode(expiresAt, forKey: .expiresAt)
    }
}
public struct StudioDevPushState: Codable, Sendable, Hashable {
    /// pushed 또는 unknown. 모르는 값은 unknown과 같이 다룬다.
    public let state: String
    public let commit: String?
    public var isPushed: Bool { state == "pushed" }
}
public struct StudioDevPrepared: Codable, Sendable { public let job: StudioDevJob; public let push: StudioDevPush }
public struct StudioDevJobBox: Codable, Sendable { public let job: StudioDevJob }
public struct StudioDevPushResult: Codable, Sendable { public let job: StudioDevJob; public let push: StudioDevPushState }

extension PluginClient {
    private struct JobBox: Decodable { let job: StudioDevJob }
    private struct JobItems: Decodable { let items: [StudioDevJob]; let models: [StudioDevModel]?; let readiness: StudioDevReadiness?; let lead: StudioDevLead? }
    private struct JobCommand: Encodable {
        let command: String
        var requestID, jobID, developer, beneficiary, target, title, prompt, text, model, reasoning: String?
        var revision: Int?
        var access, generation, session, toolUseID, proposalSHA256: String?
        var files: [StudioDevFile]?
        var action, what, provider, questionID, actionID: String?
        var input: [String: JSONValue]?
        var answers: [String: String]?
        var to, profile, proposalID: String?
        var tab: String?
        var images: [StudioDevImageUpload]?
        var imageID: String?
        enum CodingKeys: String, CodingKey {
            case command, requestID = "request_id", jobID = "job_id", developer, beneficiary, target, title, prompt, text, model, reasoning, revision
            case access, generation, session, toolUseID = "tool_use_id", proposalSHA256 = "proposal_sha256", files
            case action, what, provider, questionID = "question_id", actionID = "action_id", input, answers
            case to, profile, proposalID = "proposal_id", tab, images, imageID = "image_id"
        }
        /// create·message는 모델·추론을 null로라도 싣는다(대화 모드는 null). 다른 명령은 받지 않는 필드라 싣지 않는다.
        func encode(to encoder: Encoder) throws {
            var v = encoder.container(keyedBy: CodingKeys.self)
            try v.encode(command, forKey: .command)
            try v.encodeIfPresent(requestID, forKey: .requestID); try v.encodeIfPresent(jobID, forKey: .jobID)
            try v.encodeIfPresent(developer, forKey: .developer); try v.encodeIfPresent(beneficiary, forKey: .beneficiary)
            try v.encodeIfPresent(target, forKey: .target); try v.encodeIfPresent(title, forKey: .title)
            try v.encodeIfPresent(prompt, forKey: .prompt); try v.encodeIfPresent(text, forKey: .text)
            if command == "create" || command == "message" {
                try v.encode(model, forKey: .model); try v.encode(reasoning, forKey: .reasoning)
            } else {
                // tab_create의 선택 모델·추론. 다른 명령은 값이 없어 싣지 않는다.
                try v.encodeIfPresent(model, forKey: .model); try v.encodeIfPresent(reasoning, forKey: .reasoning)
            }
            try v.encodeIfPresent(revision, forKey: .revision)
            try v.encodeIfPresent(access, forKey: .access); try v.encodeIfPresent(generation, forKey: .generation)
            try v.encodeIfPresent(session, forKey: .session); try v.encodeIfPresent(toolUseID, forKey: .toolUseID)
            try v.encodeIfPresent(proposalSHA256, forKey: .proposalSHA256); try v.encodeIfPresent(files, forKey: .files)
            try v.encodeIfPresent(action, forKey: .action); try v.encodeIfPresent(input, forKey: .input)
            try v.encodeIfPresent(what, forKey: .what); try v.encodeIfPresent(provider, forKey: .provider)
            try v.encodeIfPresent(questionID, forKey: .questionID); try v.encodeIfPresent(answers, forKey: .answers)
            try v.encodeIfPresent(actionID, forKey: .actionID)
            try v.encodeIfPresent(to, forKey: .to); try v.encodeIfPresent(profile, forKey: .profile)
            try v.encodeIfPresent(proposalID, forKey: .proposalID)
            try v.encodeIfPresent(tab, forKey: .tab)
            // 사진은 있을 때만 싣는다(빈 목록은 없는 것과 같다).
            if let images, !images.isEmpty { try v.encode(images, forKey: .images) }
            try v.encodeIfPresent(imageID, forKey: .imageID)
        }
    }
    private struct LeadBox: Decodable { let lead: StudioDevLead? }
    /// 지정된 개발팀장(없으면 nil).
    public func studioJobLead() async throws -> StudioDevLead? {
        try await studioJob(LeadBox.self, JobCommand(command: "lead")).lead
    }
    /// 기존 직원을 개발팀장으로 지정한다(그 직원에게 hejo_devroom 툴셋을 켠다).
    public func setStudioJobLead(requestID: String, profile: String) async throws -> StudioDevLead? {
        var body = JobCommand(command: "lead_set", requestID: requestID)
        body.profile = profile
        return try await studioJob(LeadBox.self, body).lead
    }
    /// 팀장 제안 수락·닫기. action은 accept 또는 dismiss.
    public func answerStudioJobProposal(requestID: String, jobID: String, revision: Int, proposalID: String,
                                        action: String) async throws -> StudioDevJob {
        var body = JobCommand(command: "proposal", requestID: requestID, jobID: jobID, revision: revision)
        body.proposalID = proposalID; body.action = action
        return try await studioJob(JobBox.self, body).job
    }
    /// lead 작업에서 받는 쪽(to: lead 또는 paseo)을 고르는 전송.
    public func sendStudioJobMessage(requestID: String, jobID: String, revision: Int, text: String,
                                     model: String?, reasoning: String?, to: String,
                                     images: [StudioDevImageUpload] = []) async throws -> StudioDevJob {
        var body = JobCommand(command: "message", requestID: requestID, jobID: jobID, text: text,
            model: model, reasoning: reasoning, revision: revision)
        body.to = to; body.images = images
        return try await studioJob(JobBox.self, body).job
    }
    /// 개발 흐름 카드 조작. action은 계약의 허용 목록(select_mode, begin_development, select_placement, select_executor,
    /// select_plan_review, follow_up, control, cancel_reservation)이고 input 키는 플러그인 호출 입력 그대로다.
    /// 서버가 workflow id를 채우므로 앱은 보내지 않는다. 푸시 실행은 이 명령으로 할 수 없다.
    public func studioJobFlow(requestID: String, jobID: String, revision: Int, action: String,
                              input: [String: JSONValue]) async throws -> (job: StudioDevJob, result: StudioDevFlowResult) {
        struct Answer: Decodable { let job: StudioDevJob; let result: StudioDevFlowResult }
        var body = JobCommand(command: "flow", requestID: requestID, jobID: jobID, revision: revision)
        body.action = action; body.input = input
        let a = try await studioJob(Answer.self, body)
        return (a.job, a.result)
    }
    /// 읽기 전용 선택지. what은 models(provider 필요) 또는 review_options.
    public func studioJobFlowOptions(jobID: String, what: String, provider: String? = nil) async throws -> StudioDevFlowOptions {
        struct Answer: Decodable { let options: StudioDevFlowOptions }
        var body = JobCommand(command: "flow_options", jobID: jobID)
        body.what = what; body.provider = provider
        return try await studioJob(Answer.self, body).options
    }
    /// 세션의 질문·권한 요청에 답한다. answers(질문 문장→고른 label)와 actionID 중 정확히 하나를 보낸다.
    public func answerStudioJobQuestion(requestID: String, jobID: String, revision: Int, questionID: String,
                                        answers: [String: String]?, actionID: String?) async throws -> StudioDevJob {
        var body = JobCommand(command: "question", requestID: requestID, jobID: jobID, revision: revision)
        body.questionID = questionID; body.answers = answers; body.actionID = actionID
        return try await studioJob(JobBox.self, body).job
    }
    // MARK: 세션 탭(계약 job.tabs, 선택 필드 tab, tab_create, tab_stop)

    /// 탭 하나의 진행 기록. tab은 그 주제의 job.tabs 중 하나의 id다.
    public func studioJobStatus(jobID: String, tab: String) async throws -> StudioDevStatus {
        var body = JobCommand(command: "status", jobID: jobID)
        body.tab = tab
        return try await studioJob(StudioDevStatus.self, body)
    }
    /// 주 세션이 아닌 탭에 글만 보낸다(모델·추론·권한은 그 세션 설정 그대로).
    public func sendStudioJobMessage(requestID: String, jobID: String, revision: Int, text: String, tab: String,
                                     images: [StudioDevImageUpload] = []) async throws -> StudioDevJob {
        var body = JobCommand(command: "message", requestID: requestID, jobID: jobID, text: text, revision: revision)
        body.tab = tab; body.images = images
        return try await studioJob(JobBox.self, body).job
    }
    /// 탭 세션의 질문·권한 요청에 답한다.
    public func answerStudioJobQuestion(requestID: String, jobID: String, revision: Int, questionID: String,
                                        answers: [String: String]?, actionID: String?, tab: String) async throws -> StudioDevJob {
        var body = JobCommand(command: "question", requestID: requestID, jobID: jobID, revision: revision)
        body.questionID = questionID; body.answers = answers; body.actionID = actionID; body.tab = tab
        return try await studioJob(JobBox.self, body).job
    }
    /// 그 주제의 작업 공간에 새 세션을 만들고 prompt를 첫 요청으로 보낸다. 새 탭 id를 함께 돌려준다.
    public func createStudioJobTab(requestID: String, jobID: String, revision: Int, prompt: String, title: String? = nil,
                                   model: String? = nil, reasoning: String? = nil,
                                   images: [StudioDevImageUpload] = []) async throws -> (job: StudioDevJob, tab: String) {
        struct Answer: Decodable { let job: StudioDevJob; let tab: String }
        var body = JobCommand(command: "tab_create", requestID: requestID, jobID: jobID, title: title, prompt: prompt,
            model: model, reasoning: reasoning, revision: revision)
        body.images = images
        let a = try await studioJob(Answer.self, body)
        return (a.job, a.tab)
    }
    /// 주 세션이 아닌 탭의 실행을 멈춘다. 주제 상태는 바뀌지 않는다.
    public func stopStudioJobTab(requestID: String, jobID: String, revision: Int, tab: String) async throws -> StudioDevJob {
        var body = JobCommand(command: "tab_stop", requestID: requestID, jobID: jobID, revision: revision)
        body.tab = tab
        return try await studioJob(JobBox.self, body).job
    }
    private func studioJob<T: Decodable>(_ type: T.Type, _ body: JobCommand,
                                         timeout: TimeInterval = HTTPCore.requestTimeout) async throws -> T {
        try await core.sendJSON(type, method: "POST", path: "/studio/jobs", body: body, timeout: timeout)
    }
    public func createStudioJob(requestID: String, developer: String, beneficiary: String, target: String, title: String,
                                prompt: String, model: String?, reasoning: String?, access: String? = nil,
                                images: [StudioDevImageUpload] = []) async throws -> StudioDevJob {
        var body = JobCommand(command: "create", requestID: requestID, developer: developer, beneficiary: beneficiary,
            target: target, title: title, prompt: prompt, model: model, reasoning: reasoning)
        body.access = access; body.images = images
        return try await studioJob(JobBox.self, body).job
    }
    /// 권한 모드(approve, auto)를 바꾼다. 이미 확정된 범위는 그대로다.
    public func setStudioJobAccess(requestID: String, jobID: String, revision: Int, access: String) async throws -> StudioDevJob {
        var body = JobCommand(command: "access", requestID: requestID, jobID: jobID, revision: revision)
        body.access = access
        return try await studioJob(JobBox.self, body).job
    }
    /// 사용자가 승인 카드에서 누른 제안만 확정한다. 제안 해시가 다르면 409다.
    public func approveStudioJobScope(requestID: String, jobID: String, revision: Int, proposalSHA256: String) async throws -> StudioDevJob {
        var body = JobCommand(command: "approve_scope", requestID: requestID, jobID: jobID, revision: revision)
        body.proposalSHA256 = proposalSHA256
        return try await studioJob(JobBox.self, body).job
    }
    /// 확정 범위 파일의 현재 내용. 앱이 격리 VM에 넣는 데만 쓴다.
    public func studioJobSeed(jobID: String, generation: String) async throws -> StudioDevSeed {
        var body = JobCommand(command: "seed", jobID: jobID)
        body.generation = generation
        return try await studioJob(StudioDevSeed.self, body)
    }
    /// 도구 호출자 확인. 이 작업 세션(또는 그 하위 에이전트)의 호출이면 배정 ID, 아니면 nil.
    public func studioJobCaller(jobID: String, generation: String, session: String, toolUseID: String) async throws -> String? {
        struct Answer: Decodable { let assignment: String? }
        var body = JobCommand(command: "caller", jobID: jobID)
        body.generation = generation; body.session = session; body.toolUseID = toolUseID
        return try await studioJob(Answer.self, body).assignment
    }
    /// 격리 VM 반출물을 서버가 다시 검사해 대상 작업 사본에 커밋한다. 같은 request_id는 같은 커밋이다.
    public func applyStudioJob(requestID: String, jobID: String, generation: String, files: [StudioDevFile]) async throws -> StudioDevApplied {
        var body = JobCommand(command: "apply", requestID: requestID, jobID: jobID)
        body.generation = generation; body.files = files
        return try await studioJob(StudioDevApplied.self, body)
    }
    public func studioJobs(developer: String) async throws -> [StudioDevJob] {
        try await studioJob(JobItems.self, JobCommand(command: "list", developer: developer)).items
    }
    /// 작업이 아직 없어도 고를 수 있도록 목록 응답이 함께 싣는 실제 모델 목록.
    public func studioJobCatalog(developer: String) async throws -> (jobs: [StudioDevJob], models: [StudioDevModel]) {
        let list = try await studioJob(JobItems.self, JobCommand(command: "list", developer: developer))
        return (list.items, list.models ?? [])
    }
    /// 목록·모델·개발 준비 상태를 한 번에 받는다.
    public func studioJobOverview(developer: String) async throws -> StudioDevCatalog {
        let list = try await studioJob(JobItems.self, JobCommand(command: "list", developer: developer))
        return StudioDevCatalog(jobs: list.items, models: list.models ?? [], readiness: list.readiness, lead: list.lead)
    }
    public func studioJobStatus(jobID: String) async throws -> StudioDevStatus {
        try await studioJob(StudioDevStatus.self, JobCommand(command: "status", jobID: jobID))
    }
    public func sendStudioJobMessage(requestID: String, jobID: String, revision: Int, text: String,
                                     model: String?, reasoning: String?,
                                     images: [StudioDevImageUpload] = []) async throws -> StudioDevJob {
        var body = JobCommand(command: "message", requestID: requestID, jobID: jobID, text: text,
            model: model, reasoning: reasoning, revision: revision)
        body.images = images
        return try await studioJob(JobBox.self, body).job
    }
    /// 세션 기록의 사진 하나(읽기 전용). tab은 그 주제의 job.tabs 중 하나, 없으면 주 세션이다.
    public func studioJobImage(jobID: String, imageID: String, tab: String? = nil) async throws -> StudioDevImage {
        struct Answer: Decodable { let image: StudioDevImage }
        var body = JobCommand(command: "image", jobID: jobID)
        body.imageID = imageID; body.tab = tab
        return try await studioJob(Answer.self, body).image
    }
    public func sendStudioJobMessage(requestID: String, jobID: String, revision: Int, text: String,
                                     model: String?, reasoning: String?, access: String?) async throws -> StudioDevJob {
        var body = JobCommand(command: "message", requestID: requestID, jobID: jobID, text: text,
            model: model, reasoning: reasoning, revision: revision)
        body.access = access
        return try await studioJob(JobBox.self, body).job
    }
    /// command는 pause, resume, cancel, compact, complete, reopen, archive, unarchive 중 하나다. 실행·승인 명령은 없다.
    public func controlStudioJob(_ command: String, requestID: String, jobID: String, revision: Int) async throws -> StudioDevJob {
        try await studioJob(JobBox.self, JobCommand(command: command, requestID: requestID, jobID: jobID, revision: revision)).job
    }
    public func deleteStudioJob(requestID: String, jobID: String, revision: Int) async throws -> DeletedResource {
        let body = JobCommand(command: "delete", requestID: requestID, jobID: jobID, revision: revision)
        return try await studioJob(DeletedResource.self, body).confirmedDeletion(of: jobID)
    }
    /// 푸시 검토와 승인은 서버가 원격을 새로 읽는다(한 번에 최대 20초). 그 답을 기다린다.
    static let studioPushTimeout: TimeInterval = 60
    public func prepareStudioJobPush(requestID: String, jobID: String, revision: Int) async throws -> StudioDevPrepared {
        try await studioJob(StudioDevPrepared.self, JobCommand(command: "prepare_push", requestID: requestID, jobID: jobID, revision: revision),
                            timeout: Self.studioPushTimeout)
    }
    /// 보여 준 푸시 승인을 한 번 실행한다. 푸시 내용은 보내지 않는다. 서버가 저장된 기록으로 서명을 확인한다.
    /// messageID는 말로 지시한 푸시의 그 글이다(버튼은 nil). 서명한 `StudioConsent.Body.push`의 messageID와 같아야 한다.
    /// 다시 보내지 않는다. 응답을 받지 못했거나 결과가 unknown이면 부르는 쪽이 status로 확인한다.
    public func approveStudioPush(approvalID: String, consent: StudioConsentProof,
                                  messageID: String? = nil) async throws -> StudioDevPushResult {
        struct Body: Encodable {
            let approvalID: String
            let consent: StudioConsentProof
            let messageID: String?
            enum CodingKeys: String, CodingKey { case approvalID = "approval_id", consent, messageID = "message_id" }
        }
        return try await core.sendJSON(StudioDevPushResult.self, method: "POST", path: "/studio/approvals",
            body: Body(approvalID: approvalID, consent: consent, messageID: messageID), timeout: Self.studioPushTimeout)
    }
}
