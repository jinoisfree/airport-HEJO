import Foundation

@testable import HejoCore

/// 잡은 요청 한 건.
struct RecordedRequest: Sendable {
    let method: String
    let url: URL
    /// 시험용 서버 식별 헤더는 뺀 헤더.
    let headers: [String: String]
    let body: Data

    var path: String { url.path }

    var queryItems: [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var bodyJSON: JSONValue? {
        body.isEmpty ? nil : try? JSONDecoder().decode(JSONValue.self, from: body)
    }
}

/// 모의 서버가 내는 결과.
enum MockOutcome: Sendable {
    /// `chunkSize`가 있으면 본문을 그 크기 조각으로 나눠 전달한다(스트림 시험).
    case response(status: Int, headers: [String: String] = [:], body: Data = Data(), chunkSize: Int? = nil)
    /// HTTP 응답 없이 실패(연결 거부·시간 초과 등).
    case failure(URLError.Code)

    static func json(_ status: Int = 200, _ text: String) -> MockOutcome {
        .response(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }
}

/// 시험 하나가 쓰는 모의 서버. 요청을 기록하고 주입한 응답을 돌려준다. 스레드 안전.
/// 서버마다 식별 헤더로 구분하므로 시험을 병렬로 돌려도 서로 섞이지 않는다. 실제 네트워크 포트는 열지 않는다.
final class MockServer: @unchecked Sendable {
    static let idHeader = "X-Mock-Server-Id"

    private struct State {
        var requests: [RecordedRequest] = []
        var responder: @Sendable (RecordedRequest) -> MockOutcome = { _ in .failure(.cannotConnectToHost) }
    }

    private let lock = NSLock()
    private var state = State()
    let id = UUID().uuidString

    init() { MockRegistry.register(self) }
    deinit { MockRegistry.unregister(id) }

    var requests: [RecordedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return state.requests
    }

    /// 모든 요청에 같은 응답을 준다.
    func stub(_ outcome: MockOutcome) { stub { _ in outcome } }

    /// 요청마다 응답을 정한다.
    func stub(_ responder: @escaping @Sendable (RecordedRequest) -> MockOutcome) {
        lock.lock()
        state.responder = responder
        lock.unlock()
    }

    fileprivate func handle(_ request: RecordedRequest) -> MockOutcome {
        lock.lock()
        state.requests.append(request)
        let responder = state.responder
        lock.unlock()
        return responder(request)
    }

    /// 이 서버로 요청을 보내는 전송. 설정은 실제 `URLSessionTransport`와 같고 `URLProtocol`만 바꿨다.
    var transport: URLSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpAdditionalHeaders = [Self.idHeader: id]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSessionTransport(session: URLSession(configuration: configuration))
    }
}

private enum MockRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: MockServer] = [:]

    static func register(_ server: MockServer) {
        lock.lock()
        servers[server.id] = server
        lock.unlock()
    }

    static func unregister(_ id: String) {
        lock.lock()
        servers[id] = nil
        lock.unlock()
    }

    static func server(_ id: String) -> MockServer? {
        lock.lock()
        defer { lock.unlock() }
        return servers[id]
    }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var headers = request.allHTTPHeaderFields ?? [:]
        guard let serverID = headers.removeValue(forKey: MockServer.idHeader),
              let server = MockRegistry.server(serverID), let url = request.url
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET", url: url, headers: headers, body: Self.readBody(request))
        switch server.handle(recorded) {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .response(let status, let responseHeaders, let body, let chunkSize):
            guard let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: responseHeaders)
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let chunkSize, chunkSize > 0 {
                var offset = 0
                while offset < body.count {
                    let end = min(offset + chunkSize, body.count)
                    client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
                    offset = end
                }
            } else if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
