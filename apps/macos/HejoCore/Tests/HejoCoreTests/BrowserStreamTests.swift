import Foundation
import Testing
@testable import HejoCore

private struct ScreenTransport: HTTPTransport {
    let chunks: AsyncThrowingStream<Data, Error>

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        Issue.record("단건 요청을 추가하면 안 된다")
        throw URLError(.unsupportedURL)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        HTTPStream(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/x-ndjson"],
                   chunks: chunks)
    }
}

@Suite("화면 연속 수신")
struct BrowserStreamTests {
    private let server = MockServer()
    private let headers = ["Cache-Control": "private, no-store", "Content-Type": "application/x-ndjson; charset=utf-8"]
    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    @Test("일반 화면은 나뉜 줄과 여러 줄이 한꺼번에 도착하는 응답을 읽는다")
    func newest() async throws {
        let (chunks, source) = AsyncThrowingStream<Data, Error>.makeStream()
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: ScreenTransport(chunks: chunks))
        let stream = try await client.browserPreviewStream(topicID: "t", deliveryID: "d")
        var reader = stream.makeAsyncIterator()
        source.yield(Data("{\"fra".utf8))
        source.yield(Data("me\":null}\n".utf8))
        guard case .some(.none) = try await reader.next() else {
            Issue.record("화면이 없는 응답도 전달해야 한다")
            return
        }
        let jpeg = Data([0xff, 0xd8, 0xff, 0xff, 0xd9]).base64EncodedString()
        let lines = (1...20).map { #"{"frame":"\#(jpeg)","profile":"화면\#($0)"}"# + "\n" }.joined()
        source.yield(Data(lines.utf8))
        source.finish()
        var latest: [String] = []
        while let frame = try await reader.next() {
            if let profile = frame?.profile { latest.append(profile) }
        }
        #expect(latest.last == "화면20")
    }

    @Test("수신자가 기다리는 동안 읽은 그림은 최신 한 장만 둔다", .timeLimit(.minutes(1)))
    func bounded() async throws {
        let (chunks, source) = AsyncThrowingStream<Data, Error>.makeStream()
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: ScreenTransport(chunks: chunks))
        let (decoded, signal) = AsyncStream<Void>.makeStream()
        let stream = try await client.screenStream(path: "/test", proof: nil, maxBytes: 10) { data, _ in
            if data == Data("3".utf8) { signal.finish() }
            return String(decoding: data, as: UTF8.self)
        }
        source.yield(Data("1\n2\n3\n".utf8))
        source.finish()
        for await _ in decoded {}
        var received: [String] = []
        for try await value in stream { received.append(value) }
        // 세 번째 디코딩을 시작한 시점에 첫 번째 값은 이미 버려져야 한다.
        #expect(received == ["3"] || received == ["2", "3"])
    }

    @Test("화면 헤더를 받기 전 연결 실패도 재시도 없이 전달한다")
    func failedStream() async {
        server.stub(.failure(.cannotConnectToHost))
        await #expect(throws: HejoError.self) {
            try await api.browserPreviewStream(topicID: "t", deliveryID: "d")
        }
        #expect(server.requests.count == 1)
    }

    @Test("제어권 오류에서 계약 코드만 전달한다")
    func statusCode() async {
        server.stub(.json(409, #"{"error":{"code":"preview_stale","message":"example","details":{}}}"#))
        await #expect(throws: HejoError.conflict(.other, ServerMessage(code: "preview_stale"))) {
            _ = try await api.browserPreviewStream(topicID: "t", deliveryID: "d")
        }
    }

    @Test("구 서버의 JSON은 EOF에서 한 번만 읽고 제어권과 인증은 요청 헤더에만 보낸다")
    func legacy() async throws {
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/json"],
                              body: Data("{\n\"frame\":null\n}".utf8)))
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        let stream = try await api.browserPreviewStream(topicID: "t", deliveryID: "d", control: control)
        var received: [BrowserPreviewFrame?] = []
        for try await item in stream { received.append(item) }
        #expect(received == [nil])
        try #require(server.requests.count == 1)
        let request = server.requests[0]
        #expect(request.path == "/api/plugins/hejo_app/topics/t/deliveries/d/browser-preview")
        #expect(request.method == "GET")
        #expect(request.header("Accept") == "application/x-ndjson")
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.header("X-Hejo-Control")?.count == 64)
        #expect(request.body.isEmpty && request.queryItems.isEmpty)
    }

    @Test("도움 화면은 같은 요청에만 증명을 보내고 잘못된 캐시·종류·상태를 거부한다")
    func secure() async throws {
        let control = SecureScreenControl(id: "s")
        await #expect(throws: HejoError.self) { try await api.secureScreenStream(id: "other", control: control) }
        #expect(server.requests.isEmpty)
        let waiting = Data("{\"state\":\"waiting\"}\n".utf8)
        server.stub(.response(status: 200, headers: headers, body: waiting))
        let stream = try await api.secureScreenStream(id: "s", control: control)
        var states: [SecureScreenState] = []
        for try await state in stream { states.append(state) }
        #expect(states == [.waiting])
        let request = try #require(server.requests.first)
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/s/screen")
        #expect(request.header("X-Hejo-Control") == (try control.header(for: "s")))
        for bad in [["Content-Type": "application/x-ndjson"],
                    ["Cache-Control": "no-store", "Content-Type": "text/html"]] {
            server.stub(.response(status: 200, headers: bad, body: waiting))
            await #expect(throws: HejoError.self) { try await api.secureScreenStream(id: "s", control: control) }
        }
        server.stub(.response(status: 200, headers: headers, body: Data("{\"state\":\"waiting\",\"png\":\"\"}\n".utf8)))
        await #expect(throws: HejoError.self) {
            for try await _ in try await api.secureScreenStream(id: "s", control: control) { Issue.record("혼합 응답") }
        }
    }

    @Test("줄 끝이 유실되거나 너무 긴 응답, 잘못된 그림을 거부한다")
    func malformed() async {
        for body in [Data("{\"frame\":null}".utf8), Data(repeating: 32, count: 1024 * 1024 + 1),
                     Data("{\"frame\":\"invalid\"}\n".utf8)] {
            server.stub(.response(status: 200, headers: headers, body: body))
            await #expect(throws: HejoError.self) {
                for try await _ in try await api.browserPreviewStream(topicID: "t", deliveryID: "d") {
                    Issue.record("잘못된 줄")
                }
            }
        }
    }

    @Test("수신자가 취소하면 멈춰 있는 전송도 취소한다", .timeLimit(.minutes(1)))
    func cancellation() async throws {
        let (chunks, source) = AsyncThrowingStream<Data, Error>.makeStream()
        let (ended, signal) = AsyncStream<Bool>.makeStream()
        source.onTermination = { reason in
            if case .cancelled = reason { signal.yield(true) }
            signal.finish()
        }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: ScreenTransport(chunks: chunks))
        let stream = try await client.secureScreenStream(id: "s", control: .init(id: "s"))
        let task = Task { for try await _ in stream {} }
        task.cancel()
        try await task.value
        var iterator = ended.makeAsyncIterator()
        #expect(await iterator.next() == true)
    }
}
