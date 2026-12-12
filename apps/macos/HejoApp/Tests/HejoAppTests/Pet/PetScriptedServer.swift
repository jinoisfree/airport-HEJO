// 펫 동작 시험이 쓰는 모의 서버(실제 포트·네트워크 없음). 나간 요청의 메서드·경로·본문을 기록하고 정해 둔 응답을 돌려준다.
// 값은 모두 literal(`*_example_N`, 127.0.0.1)이다.
import Foundation
import HejoCore
@testable import HejoApp

struct PetRecordedRequest: Sendable {
    let method: String
    let path: String
    let body: Data
    var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

final class PetScriptedServer: HTTPTransport, @unchecked Sendable {
    typealias Responder = @Sendable (PetRecordedRequest) -> (status: Int, body: String)?

    static let baseURL = URL(string: "http://127.0.0.1:9119")!
    static let token = "tok_example_1"

    private let lock = NSLock()
    private var recorded: [PetRecordedRequest] = []
    private var overrides: [Responder] = []
    var pendingJSON = #"{"items":[],"count":0,"truncated":false}"#
    var messagesJSON = PetScriptedServer.emptyPage

    static let emptyPage = #"{"items":[],"page":{"limit":50,"before":null,"after":null,"bytes_capped":false}}"#

    var requests: [PetRecordedRequest] { lock.withLock { recorded } }
    /// 연결·목록 읽기를 뺀, 펫 동작이 일으킨 쓰기 요청(POST)만.
    var posts: [PetRecordedRequest] { requests.filter { $0.method == "POST" } }
    /// 기본 응답보다 먼저 보는 응답(나중에 더한 것이 먼저).
    func clearOverrides() { lock.withLock { overrides.removeAll() } }
    func override(_ responder: @escaping Responder) { lock.withLock { overrides.insert(responder, at: 0) } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let item = PetRecordedRequest(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", body: request.httpBody ?? Data())
        let chosen: [Responder] = lock.withLock { recorded.append(item); return overrides }
        for responder in chosen { if let reply = responder(item) { return Self.response(reply) } }
        return Self.response(defaultReply(item))
    }

    /// 끝나지 않는 이벤트 스트림(시험이 끝나면 모델이 취소한다).
    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        lock.withLock { recorded.append(PetRecordedRequest(method: "STREAM", path: request.url?.path ?? "", body: Data())) }
        return HTTPStream(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: AsyncThrowingStream { _ in })
    }

    private static func response(_ reply: (status: Int, body: String)) -> HTTPResponse {
        HTTPResponse(status: reply.status, headers: ["Content-Type": "application/json"], body: Data(reply.body.utf8))
    }

    private func defaultReply(_ r: PetRecordedRequest) -> (status: Int, body: String) {
        switch (r.method, r.path) {
        case ("GET", "/api/status"): return (200, #"{"version":"1.0.2","auth_required":true,"profiles":["default"]}"#)
        case ("GET", "/api/auth/me"): return (200, #"{"user_id":"user_example_1","email":"user@example.com","display_name":"Example User","org_id":null,"provider":"example-password","expires_at":null}"#)
        case ("GET", "/api/plugins/hejo_app/health"):
            return (200, #"{"plugin":"hejo_app","version":"1.0.0","contract_version":"1","schema_version":2,"db_epoch":"a1b2"}"#)
        case ("GET", "/api/plugins/hejo_app/projects"): return (200, Self.emptyPage)
        case ("GET", "/api/plugins/hejo_app/pending"): return (200, pendingJSON)
        case ("GET", "/api/plugins/hejo_app/summary"): return (200, #"{"date":"2026-01-01","utc_offset_minutes":0,"departed_today":0}"#)
        case ("GET", _) where r.path.hasSuffix("/messages"): return (200, messagesJSON)
        case ("POST", _) where r.path.hasSuffix("/respond"):
            let id = r.path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            if let answers = r.json?["answers"] as? [String: Any] {
                let encoded = (try? JSONSerialization.data(withJSONObject: answers)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                return (200, #"{"id":"\#(id)","kind":"question","state":"resolved","answers":\#(encoded),"resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#)
            }
            let choice = r.json?["choice"] as? String ?? "allow_once"
            return (200, #"{"id":"\#(id)","kind":"approval","state":"resolved","choice":"\#(choice)","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#)
        case ("POST", _) where r.path.hasSuffix("/messages"):
            let topic = r.path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            return (201, Self.sendResultJSON(topic: topic, text: r.json?["text"] as? String ?? ""))
        default: return (404, #"{"error":{"code":"not_found","message":"없음","details":{}}}"#)
        }
    }

    static func sendResultJSON(topic: String, text: String) -> String {
        #"{"message":{"id":"msg_example_4","topic_id":"\#(topic)","seq":4,"author_kind":"user","author_profile":null,"delivery_id":null,"text":"\#(text)","state":"completed","recipients":["atlas"],"cleared":false,"error":null,"created_at":"2026-01-01T00:10:00Z","completed_at":"2026-01-01T00:10:00Z","activities":[],"activities_truncated":false},"deliveries":[],"recipient_rule":"mention"}"#
    }

    static func approvalJSON(_ id: String) -> String {
        #"{"id":"\#(id)","kind":"approval","state":"pending","project_id":"proj_example_1","topic_id":"topic_example_1","flight_code":"HJ108","profile":"atlas","delivery_id":"dlv_example_4","tool_name":"terminal","command":"rm -rf ./build","description":"빌드 폴더를 지우는 명령","pattern_key":"terminal:rm","choices":["allow_once","allow_always_topic","deny"],"created_at":"2026-01-01T00:05:00Z"}"#
    }
    static func questionJSON(_ id: String) -> String {
        #"{"id":"\#(id)","kind":"question","state":"pending","project_id":"proj_example_2","topic_id":"topic_example_3","flight_code":"HJ003","profile":"nova","delivery_id":"dlv_example_6","questions":[{"qid":"q1","question":"지출 분류를 어떤 단위로 나눌까요?","choices":["월별","카테고리별"],"multi_select":false}],"created_at":"2026-01-01T00:10:00Z"}"#
    }

    /// 허락 둘과 질문 하나가 대기 중인 서버.
    static func withPending() -> PetScriptedServer {
        let server = PetScriptedServer()
        server.pendingJSON = #"{"items":[\#(approvalJSON("pnd_example_1")),\#(approvalJSON("pnd_example_2")),\#(questionJSON("pnd_example_3"))],"count":3,"truncated":false}"#
        return server
    }
}

/// 모의 서버에 연결된 터미널 모델. 대기 목록이 읽힐 때까지 기다린다.
@MainActor
func petConnectedModel(_ server: PetScriptedServer, waitForPending count: Int = 0) async throws -> TerminalModel {
    let connector = HejoConnector(baseURL: PetScriptedServer.baseURL, transport: server,
                                  credentialStore: InMemoryCredentialStore(.sessionCookie("hermes_session_at=\(PetScriptedServer.token)")))
    let result = await connector.connect()
    let model = TerminalModel(dependencies: TerminalDependencies(
        connect: { result }, login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") }))
    model.adopt(result)
    try await petWait("대기 목록 읽기") { model.pending.items.count >= count && model.phase.isConnectedForPetTests }
    return model
}

/// 조건이 참이 될 때까지 최대 5초 기다린다.
@MainActor
func petWait(_ what: String, _ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<250 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    throw PetWaitTimeout(what: what)
}

struct PetWaitTimeout: Error, CustomStringConvertible {
    let what: String
    var description: String { "시간 안에 되지 않았다: \(what)" }
}

extension TerminalConnectionPhase {
    var isConnectedForPetTests: Bool { if case .connected = self { return true } else { return false } }
}

func petPluginClient(_ server: PetScriptedServer) -> PluginClient {
    PluginClient(baseURL: PetScriptedServer.baseURL, credential: .sessionCookie("hermes_session_at=\(PetScriptedServer.token)"), transport: server)
}
