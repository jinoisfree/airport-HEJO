// 터미널 동작 시험이 쓰는 모의 Hermes + hejo_app 서버(실제 포트·네트워크·키체인·`~/.hermes` 없음).
// 나간 요청의 메서드·경로·쿼리·본문을 기록하고, 경로별로 정해 둔 응답을 돌려준다. 값은 모두 literal(`*_example_N`, 127.0.0.1)이다.
import Foundation
import HejoCore

@testable import HejoApp

/// 모의 서버가 돌려주는 결과.
enum MockReply: Sendable {
    case json(Int, String)
    case jsonWithHeaders(Int, String, [String: String])
    /// HTTP 응답 없이 실패(연결 거부 등).
    case failure(URLError.Code)

    static func ok(_ body: String) -> MockReply { .json(200, body) }
    static func created(_ body: String) -> MockReply { .json(201, body) }
    static func error(_ status: Int, code: String, message: String = "오류", details: String = "{}") -> MockReply {
        .json(status, #"{"error":{"code":"\#(code)","message":"\#(message)","details":\#(details)}}"#)
    }
}

/// 잡은 요청 한 건.
struct MockRequest: Sendable {
    let method: String
    /// URL 경로 전체(`/api/plugins/hejo_app/...`).
    let path: String
    let query: [String: String]
    let host: String?
    let cookie: String?
    let body: Data

    /// 플러그인 마운트(`/api/plugins/hejo_app`)를 뺀 경로. 마운트 밖이면 경로 그대로.
    var pluginPath: String {
        path.hasPrefix(MockHejoServer.mount) ? String(path.dropFirst(MockHejoServer.mount.count)) : path
    }

    var json: [String: JSONValue] {
        guard !body.isEmpty, case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: body) else { return [:] }
        return object
    }

    /// 본문 JSON을 정렬된 한 줄 글로(비교·실패 메시지용).
    var bodyText: String { String(decoding: body, as: UTF8.self) }
}

/// 응답을 붙잡아 두었다가 시험이 풀어 주는 문(업로드 중 상태 확인용).
final class MockGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters = []
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

final class MockHejoServer: HTTPTransport, @unchecked Sendable {
    static let mount = "/api/plugins/hejo_app"
    /// 이 서버의 DB. 앱은 이 값이 같은 개발실을 함께 비우므로, 나란히 도는 시험끼리 겹치지 않게 서버마다 다르다.
    let epoch = UUID().uuidString
    typealias Responder = @Sendable (MockRequest) -> MockReply

    private let lock = NSLock()
    private var log: [MockRequest] = []
    private var routes: [String: Responder] = [:]
    private var gates: [String: MockGate] = [:]
    private var eventSink: AsyncThrowingStream<Data, Error>.Continuation?

    // MARK: 설정

    /// `METHOD 경로`에 고정 응답을 건다(나중에 건 것이 이긴다). 경로는 전체 경로다.
    func route(_ method: String, _ path: String, _ reply: MockReply) { route(method, path) { _ in reply } }

    func route(_ method: String, _ path: String, _ responder: @escaping Responder) {
        lock.withLock { routes["\(method) \(path)"] = responder }
    }

    /// 플러그인 경로(마운트 뒤)에 응답을 건다.
    func plugin(_ method: String, _ path: String, _ reply: MockReply) { route(method, Self.mount + path, reply) }

    func plugin(_ method: String, _ path: String, _ responder: @escaping Responder) { route(method, Self.mount + path, responder) }

    /// 그 요청이 오면 문이 열릴 때까지 응답하지 않는다.
    func gate(_ method: String, _ pluginPath: String) -> MockGate {
        let gate = MockGate()
        lock.withLock { gates["\(method) \(Self.mount + pluginPath)"] = gate }
        return gate
    }

    // MARK: 기록

    var requests: [MockRequest] { lock.withLock { log } }

    /// 메서드·플러그인 경로가 같은 요청들(쿼리 무시).
    func sent(_ method: String, _ pluginPath: String) -> [MockRequest] {
        requests.filter { $0.method == method && $0.pluginPath == pluginPath }
    }

    /// 쓰기 요청(GET이 아닌 것) 전부.
    var writes: [MockRequest] { requests.filter { $0.method != "GET" && $0.method != "STREAM" } }

    // MARK: 이벤트

    /// 열려 있는 이벤트 스트림으로 이벤트 하나를 보낸다.
    func endEventStream() {
        let sink = lock.withLock { eventSink }
        sink?.finish()
    }

    func emit(_ name: String, id: String, data: String) {
        let sink = lock.withLock { eventSink }
        sink?.yield(Data("id: \(id)\nevent: \(name)\ndata: \(data)\n\n".utf8))
    }

    // MARK: HTTPTransport

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let item = Self.record(request)
        let (responder, gate): (Responder?, MockGate?) = lock.withLock {
            log.append(item)
            return (routes["\(item.method) \(item.path)"], gates["\(item.method) \(item.path)"])
        }
        if let gate { await gate.wait() }
        let reply = responder?(item) ?? .error(404, code: "unrouted", message: "모의 서버에 없는 경로 \(item.method) \(item.path)")
        switch reply {
        case .failure(let code): throw URLError(code)
        case .json(let status, let body):
            return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
        case .jsonWithHeaders(let status, let body, let headers):
            return HTTPResponse(status: status, headers: headers.merging(["Content-Type": "application/json"]) { first, _ in first }, body: Data(body.utf8))
        }
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        // 화면 연속 전송 요청에는 이 형식을 모르는 구 서버처럼 기존 JSON 단건으로 답한다.
        if request.value(forHTTPHeaderField: "Accept") == "application/vnd.hejo.screen-frames" {
            let response = try await send(request)
            return HTTPStream(status: response.status, headers: response.headers, chunks: AsyncThrowingStream { sink in
                sink.yield(response.body)
                sink.finish()
            })
        }
        let item = Self.record(request, method: "STREAM")
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            lock.withLock { eventSink = continuation }
        }
        lock.withLock { log.append(item) }
        return HTTPStream(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: stream)
    }

    private static func record(_ request: URLRequest, method: String? = nil) -> MockRequest {
        let url = request.url
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        var query: [String: String] = [:]
        for item in items { query[item.name] = item.value ?? "" }
        return MockRequest(
            method: method ?? request.httpMethod ?? "GET", path: url?.path ?? "", query: query, host: url?.host,
            cookie: request.value(forHTTPHeaderField: "Cookie"), body: request.httpBody ?? Data())
    }
}
