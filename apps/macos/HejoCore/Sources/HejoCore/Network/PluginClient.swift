import Foundation

extension DeletedResource {
    func confirmedDeletion(of expectedID: String) throws -> DeletedResource {
        guard deleted, id == expectedID else { throw HejoError.decoding("삭제 응답이 요청과 일치하지 않습니다.") }
        return self
    }
}

/// `hejo_app` 플러그인 클라이언트. 계약 4절 경로 표의 모든 경로를 메서드로 둔다.
/// 베이스 URL과 인증 헤더를 주입받고, `?profile=`은 붙이지 않는다(계약 1.3절).
public struct PluginClient: Sendable {
    /// 같은 연결을 공유하는 창은 복사된 클라이언트의 식별자를 유지한다. 재연결하면 새로 발급한다.
    public let connectionID = UUID()
    let core: HTTPCore
    /// 압축을 기다리는 시간(초). 서버가 먼저 답하도록 서버의 상한(705초)보다 길게 둔다.
    static let compressTimeout: TimeInterval = 720
    /// 고용을 기다리는 시간(초). 서버가 프로필을 복제하고 비우는 명령을 차례로 부른다.
    static let hireTimeout: TimeInterval = 60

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
        let response = try await core.execute(method: "GET", path: "/health")
        let health = try core.decode(PluginHealth.self, from: response)
        ServerDisplayClock.observe(response.header("Date"))
        return health
    }

    // MARK: projects

    public func projects(limit: Int? = nil, before: String? = nil, after: String? = nil) async throws -> Page<Project> {
        try await core.getJSON(Page<Project>.self, path: "/projects", query: pageQuery(limit: limit, before: before, after: after))
    }

    /// 프로젝트 만들기. `workspacePath`가 `nil`이면 키를 빼고 서버가 `~/HEJO/<이름>` 기본 폴더를 만든다.
    /// 값이 있는데 홈 밖·없음·폴더 아님이면 `.invalidWorkspace`, 다른 프로젝트가 쓰면 `.conflict(.workspaceInUse, _)`.
    public func createProject(
        name: String, description: String? = nil, members: [String]? = nil, lead: String? = nil,
        workspacePath: String? = nil
    ) async throws -> Project {
        struct Body: Encodable {
            let name: String
            let description: String?
            let members: [String]?
            let lead: String?
            let workspacePath: String?
            enum CodingKeys: String, CodingKey {
                case name, description, members, lead
                case workspacePath = "workspace_path"
            }
        }
        return try await core.sendJSON(
            Project.self, method: "POST", path: "/projects",
            body: Body(name: name, description: description, members: members, lead: lead, workspacePath: workspacePath))
    }

    public func project(id: String) async throws -> Project {
        try await core.getJSON(Project.self, path: "/projects/\(pathSegment(id))")
    }

    /// 이름·설명 수정. 서버는 하나 이상을 요구한다(둘 다 `nil`이면 서버가 `invalid_request`).
    /// `workspacePath`는 작업 폴더 바꾸기다(`.invalidWorkspace`·`.conflict(.workspaceInUse, _)`, 진행 중인 전달이 있으면 `.conflict(.projectBusy, _)`).
    public func updateProject(
        id: String, name: String? = nil, description: String? = nil, workspacePath: String? = nil
    ) async throws -> Project {
        struct Body: Encodable {
            let name: String?
            let description: String?
            let workspacePath: String?
            enum CodingKeys: String, CodingKey {
                case name, description
                case workspacePath = "workspace_path"
            }
        }
        return try await core.sendJSON(
            Project.self, method: "PATCH", path: "/projects/\(pathSegment(id))",
            body: Body(name: name, description: description, workspacePath: workspacePath))
    }

    public func deleteProject(id: String) async throws -> DeletedResource {
        try await core.sendJSON(
            DeletedResource.self, method: "DELETE", path: "/projects/\(pathSegment(id))")
            .confirmedDeletion(of: id)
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

    /// 고객 채널 연결(10단계, 통째로 바꿈·멱등). `profile`은 그 프로젝트의 멤버여야 하고(아니면 `.notAMember`),
    /// `sources`는 `instagram`·`naver_talk`의 비지 않은 부분집합이다(아니면 `.invalidValue`).
    /// 그 프로필이 다른 프로젝트에 이미 연결돼 있으면 `.conflict(.customerChannelInUse, _)`. 이벤트는 없다(응답의 `Project`로 갱신한다).
    public func connectCustomerChannel(projectID: String, profile: String, sources: [String]) async throws -> Project {
        struct Body: Encodable { let profile: String; let sources: [String] }
        return try await core.sendJSON(
            Project.self, method: "PUT", path: "/projects/\(pathSegment(projectID))/customer-channel",
            body: Body(profile: profile, sources: sources))
    }

    /// 고객 채널 연결 해제(10단계, 멱등). 이미 만들어진 고객 주제와 메시지는 그대로 둔다.
    public func disconnectCustomerChannel(projectID: String) async throws -> Project {
        try await core.sendJSON(
            Project.self, method: "DELETE", path: "/projects/\(pathSegment(projectID))/customer-channel")
    }

    // MARK: fs

    /// 작업 폴더 자동완성: 접두의 부모 폴더 안에서 이름이 접두 끝 부분으로 시작하는 폴더만(최대 20개).
    /// 홈 밖이면 `.invalidWorkspace`, 부모 폴더가 없으면 빈 `items`.
    public func fsComplete(path: String) async throws -> FSCompletion {
        try await core.getJSON(FSCompletion.self, path: "/fs/complete", query: [("path", path)])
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

    /// 주제와 첫 글을 한 번에 만든다(`POST /projects/{project_id}/topics/start {text, to?, attachments?, client_message_id?}`, hejo-v1-2).
    /// `nil`·빈 배열인 `to`·`attachments`와 `nil`인 `clientMessageID`는 본문에서 뺀다. `mode`는 보내지 않는다.
    /// 같은 `(project_id, clientMessageID)`의 재전송은 24시간 동안 처음 응답을 돌려받거나 삭제된 주제면 `topic_deleted`로 거절된다.
    /// 실패는 **`TopicStartFailure`로만** 던진다: 계약상의 쓰기 전 거절만 `.rejected`, 그 밖은 `.unknown`.
    /// `financeContext`(V7.4)는 내장 금융 공간에서 시작할 때만 싣는다. `nil`이면 키가 없다.
    /// `retryAfterUnknown`은 응답 분류에만 쓴다. 재전송의 모델 검사 실패로 첫 요청의 성공 여부를 알 수 없다.
    /// `secret`은 참일 때만 키를 싣는다. 모르는 서버는 `400`(`details.field: "secret"`)으로 거절하고 아무것도 만들지 않는다.
    public func startTopic(
        projectID: String, text: String, to: [String]? = nil, attachments: [TopicStartAttachment] = [],
        clientMessageID: String? = nil, financeContext: FinanceContext? = nil, artifactContext: ArtifactContext? = nil,
        secret: Bool = false, settings: [String: TopicStartSettings] = [:], retryAfterUnknown: Bool = false
    ) async throws -> TopicStartResult {
        struct File: Encodable {
            let name: String
            let mime: String
            let dataBase64: String
            enum CodingKeys: String, CodingKey {
                case name, mime
                case dataBase64 = "data_base64"
            }
        }
        struct Body: Encodable {
            let text: String
            let to: [String]?
            let attachments: [File]?
            let clientMessageID: String?
            let financeContext: FinanceContext?
            let artifactContext: ArtifactContext?
            let secret: Bool?
            let settings: [String: TopicStartSettings]?
            enum CodingKeys: String, CodingKey {
                case text, to, attachments, secret, settings
                case clientMessageID = "client_message_id"
                case financeContext = "finance_context"
                case artifactContext = "artifact_context"
            }
        }
        let files = attachments.map { File(name: $0.name, mime: $0.mime, dataBase64: $0.data.base64EncodedString()) }
        let body: Data
        do {
            body = try HTTPCore.encodeBody(Body(
                text: text, to: (to?.isEmpty ?? true) ? nil : to, attachments: files.isEmpty ? nil : files,
                clientMessageID: clientMessageID, financeContext: financeContext, artifactContext: artifactContext,
                secret: secret ? true : nil, settings: settings.isEmpty ? nil : settings))
        } catch {
            // 요청을 보내기 전의 실패다(서버는 아무것도 받지 않았다).
            throw TopicStartFailure.rejected((error as? HejoError) ?? .unexpected("요청 본문을 만들지 못했다"))
        }
        return try await startTopic(projectID: projectID, body: body, retryAfterUnknown: retryAfterUnknown)
    }

    /// 본문을 그대로 보내는 시작 요청(분류는 위와 같다. 타입 있는 인자로 만들 수 없는 예시 재생에도 쓴다).
    func startTopic(projectID: String, body: Data, retryAfterUnknown: Bool = false) async throws -> TopicStartResult {
        let response: HTTPResponse
        do {
            response = try await core.sendRaw(method: "POST", path: "/projects/\(pathSegment(projectID))/topics/start", body: body)
        } catch let error as HejoError {
            throw TopicStartFailure.unknown(error)
        } catch {
            // 취소 등: 요청이 서버에 닿았는지 알 수 없다.
            throw TopicStartFailure.unknown(.unexpected(String(describing: type(of: error))))
        }
        guard (200..<300).contains(response.status) else {
            throw TopicStartFailure.classify(status: response.status, body: response.body, retryAfterUnknown: retryAfterUnknown)
        }
        do {
            return try core.decode(TopicStartResult.self, from: response)
        } catch {
            throw TopicStartFailure.unknown((error as? HejoError) ?? .decoding("TopicStartResult"))
        }
    }

    public func topic(id: String) async throws -> Topic {
        try await core.getJSON(Topic.self, path: "/topics/\(pathSegment(id))")
    }

    /// 주제 영구 삭제(대화·첨부·헤드 기억 포함, 되돌릴 수 없음). 진행 중인 일이 있으면 `HejoError.conflict(.topicBusy, _)`.
    public func deleteTopic(id: String) async throws -> DeletedResource {
        try await core.sendJSON(DeletedResource.self, method: "DELETE", path: "/topics/\(pathSegment(id))")
            .confirmedDeletion(of: id)
    }

    /// 주제 보관(멱등). 진행 중인 일이 있으면 `HejoError.conflict(.topicBusy, _)`.
    public func archiveTopic(id: String) async throws -> Topic {
        try await core.sendJSON(
            Topic.self, method: "POST", path: "/topics/\(pathSegment(id))/archive")
    }

    /// 제목 바꾸기(공백 정리 뒤 1~120자). 보관된 주제는 `.conflict(.topicArchived, _)`. 성공하면 `topic.updated`(reason `renamed`)가 나간다.
    public func renameTopic(id: String, title: String) async throws -> Topic {
        struct Body: Encodable { let title: String }
        return try await core.sendJSON(
            Topic.self, method: "PATCH", path: "/topics/\(pathSegment(id))", body: Body(title: title))
    }

    /// 보관 해제(멱등). 이미 보관되지 않은 주제도 `200`이다. 성공하면 `topic.updated`(reason `unarchived`)가 나간다.
    public func unarchiveTopic(id: String) async throws -> Topic {
        try await core.sendJSON(
            Topic.self, method: "POST", path: "/topics/\(pathSegment(id))/unarchive")
    }

    public func setTopicPinned(id: String, pinned: Bool) async throws -> Topic {
        try await core.sendJSON(
            Topic.self, method: "PUT", path: "/topics/\(pathSegment(id))/pin", body: ["pinned": pinned])
    }

    // MARK: 주제 묶음(계약 6절)

    /// 프로젝트의 묶음과 지난 주제 분류의 진행. 모르는 서버이면 `HejoError.isUnsupportedByServer`다.
    public func topicGroups(projectID: String) async throws -> TopicGroupOverview {
        try await core.getJSON(TopicGroupOverview.self, path: "/projects/\(pathSegment(projectID))/topic-groups")
    }

    /// 묶음이나 소속을 바꾼다. `revision`이 지금 값과 다르면 `revision_conflict`이고 아무것도 바뀌지 않는다.
    public func changeTopicGroups(projectID: String, revision: Int, _ change: TopicGroupChange) async throws -> TopicGroupOverview {
        try await core.sendJSON(
            TopicGroupOverview.self, method: "POST", path: "/projects/\(pathSegment(projectID))/topic-groups",
            body: TopicGroupChangeBody(revision: revision, change: change))
    }

    /// 지난 주제의 제목을 정리 담당 모델에 물어 묶는다. 사용자가 누를 때만 부른다. 같은 `requestID`의 재전송은 같은 작업을 돌려받는다.
    public func classifyTopics(projectID: String, revision: Int, requestID: String) async throws -> TopicGroupJob {
        struct Body: Encodable { let revision: Int; let request_id: String }
        struct Result: Decodable { let job: TopicGroupJob }
        return try await core.sendJSON(
            Result.self, method: "POST", path: "/projects/\(pathSegment(projectID))/topic-groups/classify",
            body: Body(revision: revision, request_id: requestID)).job
    }

    /// 진행 중·새 글 주제, 고정한 주제, 최근 대화를 이 순서로 한 번에 읽는다. 서버가 주는 최대 개수(100)까지이고 고정한 주제는 늘 온다.
    public func priorityTopics(projectID: String) async throws -> [Topic] {
        struct List: Decodable { let items: [Topic] }
        return try await core.getJSON(List.self, path: "/recent-topics",
                                      query: [("project_id", projectID), ("priority", "true"), ("limit", "100")]).items
    }

    /// 주제별 마지막 새 글 순번(계약 6절).
    public func unreadTopics() async throws -> [String: (projectID: String, seq: Int)] {
        struct Row: Decodable { let topic_id, project_id: String; let seq: Int }
        struct List: Decodable { let items: [Row] }
        let list = try await core.getJSON(List.self, path: "/unread-topics")
        return Dictionary(list.items.map { ($0.topic_id, ($0.project_id, $0.seq)) }, uniquingKeysWith: { _, last in last })
    }

    /// 그 순번까지 읽었다고 적는다(멱등, 서버의 읽은 자리는 앞으로만 간다). 이벤트는 없다.
    public func markTopicRead(id: String, through seq: Int) async throws {
        _ = try await core.execute(
            method: "POST", path: "/topics/\(pathSegment(id))/read", body: try HTTPCore.encodeBody(["seq": seq]))
    }

    // MARK: messages

    /// 최신 페이지에 대기열을 함께 읽을 때는 커서 없이 `includeQueue`를 켠다.
    public func messages(
        topicID: String, limit: Int? = nil, before: String? = nil, after: String? = nil, includeQueue: Bool = false
    ) async throws -> Page<Message> {
        try await core.getJSON(
            Page<Message>.self, path: "/topics/\(pathSegment(topicID))/messages",
            query: pageQuery(limit: limit, before: before, after: after) + [("include_queue", includeQueue ? "1" : nil)])
    }

    /// 현재 주제의 일반 전달 대기열. 구판에서 키가 없으면 nil, 활성 전달이 없으면 빈 배열이다.
    public func deliveryQueue(topicID: String) async throws -> [Delivery]? {
        struct Snapshot: Decodable { let delivery_queue: [Delivery]? }
        return try await core.getJSON(
            Snapshot.self, path: "/topics/\(pathSegment(topicID))/messages",
            query: [("include_queue", "1"), ("limit", "1")]).delivery_queue
    }

    /// 메시지 전송 `{text, to?, client_message_id?, attachments?, mode?}`(`nil`인 키는 본문에서 뺀다).
    /// `to`가 멘션의 유일한 출처다(본문의 `@이름`은 서버가 해석하지 않는다).
    /// 받을 직원이 없으면 `.noRecipient`, 멤버가 아니면 `.notAMember`가 던져지고 아무것도 저장되지 않는다.
    /// `clientMessageID`(1~64자)가 같은 재전송은 24시간 동안 처음 응답을 그대로 돌려받는다(멱등).
    /// `attachments`는 `uploadAttachment`가 돌려준 id들이다. `mode` 기본은 서버의 `queue`.
    /// `financeContext`(V7.4)는 내장 금융 공간의 주제에만 싣는다(일반 주제에 보내면 `.invalidRequest`). `nil`이면 키가 없다.
    /// `voice`는 관제실 주제에서 헤드 한 명에게 말로 보낼 때만 싣는다(아니면 `.invalidRequest`).
    /// `customerCardID`는 직접 누른 고객 버튼의 원본 카드 메시지 번호다.
    public func sendMessage(
        topicID: String, text: String, to: [String]? = nil, clientMessageID: String? = nil,
        attachments: [String]? = nil, mode: SendMode? = nil, financeContext: FinanceContext? = nil,
        voice: VoiceSend? = nil, artifactContext: ArtifactContext? = nil, customerCardID: String? = nil
    ) async throws -> SendResult {
        struct Body: Encodable {
            let text: String
            let to: [String]?
            let clientMessageID: String?
            let attachments: [String]?
            let mode: SendMode?
            let financeContext: FinanceContext?
            let voice: VoiceSend?
            let artifactContext: ArtifactContext?
            let customerCardID: String?
            let deviceChannel: String?
            let deviceVersion: Int?
            let deviceWorkspace: String?
            enum CodingKeys: String, CodingKey {
                case text, to, attachments, mode, voice
                case deviceChannel = "device_channel"
                case deviceVersion = "device_version", deviceWorkspace = "device_workspace"
                case clientMessageID = "client_message_id"
                case financeContext = "finance_context"
                case artifactContext = "artifact_context"
                case customerCardID = "customer_card_id"
            }
        }
        let device = deviceServerKey.flatMap { DeviceChannel.binding(for: $0) }
        return try await core.sendJSON(
            SendResult.self, method: "POST", path: "/topics/\(pathSegment(topicID))/messages",
            body: Body(
                text: text, to: to, clientMessageID: clientMessageID, attachments: attachments, mode: mode,
                financeContext: financeContext, voice: voice, artifactContext: artifactContext,
                customerCardID: customerCardID,
                deviceChannel: device?.token, deviceVersion: device?.version, deviceWorkspace: device?.workspace))
    }

    /// 첨부 올리기. 바이트는 base64로 본문에 담아 보낸다(16 MiB 초과는 `.attachmentTooLarge`).
    /// 돌려받은 `Attachment.id`를 `sendMessage(attachments:)`에 넘긴다. 바이트는 어디에도 기록하지 않는다.
    public func uploadAttachment(topicID: String, name: String, mime: String, data: Data) async throws -> Attachment {
        struct Body: Encodable {
            let name: String
            let mime: String
            let dataBase64: String
            enum CodingKeys: String, CodingKey {
                case name, mime
                case dataBase64 = "data_base64"
            }
        }
        return try await core.sendJSON(
            Attachment.self, method: "POST", path: "/topics/\(pathSegment(topicID))/attachments",
            body: Body(name: name, mime: mime, dataBase64: data.base64EncodedString()))
    }

    /// 보낸 사진 읽기(읽기 전용). 같은 주제의 `kind: image` 첨부 바이트를 돌려준다.
    /// 없는 주제는 `.notFound(.topic, _)`, 없거나 다른 주제·만료된 첨부는 `.notFound(.attachment, _)`,
    /// 파일 첨부는 `.invalidRequest`. 바이트는 어디에도 기록하지 않는다(부르는 쪽이 메모리에만 둔다).
    public func attachmentImage(topicID: String, attachmentID: String) async throws -> AttachmentImage {
        try await core.getJSON(
            AttachmentImage.self,
            path: "/topics/\(pathSegment(topicID))/attachments/\(pathSegment(attachmentID))")
    }

    /// 진행 중인 답 중단. `profiles`가 `nil`이면 그 주제의 진행 중 전달 전부(본문 `{}`).
    /// 대상이 없으면 오류가 아니라 `interrupted == []`다.
    public func interrupt(topicID: String, profiles: [String]? = nil) async throws -> InterruptResult {
        struct Body: Encodable { let profiles: [String]? }
        return try await core.sendJSON(
            InterruptResult.self, method: "POST", path: "/topics/\(pathSegment(topicID))/interrupt",
            body: Body(profiles: profiles))
    }

    /// 실패한 전달 다시 시도(본문 `{}`). 같은 사용자 메시지·같은 직원으로 새 전달 한 건이 `queued`로 생기고 `recipientRule == .retry`다.
    /// 실패가 아닌 전달은 `.conflict(.deliveryNotRetryable, _)`, 없는 전달은 `.notFound(.delivery, _)`.
    public func retryDelivery(id: String) async throws -> SendResult {
        struct Body: Encodable {}
        return try await core.sendJSON(
            SendResult.self, method: "POST", path: "/deliveries/\(pathSegment(id))/retry", body: Body())
    }

    // MARK: pending

    public func pending(projectID: String? = nil, topicID: String? = nil, kind: PendingKind? = nil) async throws -> PendingList {
        try await core.getJSON(
            PendingList.self, path: "/pending",
            query: [("project_id", projectID), ("topic_id", topicID), ("kind", kind?.rawValue)])
    }

    /// 허락 응답. 이미 응답된 요청이면 `.conflict(.alreadyResolved, _)`.
    /// `scope: .agent`는 `agentGrant`가 있는 허락에 `.allowAlwaysTopic`과 함께만 보낸다(아니면 `.invalidRequest`). `nil`이면 키가 없다.
    public func respond(
        pendingID: String, choice: ApprovalChoice, scope: ApprovalScope? = nil
    ) async throws -> PendingResolution {
        struct Body: Encodable {
            let choice: ApprovalChoice
            let scope: ApprovalScope?
        }
        return try await core.sendJSON(
            PendingResolution.self, method: "POST", path: "/pending/\(pathSegment(pendingID))/respond",
            body: Body(choice: choice, scope: scope))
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

    /// 직원 정보(이름·역할·도구·스킬). Hermes에 없는 프로필은 `.notFound(.profile, _)`.
    public func agentInfo(profile: String) async throws -> AgentInfo {
        try await core.getJSON(AgentInfo.self, path: "/agents/\(pathSegment(profile))")
    }

    /// 그 (주제, 직원) 세션의 대화 압축(본문 `{}`). 진행 중인 전달이 있으면 `.conflict(.agentBusy, _)`.
    /// 세션이 없으면 `compressed == false`. 응답의 `context`가 갱신된 사용량이다.
    public func compress(topicID: String, profile: String) async throws -> CompressResult {
        struct Body: Encodable {}
        return try await core.sendJSON(
            CompressResult.self, method: "POST", path: settingsPath(topicID, profile, "compress"), body: Body(),
            timeout: Self.compressTimeout)
    }

    // MARK: agents · 설정 창(7단계)

    /// 직원 목록(`GET /agents`): Hermes 프로필의 이름·표시 이름·역할.
    public func agents() async throws -> [AgentSummary] {
        struct List: Decodable { let items: [AgentSummary] }
        return try await core.getJSON(List.self, path: "/agents").items
    }

    /// 직원 사진(`GET /agents/{profile}/avatar`, 본문은 PNG 바이트). 사진이 없으면(`404 avatar_not_found`) `.noPicture`.
    /// 없는 프로필은 `.notFound(.profile, _)`, 그 밖의 실패도 그대로 던진다. 바이트는 어디에도 기록하지 않는다.
    public func agentAvatar(profile: String) async throws -> AgentAvatar {
        do {
            let response = try await core.execute(
                method: "GET", path: "/agents/\(pathSegment(profile))/avatar", accept: "image/png")
            return .png(response.body)
        } catch HejoError.notFound(.avatar, _) {
            return .noPicture
        }
    }

    /// 직원 설정 읽기(`GET /agents/{profile}/config`). 없는 프로필은 `.notFound(.profile, _)`.
    public func agentConfig(profile: String) async throws -> AgentConfig {
        try await core.getJSON(AgentConfig.self, path: "/agents/\(pathSegment(profile))/config")
    }

    /// 직원 설정 부분 저장(`PUT /agents/{profile}/config`). 서버가 바뀐 설정을 다시 읽어 돌려준다.
    /// `update`의 `nil` 항목은 본문에서 빠지고, 추론의 `.some(nil)`(`AgentConfigUpdate.clearReasoning`)은 명시적 `null`이다(모델은 null을 보낼 수 없다).
    /// Hermes가 확인을 요구하면(비싼 모델 등) `.conflict(.confirmationRequired, _)`(`serverMessage.message`에 안내문)가 던져지고
    /// 아무것도 바뀌지 않는다. 사용자가 확인하면 같은 `update`에 `confirm: true`로 다시 부른다.
    /// `confirm`이 `false`이면 본문에 `confirm` 키를 넣지 않는다. 값이 규칙 밖이면(`approvals.timeout` 1~3600 밖 등) `.invalidValue`.
    public func updateAgentConfig(
        profile: String, update: AgentConfigUpdate, confirm: Bool = false
    ) async throws -> AgentConfig {
        struct Body: Encodable {
            let update: AgentConfigUpdate
            let confirm: Bool
            enum CodingKeys: String, CodingKey { case confirm }
            func encode(to encoder: Encoder) throws {
                try update.encode(to: encoder)
                if confirm {
                    var c = encoder.container(keyedBy: CodingKeys.self)
                    try c.encode(true, forKey: .confirm)
                }
            }
        }
        return try await core.sendJSON(
            AgentConfig.self, method: "PUT", path: "/agents/\(pathSegment(profile))/config",
            body: Body(update: update, confirm: confirm))
    }

    /// 직원 단위 허용 목록(`GET /agents/{profile}/grants`, 최근 것부터). 없는 프로필은 `.notFound(.profile, _)`.
    public func agentGrants(profile: String) async throws -> AgentGrantList {
        try await core.getJSON(AgentGrantList.self, path: "/agents/\(pathSegment(profile))/grants")
    }

    /// 직원 단위 허용 취소(`DELETE /agents/{profile}/grants/{grant_id}`, 멱등). 남은 목록을 돌려준다.
    public func deleteAgentGrant(profile: String, id: String) async throws -> AgentGrantList {
        try await core.sendJSON(
            AgentGrantList.self, method: "DELETE",
            path: "/agents/\(pathSegment(profile))/grants/\(pathSegment(id))")
    }

    /// 도구 묶음 켜기·끄기(`PUT /agents/{profile}/toolsets/{name}`). Hermes 목록에 없는 이름은 `.invalidValue`(`details["field"] == "name"`).
    public func setToolset(profile: String, name: String, enabled: Bool) async throws -> AgentToolset {
        struct Body: Encodable { let enabled: Bool }
        return try await core.sendJSON(
            AgentToolset.self, method: "PUT",
            path: "/agents/\(pathSegment(profile))/toolsets/\(pathSegment(name))", body: Body(enabled: enabled))
    }

    /// 스킬 켜기·끄기(`PUT /agents/{profile}/skills/{name}`). 없는 이름은 `.invalidValue`.
    public func setSkill(profile: String, name: String, enabled: Bool) async throws -> AgentSkill {
        struct Body: Encodable { let enabled: Bool }
        return try await core.sendJSON(
            AgentSkill.self, method: "PUT",
            path: "/agents/\(pathSegment(profile))/skills/\(pathSegment(name))", body: Body(enabled: enabled))
    }

    /// 새 프로젝트 기본 작업 폴더 루트(`GET /settings`).
    public func workspaceSettings() async throws -> WorkspaceSettings {
        try await core.getJSON(WorkspaceSettings.self, path: "/settings")
    }

    /// 루트 바꾸기(`PUT /settings {workspace_root}`). 홈 아래 폴더여야 하고 없으면 서버가 만든다. 아니면 `.invalidWorkspace`.
    public func updateWorkspaceSettings(root: String) async throws -> WorkspaceSettings {
        struct Body: Encodable {
            let workspaceRoot: String
            enum CodingKeys: String, CodingKey { case workspaceRoot = "workspace_root" }
        }
        return try await core.sendJSON(
            WorkspaceSettings.self, method: "PUT", path: "/settings", body: Body(workspaceRoot: root))
    }

    /// 직원 답 서식 안내 켜기·끄기(`PUT /settings {format_guide}`, 부분 저장이라 본문에 그 키만). 다음 전달부터 반영된다.
    /// 불리언이 아니면 서버가 `400 invalid_value`(`.invalidValue`)를 돌려준다.
    public func updateFormatGuide(_ on: Bool) async throws -> WorkspaceSettings {
        struct Body: Encodable {
            let formatGuide: Bool
            enum CodingKeys: String, CodingKey { case formatGuide = "format_guide" }
        }
        return try await core.sendJSON(
            WorkspaceSettings.self, method: "PUT", path: "/settings", body: Body(formatGuide: on))
    }

    private func settingsPath(_ topicID: String, _ profile: String, _ leaf: String) -> String {
        "/topics/\(pathSegment(topicID))/agents/\(pathSegment(profile))/\(leaf)"
    }

    // MARK: hire · summary

    public func hireTemplates() async throws -> HireTemplateList {
        try await core.getJSON(HireTemplateList.self, path: "/hire/templates")
    }

    /// 지정된 고용 템플릿 프로필이 Hermes에서 사라졌으면 `.conflict(.other, _)`(코드 `hire_template_missing`)이고 프로필을 만들지 않는다(V7.5).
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
            body: Body(template: template, name: name, displayName: displayName, projectID: projectID),
            timeout: Self.hireTimeout)
    }

    /// 프로젝트의 토큰 사용량 합계(계약 6절 `GET /projects/{project_id}/usage`): `since` 이후(같은 시각 포함)에 끝난 전달의 토큰 합과 수.
    /// `since`는 `timeZone`의 오프셋을 붙인 ISO 8601 시각으로 보낸다(기본은 기기 시간대). 없는 프로젝트는 `.notFound(.project, _)`.
    public func projectUsage(projectID: String, since: Date, timeZone: TimeZone = .current) async throws -> ProjectUsage {
        try await projectUsage(projectID: projectID, sinceText: Self.isoTimestamp(since, timeZone: timeZone))
    }

    /// `since`를 글자 그대로 보낸다(형식 오류 예시 재생용).
    func projectUsage(projectID: String, sinceText: String) async throws -> ProjectUsage {
        try await core.getJSON(
            ProjectUsage.self, path: "/projects/\(pathSegment(projectID))/usage", query: [("since", sinceText)])
    }

    /// `2026-01-01T00:00:00+09:00`(UTC면 `Z`) 모양. 초 미만은 버린다.
    static func isoTimestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    /// 오늘 이륙(DEPARTED 전환) 수. `utcOffsetMinutes`는 −840…840.
    public func summary(utcOffsetMinutes: Int? = nil) async throws -> Summary {
        try await core.getJSON(
            Summary.self, path: "/summary", query: [("utc_offset_minutes", utcOffsetMinutes.map(String.init))])
    }

    // MARK: app release

    /// 서버에 게시된 최신 앱 빌드(계약 6절 앱 자체 갱신). 게시된 것이 없으면 `.notFound(.appRelease, _)`.
    public func appRelease() async throws -> AppRelease {
        try await core.getJSON(AppRelease.self, path: "/app/release")
    }

    /// 게시된 앱 압축 파일을 `file`에 내려받는다. `build`가 더는 지금 빌드가 아니면 `.conflict(.appReleaseChanged, _)`,
    /// 본문이 `maxBytes`를 넘으면 `DownloadLimitExceeded`. 크기·해시 확인은 호출자의 몫이다. 쓴 바이트 수를 돌려준다.
    @discardableResult
    public func downloadAppRelease(
        build: String, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) async throws -> Int64 {
        try await core.download(
            path: "/app/release/archive", query: [("build", build)], accept: "application/zip",
            to: file, maxBytes: maxBytes, progress: progress)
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
                            let name = message.event ?? "message"
                            // 읽을 수 없는 모양은 건너뛰되 `id`는 넘긴다. 던지면 다시 연결할 때마다 같은 이벤트에서 끊긴다.
                            let event = (try? HejoEvent.decode(name: name, data: Data(message.data.utf8))) ?? .unknown(name: name)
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
