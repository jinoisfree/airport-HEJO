import Foundation

/// `hejo_app` 플러그인 클라이언트. 계약 4절 경로 표의 모든 경로를 메서드로 둔다.
/// 베이스 URL과 인증 헤더를 주입받고, `?profile=`은 붙이지 않는다(계약 1.3절).
public struct PluginClient: Sendable {
    let core: HTTPCore

    public init(
        baseURL: URL = HermesDiscovery.defaultBaseURL,
        credential: HermesCredential? = nil,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        core = HTTPCore(
            baseURL: baseURL, mountPath: ContractConstants.pluginMountPath,
            credential: credential, transport: transport)
    }

    private typealias Query = HTTPCore.Query

    private func pageQuery(limit: Int?, before: String?, after: String?) -> Query {
        [("limit", limit.map(String.init)), ("before", before), ("after", after)]
    }

    // MARK: health

    public func health() async throws -> PluginHealth {
        try await core.getJSON(PluginHealth.self, path: "/health")
    }

    // MARK: projects

    public func projects(limit: Int? = nil, before: String? = nil, after: String? = nil) async throws -> Page<Project> {
        try await core.getJSON(Page<Project>.self, path: "/projects", query: pageQuery(limit: limit, before: before, after: after))
    }

    public func createProject(name: String, description: String? = nil, members: [String]? = nil, lead: String? = nil) async throws -> Project {
        struct Body: Encodable {
            let name: String
            let description: String?
            let members: [String]?
            let lead: String?
        }
        return try await core.sendJSON(
            Project.self, method: "POST", path: "/projects",
            body: Body(name: name, description: description, members: members, lead: lead))
    }

    public func project(id: String) async throws -> Project {
        try await core.getJSON(Project.self, path: "/projects/\(pathSegment(id))")
    }

    /// 이름·설명 수정. 서버는 하나 이상을 요구한다(둘 다 `nil`이면 서버가 `invalid_request`).
    public func updateProject(id: String, name: String? = nil, description: String? = nil) async throws -> Project {
        struct Body: Encodable {
            let name: String?
            let description: String?
        }
        return try await core.sendJSON(
            Project.self, method: "PATCH", path: "/projects/\(pathSegment(id))",
            body: Body(name: name, description: description))
    }

    public func deleteProject(id: String) async throws -> DeletedResource {
        try await core.sendJSON(
            DeletedResource.self, method: "DELETE", path: "/projects/\(pathSegment(id))")
    }

    public func addMembers(projectID: String, profiles: [String]) async throws -> Project {
        struct Body: Encodable { let profiles: [String] }
        return try await core.sendJSON(
            Project.self, method: "POST", path: "/projects/\(pathSegment(projectID))/members",
            body: Body(profiles: profiles))
    }

    public func removeMember(projectID: String, profile: String) async throws -> Project {
        try await core.sendJSON(
            Project.self, method: "DELETE",
            path: "/projects/\(pathSegment(projectID))/members/\(pathSegment(profile))")
    }

    public func setLead(projectID: String, profile: String) async throws -> Project {
        struct Body: Encodable { let profile: String }
        return try await core.sendJSON(
            Project.self, method: "PUT", path: "/projects/\(pathSegment(projectID))/lead", body: Body(profile: profile))
    }

    /// 담당 해제(멱등). 다른 직원으로 대체하지 않는다.
    public func clearLead(projectID: String) async throws -> Project {
        try await core.sendJSON(
            Project.self, method: "DELETE", path: "/projects/\(pathSegment(projectID))/lead")
    }

    // MARK: topics

    public func topics(
        projectID: String, limit: Int? = nil, before: String? = nil, after: String? = nil,
        filter: TopicFilter? = nil, includeArchived: Bool? = nil
    ) async throws -> Page<Topic> {
        var query = pageQuery(limit: limit, before: before, after: after)
        query.append(("filter", filter?.rawValue))
        query.append(("include_archived", includeArchived.map { $0 ? "true" : "false" }))
        return try await core.getJSON(Page<Topic>.self, path: "/projects/\(pathSegment(projectID))/topics", query: query)
    }

    public func createTopic(projectID: String, title: String) async throws -> Topic {
        struct Body: Encodable { let title: String }
        return try await core.sendJSON(
            Topic.self, method: "POST", path: "/projects/\(pathSegment(projectID))/topics", body: Body(title: title))
    }

    public func topic(id: String) async throws -> Topic {
        try await core.getJSON(Topic.self, path: "/topics/\(pathSegment(id))")
    }

    /// 주제 보관(멱등). 진행 중인 일이 있으면 `HejoError.conflict(.topicBusy, _)`.
    public func archiveTopic(id: String) async throws -> Topic {
        try await core.sendJSON(
            Topic.self, method: "POST", path: "/topics/\(pathSegment(id))/archive")
    }

    // MARK: messages

    public func messages(topicID: String, limit: Int? = nil, before: String? = nil, after: String? = nil) async throws -> Page<Message> {
        try await core.getJSON(
            Page<Message>.self, path: "/topics/\(pathSegment(topicID))/messages",
            query: pageQuery(limit: limit, before: before, after: after))
    }

    /// 메시지 전송 `{text, to?}`. `to`가 멘션의 유일한 출처다(본문의 `@이름`은 서버가 해석하지 않는다).
    /// 받을 직원이 없으면 `.noRecipient`, 멤버가 아니면 `.notAMember`가 던져지고 아무것도 저장되지 않는다.
    public func sendMessage(topicID: String, text: String, to: [String]? = nil) async throws -> SendResult {
        struct Body: Encodable {
            let text: String
            let to: [String]?
        }
        return try await core.sendJSON(
            SendResult.self, method: "POST", path: "/topics/\(pathSegment(topicID))/messages",
            body: Body(text: text, to: to))
    }

    // MARK: pending

    public func pending(projectID: String? = nil, topicID: String? = nil, kind: PendingKind? = nil) async throws -> PendingList {
        try await core.getJSON(
            PendingList.self, path: "/pending",
            query: [("project_id", projectID), ("topic_id", topicID), ("kind", kind?.rawValue)])
    }

    /// 허락 응답. 이미 응답된 요청이면 `.conflict(.alreadyResolved, _)`.
    public func respond(pendingID: String, choice: ApprovalChoice) async throws -> PendingResolution {
        struct Body: Encodable { let choice: ApprovalChoice }
        return try await core.sendJSON(
            PendingResolution.self, method: "POST", path: "/pending/\(pathSegment(pendingID))/respond",
            body: Body(choice: choice))
    }

    /// 질문 응답. 모든 `qid`가 있어야 하며 값이 `nil`이면 건너뜀.
    public func respond(pendingID: String, answers: [String: String?]) async throws -> PendingResolution {
        struct Body: Encodable { let answers: [String: String?] }
        return try await core.sendJSON(
            PendingResolution.self, method: "POST", path: "/pending/\(pathSegment(pendingID))/respond",
            body: Body(answers: answers))
    }

    // MARK: settings · models · context

    public func settings(topicID: String, profile: String) async throws -> AgentSettings {
        try await core.getJSON(AgentSettings.self, path: settingsPath(topicID, profile, "settings"))
    }

    /// 부분 저장. 유효한 값은 항상 저장되고, Hermes가 지원하지 않는 항목은 응답에서 `applied == false`다.
    public func updateSettings(topicID: String, profile: String, update: SettingsUpdate) async throws -> AgentSettings {
        try await core.sendJSON(
            AgentSettings.self, method: "PUT", path: settingsPath(topicID, profile, "settings"), body: update)
    }

    public func models(agent: String) async throws -> ModelList {
        try await core.getJSON(ModelList.self, path: "/models", query: [("agent", agent)])
    }

    public func context(topicID: String, profile: String) async throws -> AgentContext {
        try await core.getJSON(AgentContext.self, path: settingsPath(topicID, profile, "context"))
    }

    private func settingsPath(_ topicID: String, _ profile: String, _ leaf: String) -> String {
        "/topics/\(pathSegment(topicID))/agents/\(pathSegment(profile))/\(leaf)"
    }

    // MARK: hire · summary

    public func hireTemplates() async throws -> HireTemplateList {
        try await core.getJSON(HireTemplateList.self, path: "/hire/templates")
    }

    public func hire(template: String, name: String, displayName: String? = nil, projectID: String? = nil) async throws -> HireResult {
        struct Body: Encodable {
            let template: String
            let name: String
            let displayName: String?
            let projectID: String?
            enum CodingKeys: String, CodingKey {
                case template, name
                case displayName = "display_name"
                case projectID = "project_id"
            }
        }
        return try await core.sendJSON(
            HireResult.self, method: "POST", path: "/hire",
            body: Body(template: template, name: name, displayName: displayName, projectID: projectID))
    }

    /// 오늘 이륙(DEPARTED 전환) 수. `utcOffsetMinutes`는 −840…840.
    public func summary(utcOffsetMinutes: Int? = nil) async throws -> Summary {
        try await core.getJSON(
            Summary.self, path: "/summary", query: [("utc_offset_minutes", utcOffsetMinutes.map(String.init))])
    }

    // MARK: events

    /// SSE 이벤트 스트림. `since`는 마지막으로 받은 이벤트 `id`(그 뒤 이벤트만 온다).
    /// 열 때의 오류(만료 `.cursorExpired`, 형식 오류 `.invalidCursor`, 401·403, 연결 실패)는 이 호출이 던진다.
    /// 스트림이 끊기면 자동으로 다시 연결하지 않는다. 마지막 `StreamedEvent.id`로 다시 호출하는 것은 호출자의 몫이다.
    public func events(since: String? = nil) async throws -> AsyncThrowingStream<StreamedEvent, Error> {
        let stream = try await core.openStream(method: "GET", path: "/events", query: [("since", since)])
        let chunks = stream.chunks
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SSEParser()
                do {
                    for try await chunk in chunks {
                        for message in parser.feed(chunk) {
                            let event = try HejoEvent.decode(name: message.event ?? "message", data: Data(message.data.utf8))
                            continuation.yield(StreamedEvent(id: message.id, event: event))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: HejoError.fromTransport(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
