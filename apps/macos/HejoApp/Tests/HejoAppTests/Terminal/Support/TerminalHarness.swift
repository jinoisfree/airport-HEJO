// 터미널 화면 모델을 모의 서버에 연결해 돌리는 시험 틀. 연결 정보는 메모리 저장소뿐이고 실제 키체인·`~/.hermes`·트랙패드를 쓰지 않는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 응답 JSON 조립기. 모든 ID는 `*_example_N` 대신 시험 안에서 읽기 쉬운 짧은 literal이다(값은 실제 서버와 무관하다).
enum Fixture {
    static let ts = "2026-01-01T00:00:00Z"

    static func member(_ profile: String, _ name: String, role: String = "developer", status: String = "STANDBY") -> String {
        #"{"profile":"\#(profile)","display_name":"\#(name)","role":"\#(role)","status":"\#(status)","joined_at":"\#(ts)"}"#
    }

    static let defaultMembers = [
        member("mira", "Mira", role: "writer"), member("nova", "Nova", role: "researcher"), member("atlas", "Atlas"),
    ]

    static func project(
        _ id: String, _ name: String, lead: String? = "atlas", members: [String] = defaultMembers, topics: Int = 2, status: String = "OPEN",
        workspace: String? = nil
    ) -> String {
        let folder = workspace ?? "/srv/example-home/HEJO/\(name)"
        let leadText = lead.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","name":"\#(name)","description":"","lead_profile":\#(leadText),"status":"\#(status)","workspace_path":"\#(folder)","topic_count":\#(topics),"members":[\#(members.joined(separator: ","))],"created_at":"\#(ts)","updated_at":"\#(ts)"}"#
    }

    static func topic(
        _ id: String, project: String = "proj_a", title: String, no: Int, status: String = "DEPARTED", recipient: String? = "atlas",
        archived: Bool = false
    ) -> String {
        let reason = recipient.map { #"{"profile":"\#($0)","reason":"lead"}"# } ?? "null"
        let code = "HJ" + String(format: "%03d", no)
        return #"{"id":"\#(id)","project_id":"\#(project)","title":"\#(title)","flight_no":\#(no),"flight_code":"\#(code)","status":"\#(status)","archived":\#(archived),"agents":["atlas"],"default_recipient":\#(reason),"pending_count":0,"created_at":"\#(ts)","updated_at":"\#(ts)","last_message_at":"\#(ts)"}"#
    }

    static func activity(
        _ id: String, kind: String = "tool", name: String, context: String? = nil, state: String = "done",
        started: String = "2026-01-01T00:00:01Z", ended: String? = "2026-01-01T00:00:03Z"
    ) -> String {
        let contextText = context.map { "\"\($0)\"" } ?? "null"
        let endedText = ended.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","kind":"\#(kind)","name":"\#(name)","label":"\#(name)","context":\#(contextText),"state":"\#(state)","started_at":"\#(started)","ended_at":\#(endedText)}"#
    }

    static func message(
        _ id: String, topic: String = "topic_a", seq: Int, user: Bool = false, profile: String = "atlas", text: String,
        state: String = "completed", delivery: String? = nil, cleared: Bool = false, activities: [String] = [],
        created: String = ts
    ) -> String {
        let author = user ? "null" : "\"\(profile)\""
        let deliveryText = (delivery ?? (user ? nil : "dlv_\(id)")).map { "\"\($0)\"" } ?? "null"
        let recipients = user ? #"["atlas"]"# : "null"
        return #"{"id":"\#(id)","topic_id":"\#(topic)","seq":\#(seq),"author_kind":"\#(user ? "user" : "agent")","author_profile":\#(author),"delivery_id":\#(deliveryText),"text":"\#(text)","state":"\#(state)","recipients":\#(recipients),"cleared":\#(cleared),"error":null,"created_at":"\#(created)","completed_at":"\#(ts)","activities":[\#(activities.joined(separator: ","))],"activities_truncated":false}"#
    }

    static func delivery(_ id: String, message: String, profile: String = "atlas", state: String, reply: String? = nil) -> String {
        let replyText = reply.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(id)","message_id":"\#(message)","recipient_profile":"\#(profile)","topic_session_id":"tsess_1","state":"\#(state)","reply_message_id":\#(replyText),"error":null}"#
    }

    static func sendResult(message: String, deliveries: [String], rule: String = "lead") -> String {
        #"{"message":\#(message),"deliveries":[\#(deliveries.joined(separator: ","))],"recipient_rule":"\#(rule)"}"#
    }

    static func page(_ items: [String], before: String? = nil, after: String? = nil, counts: String? = nil) -> String {
        let beforeText = before.map { "\"\($0)\"" } ?? "null"
        let afterText = after.map { "\"\($0)\"" } ?? "null"
        let countsText = counts.map { #","counts":\#($0)"# } ?? ""
        return #"{"items":[\#(items.joined(separator: ","))],"page":{"limit":30,"before":\#(beforeText),"after":\#(afterText),"bytes_capped":false}\#(countsText)}"#
    }

    static let counts = #"{"all":2,"active":1,"done":1}"#

    static func settings(
        topic: String = "topic_a", profile: String = "atlas", model: String = "model-example-1", reasoning: String = "High",
        permission: String = "Ask", permissionApplied: Bool = true
    ) -> String {
        #"{"topic_id":"\#(topic)","profile":"\#(profile)","model":{"value":{"provider":"example-provider","id":"\#(model)"},"applied":true},"reasoning":{"value":"\#(reasoning)","applied":true},"permission":{"value":"\#(permission)","applied":\#(permissionApplied)},"updated_at":"\#(ts)"}"#
    }

    static let models = #"{"agent":"atlas","current":{"provider":"example-provider","id":"model-example-1"},"models":[{"provider":"example-provider","provider_name":"Example Provider","id":"model-example-1","label":"model-example-1","context_window":200000},{"provider":"example-provider","provider_name":"Example Provider","id":"model-example-2","label":"model-example-2","context_window":null}]}"#

    static func context(topic: String = "topic_a", profile: String = "atlas", used: String = "12840", limit: String = "200000", percent: String = "6") -> String {
        #"{"topic_id":"\#(topic)","profile":"\#(profile)","used":\#(used),"limit":\#(limit),"percent":\#(percent),"estimated":false,"source":"hermes_usage","updated_at":"\#(ts)"}"#
    }

    static func approval(_ id: String, project: String = "proj_a", topic: String) -> String {
        #"{"id":"\#(id)","kind":"approval","state":"pending","project_id":"\#(project)","topic_id":"\#(topic)","flight_code":"HJ001","profile":"atlas","delivery_id":"dlv_1","tool_name":"terminal","command":"ls","description":"목록 보기","pattern_key":null,"choices":["allow_once","allow_always_topic","deny"],"created_at":"\#(ts)"}"#
    }

    static func question(_ id: String, project: String = "proj_a", topic: String) -> String {
        #"{"id":"\#(id)","kind":"question","state":"pending","project_id":"\#(project)","topic_id":"\#(topic)","flight_code":"HJ001","profile":"nova","delivery_id":"dlv_2","questions":[{"qid":"q1","question":"어느 쪽?","choices":["월별","카테고리별"],"multi_select":true},{"qid":"q2","question":"메모","choices":null,"multi_select":false}],"created_at":"\#(ts)"}"#
    }

    static func pendingList(_ items: [String]) -> String { #"{"items":[\#(items.joined(separator: ","))],"count":\#(items.count),"truncated":false}"# }

    /// `epoch`가 다르면 앱은 다른 서버로 본다.
    static func health(epoch: String, split: Bool? = nil) -> String {
        let flag = split.map { #","supports_reply_split":\#($0)"# } ?? ""
        return #"{"plugin":"hejo_app","version":"1.0.0","contract_version":"1","schema_version":2,"db_epoch":"\#(epoch)"\#(flag)}"#
    }

    /// 기본 장면: 헤드 지정 없음, 프로젝트 2쪽(A·B / C), 프로젝트 A의 주제 둘(첫 주제 topic_a가 선택된다), 주제 A의 대화(사용자 질문 + 도구·스킬을 쓴 직원 답).
    static func installStandard(_ server: MockHejoServer) {
        server.route("GET", "/api/status", .ok(#"{"version":"1.0.2","auth_required":true,"profiles":["default"]}"#))
        server.route("GET", "/api/auth/me", .ok(#"{"user_id":"user_example_1","email":"user@example.com","display_name":"Example User","org_id":null,"provider":"example-password","expires_at":null}"#))
        server.plugin("GET", "/health", .ok(health(epoch: server.epoch)))
        server.plugin("GET", "/head", .ok(ControlRoomScene.head(assigned: false)))
        server.plugin("GET", "/projects") { request in
            if request.query["after"] == "cur_p2" { return .ok(page([project("proj_c", "블로그 연재", lead: nil, members: [member("mira", "Mira", role: "writer")])])) }
            return .ok(page([project("proj_a", "랜딩 페이지"), project("proj_b", "가계부 자동화", lead: nil, members: [member("nova", "Nova", role: "researcher")])], after: "cur_p2"))
        }
        server.plugin("GET", "/projects/proj_a/topics", .ok(page(
            [topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING"), topic("topic_b", title: "견적 정리", no: 2)], counts: counts)))
        server.plugin("GET", "/projects/proj_b/topics", .ok(page([topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")], counts: counts)))
        server.plugin("GET", "/topics/topic_a/messages", .ok(page([
            message("msg_u1", seq: 1, user: true, text: "처음 질문"),
            message("msg_a1", seq: 2, text: "표로 정리했어요", activities: [
                activity("act_1", name: "web_search", context: "경쟁 사이트 비교"),
                activity("act_2", kind: "skill", name: "skill_view", context: "screenshot-compare", started: "2026-01-01T00:01:00Z", ended: "2026-01-01T00:01:05Z"),
            ]),
        ])))
        server.plugin("GET", "/topics/topic_b/messages", .ok(page([])))
        server.plugin("GET", "/topics/topic_z/messages", .ok(page([])))
        server.plugin("GET", "/topics/topic_a", .ok(topic("topic_a", title: "헤드라인 후보", no: 1, status: "BOARDING")))
        server.plugin("GET", "/topics/topic_b", .ok(topic("topic_b", title: "견적 정리", no: 2)))
        server.plugin("GET", "/topics/topic_z", .ok(topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")))
        server.plugin("GET", "/pending", .ok(pendingList([])))
        server.plugin("GET", "/summary", .ok(#"{"date":"2026-01-01","utc_offset_minutes":0,"departed_today":3}"#))
        server.plugin("GET", "/topics/topic_a/agents/atlas/settings", .ok(settings()))
        server.plugin("GET", "/topics/topic_a/agents/atlas/context", .ok(context()))
        server.plugin("GET", "/models", .ok(models))
        server.plugin("GET", "/topics/topic_b/agents/atlas/settings", .ok(settings(topic: "topic_b")))
        server.plugin("GET", "/topics/topic_b/agents/atlas/context", .ok(context(topic: "topic_b")))
    }
}

/// 조건이 참이 될 때까지 기다린다(모델의 비동기 작업이 끝나는 것을 보는 용도).
/// 전체 시험을 병렬로 돌릴 때 부하로 느려져도 흔들리지 않게 한도를 넉넉히(20초) 둔다. 조건이 참이 되면 바로 돌아오므로 평소 시간은 그대로다.
@MainActor
func waitUntil(timeout: Duration = .seconds(20), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// 메모리 주소 저장소(UserDefaults를 쓰지 않는다).
final class ScenarioAddressStore: ConnectionAddressStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    init(_ value: String? = nil) { self.value = value }
    func load() -> String? { lock.withLock { value } }
    func save(_ address: String) { lock.withLock { value = address } }
}

/// 클립보드 대역(H6).
@MainActor
final class RecordingClipboard: Clipboard {
    private(set) var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
}

/// Finder 열기 대역(G6).
@MainActor
final class RecordingRevealer: FileRevealer {
    private(set) var revealed: [String] = []
    func reveal(path: String) { revealed.append(path) }
}

@MainActor
struct TerminalHarness {
    let server: MockHejoServer
    let model: TerminalModel
    /// 설정 창 값(채팅 탭·동작 줄이기)을 담는 임시 저장소. 실제 `UserDefaults.standard`를 쓰지 않는다.
    let settings: UserDefaults
    /// 설정 변경 알림(`.hejoSettingsDidChange`)이 오가는 이 시험 전용 센터.
    let center: NotificationCenter
    let cleanup: () -> Void

    /// 설정 값을 바꾸고 `.hejoSettingsDidChange`를 올린다(설정 창이 하는 일).
    func change(_ key: String, to value: Any?) {
        settings.set(value, forKey: key)
        center.post(name: .hejoSettingsDidChange, object: nil, userInfo: ["key": key])
    }

    /// 연결하고 첫 프로젝트·첫 주제·대화·이벤트 구독이 모두 준비될 때까지 기다린다(`ready`가 거짓이면 연결만 시작).
    static func make(
        credential: HermesCredential? = .sessionCookie("hermes_session_at=tok_example_1"), ready: Bool = true,
        address: @escaping @autoclosure @Sendable () -> String = "http://127.0.0.1:9119", pushSigning: ApprovalSigning? = nil,
        _ customize: (MockHejoServer) -> Void = { _ in }, makeVoiceEngine: @escaping () -> any VoiceEngine = { WebVoiceEngine() }
    ) async -> TerminalHarness {
        let server = MockHejoServer()
        Fixture.installStandard(server)
        customize(server)
        let connector = HejoConnector(
            baseURL: URL(string: "http://127.0.0.1:9119")!, transport: server, credentialStore: InMemoryCredentialStore(credential))
        let (settings, _, cleanup) = TestDefaults.make("terminal")
        let center = NotificationCenter()
        var dependencies = TerminalDependencies(
            connect: { await connector.connect() },
            login: { provider, username, password in try await connector.login(provider: provider, username: username, password: password) },
            currentAddress: address).memoryPhotos()
        dependencies.pushSigning = pushSigning
        let model = TerminalModel(dependencies: dependencies, settingsDefaults: settings, settingsCenter: center, makeVoiceEngine: makeVoiceEngine)
        model.clipboard = RecordingClipboard()
        model.fileRevealer = RecordingRevealer()
        model.readReporter.idle = { 0 } // 이 Mac의 실제 입력 시각에 따라 요청 수가 달라지지 않게 한다
        model.start()
        let harness = TerminalHarness(server: server, model: model, settings: settings, center: center, cleanup: cleanup)
        if ready { await harness.waitReady() }
        return harness
    }

    func waitReady() async {
        let model = model
        let ready = await waitUntil {
            model.selectedTopicID != nil && model.messages.hasLoadedInitialPage && model.topics.hasLoadedInitialPage
                && model.eventStream == .live && model.attentionCount >= 0 && model.takeoff.todayCount >= 0
        }
        // 대기 목록·이륙 수 요청이 끝날 틈을 한 번 준다.
        let summarized = await waitUntil { server.sent("GET", "/summary").count >= 1 && model.takeoff.todayCount >= 0 }
        if !(ready && summarized) { Issue.record("모델이 준비되지 않았다(연결·첫 목록·이벤트 구독)") }
    }

    /// 현재 주제의 입력창이 가리키는 직원 설정·모델·컨텍스트까지 읽어 둔다(화면이 하는 `composerTargetChanged`).
    func loadComposer() async {
        model.composerTargetChanged(profile: model.composerRecipient.primaryProfile)
        let model = model
        let loaded = await waitUntil { model.composer.settings != nil && model.composer.models != nil && model.composer.context != nil }
        if !loaded { Issue.record("입력창 설정·모델·컨텍스트를 읽지 못했다") }
    }
}
