import Foundation

// 계약 6절 "고용 템플릿"·"헤드 에이전트"·"헤드 관리 범위"·"헤드 기억"(V7.5)의 경로.
// 새 오류 코드는 기존 분류의 "모르는 코드" 경로로 읽힌다(코드는 `serverMessage.code`에 글자 그대로 남는다):
// 409(`revision_conflict`·`role_conflict`·`head_scope_conflict`·`head_not_assigned`·`request_conflict`·`hire_template_missing`)는
// `.conflict(.other, _)`, 404(`memory_not_found`·`consolidation_not_found`)와 422(`invalid_memory`)는 `.http(status:_, _)`.
// "먼저 말 걸기"(V7.8)의 `PUT /head/proactive`도 같은 분류를 탄다: 409 `revision_conflict`는 `.conflict(.other, _)`,
// 400 `invalid_request`는 `.invalidRequest`.
extension PluginClient {
    // MARK: 고용 템플릿

    /// 고용 템플릿 조회(`GET /hire-template`). 빈 `profile`은 자동(전용 프로필 `hejo-hire`를 복제).
    public func hireTemplateProfile() async throws -> HireTemplateProfile {
        try await core.getJSON(HireTemplateProfile.self, path: "/hire-template")
    }

    /// 고용 템플릿 지정·해제(`PUT /hire-template {profile}`, 빈 값은 해제). 없는 프로필은 `.notFound(.profile, _)`,
    /// 겹칠 수 없는 역할이면 `.conflict(.other, _)`(코드 `role_conflict`, `details: {profile, role}`).
    public func setHireTemplateProfile(_ profile: String) async throws -> HireTemplateProfile {
        struct Body: Encodable { let profile: String }
        return try await core.sendJSON(
            HireTemplateProfile.self, method: "PUT", path: "/hire-template", body: Body(profile: profile))
    }

    // MARK: 헤드 지정

    /// 헤드 지정과 헤드 기억 상태(`GET /head`).
    public func head() async throws -> Head {
        try await core.getJSON(Head.self, path: "/head")
    }

    /// 헤드 지정·해제(`PUT /head {profile, revision, memory_profile?}`, 빈 `profile`은 해제).
    /// `memoryProfile`이 `nil`이면 키를 빼서 지금 값을 유지하고, 빈 값은 헤드 프로필의 정리 전용 세션으로 돌린다.
    /// `revision`이 지금 값과 다르면 `.conflict(.other, _)`(코드 `revision_conflict`, `details.revision` = 지금 값).
    public func setHead(profile: String, revision: Int, memoryProfile: String? = nil) async throws -> Head {
        struct Body: Encodable {
            let profile: String
            let revision: Int
            let memoryProfile: String?
            enum CodingKeys: String, CodingKey {
                case profile, revision
                case memoryProfile = "memory_profile"
            }
        }
        return try await core.sendJSON(
            Head.self, method: "PUT", path: "/head",
            body: Body(profile: profile, revision: revision, memoryProfile: memoryProfile))
    }

    // MARK: 헤드 관리 범위

    /// 직원별 헤드 관리 켬/끔 목록(`GET /head/scope`). 내부 프로필은 나오지 않는다.
    public func headScope() async throws -> [HeadScopeAgent] {
        try await core.getJSON(HeadScopeList.self, path: "/head/scope").agents
    }

    /// 직원의 헤드 관리 켬/끔(`PUT /head/scope/{profile} {managed}`). 헤드 자신을 끄면 `.conflict(.other, _)`(코드 `head_scope_conflict`).
    public func setHeadScope(profile: String, managed: Bool) async throws -> HeadScopeAgent {
        struct Body: Encodable { let managed: Bool }
        return try await core.sendJSON(
            HeadScopeAgent.self, method: "PUT", path: "/head/scope/\(pathSegment(profile))", body: Body(managed: managed))
    }

    // MARK: 헤드 기억

    /// 기억 항목 목록(`GET /head/memory`). `nil`인 조건은 쿼리에서 뺀다(서버 기본: `status` `current`, `limit` 30, `offset` 0).
    /// `kind`는 5절 종류 하나, `status`는 `current` 또는 `all`. 값이 틀리면 `.invalidRequest`(`details.field`).
    public func headMemories(
        kind: String? = nil, topicID: String? = nil, query: String? = nil, status: String? = nil,
        limit: Int? = nil, offset: Int? = nil
    ) async throws -> MemoryList {
        try await core.getJSON(
            MemoryList.self, path: "/head/memory",
            query: [
                ("kind", kind), ("topic_id", topicID), ("q", query), ("status", status),
                ("limit", limit.map(String.init)), ("offset", offset.map(String.init)),
            ])
    }

    /// 기억 항목 한 건(출처·연결·이력 포함). 없거나 지운 항목은 `.http(status: 404, _)`(코드 `memory_not_found`).
    public func headMemory(id: String) async throws -> MemoryDetail {
        try await core.getJSON(MemoryDetail.self, path: "/head/memory/\(pathSegment(id))")
    }

    /// 기억 항목 고치기(`PATCH /head/memory/{memory_id} {line?, body?, keywords?}`, 하나 이상). `nil`인 키는 본문에서 뺀다.
    /// 고친 항목은 사용자 확인 표시가 붙는다. 본문이 틀리면 `.http(status: 422, _)`(코드 `invalid_memory`, `details.field`).
    /// 다시 볼 날짜는 보내지 않는다(앱의 `HeadMemoryService` 요구 시그니처를 그대로 지키려고 따로 둔다).
    public func updateHeadMemory(
        id: String, line: String? = nil, body: String? = nil, keywords: [String]? = nil
    ) async throws -> MemoryDetail {
        try await core.sendJSON(
            MemoryDetail.self, method: "PATCH", path: "/head/memory/\(pathSegment(id))",
            body: HeadMemoryUpdateBody(line: line, body: body, keywords: keywords, remindAt: .none))
    }

    /// 기억 항목 고치기에 다시 볼 날짜(V7.8)를 함께 싣는다(`PATCH /head/memory/{memory_id} {…, remind_at}`).
    /// `remindAt`은 겹 옵셔널이다: `.none`이면 키를 보내지 않고(위 함수와 같다), `.some(nil)`이면 `"remind_at": null`로
    /// 날짜를 지우며, `.some(값)`이면 그 ISO-8601 시각으로 정한다. 날짜만 바꾸면 `version`은 그대로다.
    /// 시각 형식이 아니거나 날짜를 붙일 수 없는 종류면 `.http(status: 422, _)`(코드 `invalid_memory`, `details.field: "remind_at"`).
    public func updateHeadMemory(
        id: String, line: String? = nil, body: String? = nil, keywords: [String]? = nil, remindAt: String??
    ) async throws -> MemoryDetail {
        try await core.sendJSON(
            MemoryDetail.self, method: "PATCH", path: "/head/memory/\(pathSegment(id))",
            body: HeadMemoryUpdateBody(line: line, body: body, keywords: keywords, remindAt: remindAt))
    }

    /// 기억 항목 지우기(`DELETE /head/memory/{memory_id}`). 지운 항목은 다시 만들어지지 않는다.
    public func deleteHeadMemory(id: String) async throws -> MemoryRemoval {
        try await core.sendJSON(MemoryRemoval.self, method: "DELETE", path: "/head/memory/\(pathSegment(id))")
    }

    /// 기억 다시 만들기(`POST /head/memory/rebuild {scope, topic_id?, request_id}` → `202 {job}`).
    /// 같은 `requestID`·같은 본문은 같은 작업을 돌려받는다. 다른 본문은 `.conflict(.other, _)`(코드 `request_conflict`),
    /// 헤드 미지정은 `.conflict(.other, _)`(코드 `head_not_assigned`), 없는 주제는 `.notFound(.topic, _)`.
    public func rebuildHeadMemory(scope: HeadRebuildScope, requestID: String) async throws -> HeadJob {
        struct Body: Encodable {
            let scope: String
            let topicID: String?
            let requestID: String
            enum CodingKeys: String, CodingKey {
                case scope
                case topicID = "topic_id"
                case requestID = "request_id"
            }
        }
        let body: Body
        switch scope {
        case .all: body = Body(scope: "all", topicID: nil, requestID: requestID)
        case .outdated: body = Body(scope: "outdated", topicID: nil, requestID: requestID)
        case .topic(let id): body = Body(scope: "topic", topicID: id, requestID: requestID)
        }
        return try await core.sendJSON(
            HeadRebuildResult.self, method: "POST", path: "/head/memory/rebuild", body: body).job
    }

    /// 정리 시간 실행(`POST /head/memory/consolidations {dry_run?}`). `dryRun`이 `nil`이면 본문 `{}`.
    /// `true`면 아무것도 바꾸지 않고 보고만 돌려받는다.
    public func runHeadConsolidation(dryRun: Bool? = nil) async throws -> ConsolidationReport {
        struct Body: Encodable {
            let dryRun: Bool?
            enum CodingKeys: String, CodingKey { case dryRun = "dry_run" }
        }
        return try await core.sendJSON(
            ConsolidationReport.self, method: "POST", path: "/head/memory/consolidations", body: Body(dryRun: dryRun))
    }

    /// 정리 시간 실행 되돌리기(본문 없음). 되돌릴 수 없는 id는 `.http(status: 404, _)`(코드 `consolidation_not_found`).
    public func revertHeadConsolidation(runID: String) async throws -> ConsolidationRevert {
        try await core.sendJSON(
            ConsolidationRevert.self, method: "POST",
            path: "/head/memory/consolidations/\(pathSegment(runID))/revert")
    }

    // MARK: 먼저 말 걸기 (V7.8)

    /// 먼저 말 걸기 설정과 상태(`GET /head/proactive`). 저장된 적이 없으면 `revision` 0과 서버 기본값.
    public func headProactive() async throws -> HeadProactive {
        try await core.getJSON(HeadProactive.self, path: "/head/proactive")
    }

    /// 먼저 말 걸기 설정 고치기(`PUT /head/proactive {revision, enabled?, daily_limit?, quiet_start?, quiet_end?}` → `revision` +1).
    /// `nil`인 값은 본문에서 키를 빼서 지금 값을 유지한다(값은 하나 이상 보내야 한다).
    /// `revision`이 지금 값과 다르면 `.conflict(.other, _)`(코드 `revision_conflict`, `details.revision` = 지금 값),
    /// 모르는 키·값 없음·범위 밖(`daily_limit`)·`HH:MM`이 아닌 시각은 `.invalidRequest`(`details.field`). 어느 경우도 저장값은 그대로다.
    public func updateHeadProactive(
        revision: Int, enabled: Bool? = nil, dailyLimit: Int? = nil, quietStart: String? = nil, quietEnd: String? = nil
    ) async throws -> HeadProactive {
        try await core.sendJSON(
            HeadProactive.self, method: "PUT", path: "/head/proactive",
            body: HeadProactiveUpdateBody(
                revision: revision, enabled: enabled, dailyLimit: dailyLimit, quietStart: quietStart, quietEnd: quietEnd))
    }
}

/// `PATCH /head/memory/{memory_id}`의 본문. `nil` 키는 빼고, `remindAt`은 `.some(nil)`일 때만 `null`을 쓴다.
struct HeadMemoryUpdateBody: Encodable {
    let line: String?
    let body: String?
    let keywords: [String]?
    let remindAt: String??

    enum CodingKeys: String, CodingKey {
        case line, body, keywords
        case remindAt = "remind_at"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(line, forKey: .line)
        try c.encodeIfPresent(body, forKey: .body)
        try c.encodeIfPresent(keywords, forKey: .keywords)
        if let remindAt {
            if let value = remindAt { try c.encode(value, forKey: .remindAt) } else { try c.encodeNil(forKey: .remindAt) }
        }
    }
}

/// `PUT /head/proactive`의 본문. `revision`은 늘 싣고 `nil`인 값은 키를 뺀다.
struct HeadProactiveUpdateBody: Encodable {
    let revision: Int
    let enabled: Bool?
    let dailyLimit: Int?
    let quietStart: String?
    let quietEnd: String?

    enum CodingKeys: String, CodingKey {
        case revision, enabled
        case dailyLimit = "daily_limit"
        case quietStart = "quiet_start"
        case quietEnd = "quiet_end"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .revision)
        try c.encodeIfPresent(enabled, forKey: .enabled)
        try c.encodeIfPresent(dailyLimit, forKey: .dailyLimit)
        try c.encodeIfPresent(quietStart, forKey: .quietStart)
        try c.encodeIfPresent(quietEnd, forKey: .quietEnd)
    }
}
