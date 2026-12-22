import Foundation
import Testing
@testable import HejoCore

/// 화면 연속 전송의 이진 레코드를 만든다(시험 전용).
enum ScreenWire {
    static let mediaType = "application/vnd.hejo.screen-frames"
    static let headers = ["Cache-Control": "no-store", "Content-Type": mediaType]

    static func be32(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    static func record(_ header: String, _ body: Data? = nil) -> Data {
        let head = Data(header.utf8)
        return be32(head.count) + head + be32(body?.count ?? 0) + (body ?? Data())
    }

    static func jpeg(size: Int) -> Data {
        Data([0xff, 0xd8, 0xff]) + Data(count: size - 5) + Data([0xff, 0xd9])
    }
}

private struct ScreenTransport: HTTPTransport {
    let chunks: AsyncThrowingStream<Data, Error>
    var contentType = ScreenWire.mediaType

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        Issue.record("단건 요청을 추가하면 안 된다")
        throw URLError(.unsupportedURL)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        HTTPStream(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": contentType], chunks: chunks)
    }
}

/// 수신 작업이 만든 표시 전용 그림 중 실제로 검사한 것.
private final class Built: @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    func add(_ name: String) {
        lock.lock()
        names.append(name)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return names
    }
}

@Suite("화면 연속 수신")
struct BrowserStreamTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    private func headers(_ records: [ScreenRecord]) -> [String] {
        records.map { String(decoding: $0.header, as: UTF8.self) }
    }

    @Test("레코드 해석: 한 조각의 여러 레코드와 1바이트씩 나뉜 조각을 같게 읽는다")
    func parser() throws {
        let body = Data([1, 2, 3, 4, 5])
        let wire = ScreenWire.record("a", body) + ScreenWire.record("bc") + ScreenWire.record(String(repeating: "h", count: 65536), Data([9]))
        var whole = ScreenRecordParser(maxBody: 5)
        let all = whole.append(wire)
        #expect(headers(all).map(\.count) == [1, 2, 65536])
        #expect(all.map(\.body) == [body, Data(), Data([9])])
        #expect(whole.isIdle && whole.failure == nil)
        try whole.finish()

        var split = ScreenRecordParser(maxBody: 5)
        var pieces: [ScreenRecord] = []
        for index in wire.indices { pieces += split.append(wire[index...index]) }
        #expect(headers(pieces) == headers(all) && pieces.map(\.body) == all.map(\.body))
        try split.finish()

        // 길이 필드 중간에서 끝난 조각과 이어지는 조각(시작 위치가 0이 아닌 조각 포함).
        var middle = ScreenRecordParser(maxBody: 5)
        #expect(middle.append(wire.prefix(2)).isEmpty)
        #expect(!middle.isIdle)
        #expect(headers(middle.append(wire.dropFirst(2))) == headers(all))
    }

    @Test("레코드 해석: 헤더 길이 0·64KiB 초과, 본문 상한 초과, 미완성 레코드는 오류이고 앞서 완성된 레코드는 남긴다")
    func parserLimits() throws {
        let complete = ScreenWire.record("ok")
        for wire in [ScreenWire.be32(0), ScreenWire.be32(65537)] {
            var parser = ScreenRecordParser(maxBody: 10)
            #expect(headers(parser.append(complete + wire + complete)) == ["ok"])
            #expect(parser.failure == HejoError.decoding("화면 레코드 헤더 길이 오류"))
            #expect(parser.append(complete).isEmpty)
            #expect(throws: HejoError.decoding("화면 레코드 헤더 길이 오류")) { try parser.finish() }
        }
        var large = ScreenRecordParser(maxBody: 4)
        #expect(large.append(ScreenWire.record("a", Data(count: 5))).isEmpty)
        #expect(large.failure == HejoError.decoding("화면 응답 크기 초과"))
        let wire = ScreenWire.record("{}", Data([1, 2]))
        for cut in 1..<wire.count {
            var parser = ScreenRecordParser(maxBody: 10)
            #expect(parser.append(wire.prefix(cut)).isEmpty)
            #expect(parser.failure == nil)
            #expect(throws: HejoError.decoding("화면 응답이 도중에 끊겼다")) { try parser.finish() }
        }
    }

    @Test("느린 수신자에게 표시 그림은 최신 한 장만, 확인 그림·상태·누름은 보존하고 버린 그림은 검사하지 않는다",
          .timeLimit(.minutes(1)))
    func slowConsumer() async throws {
        let (chunks, source) = AsyncThrowingStream<Data, Error>.makeStream()
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: ScreenTransport(chunks: chunks))
        let (decoded, signal) = AsyncStream<Void>.makeStream()
        let built = Built()
        let stream = try await client.screenStream(path: "/test", proof: nil, maxBytes: 10, maxBody: 10) {
            header, _, _ -> ScreenItem<String> in
            let name = String(decoding: header, as: UTF8.self)
            defer { if name == "C2" { signal.finish() } }
            switch name.first {
            case "D": return .display { built.add(name); return name }
            case "V": return .ready(name, .verified)
            case "S": return .ready(name, .state)
            case "M": return .ready(name, .move)
            case "C": return .ready(name, .click)
            default: return .skip
            }
        }
        let names = ["D1", "V1", "C1", "S1", "D2", "D3", "M1", "X1", "M2", "C2"]
        source.yield(names.map { ScreenWire.record($0) }.reduce(Data(), +))
        for await _ in decoded {}
        source.finish()
        var received: [String] = []
        for try await value in stream { received.append(value) }
        #expect(received == ["V1", "C1", "S1", "D3", "M2", "C2"])
        #expect(built.all == ["D3"])
    }

    @Test("요청 헤더: 새 Accept, 작은 화면일 때만 크기 헤더, 제어권 증명과 캐시 금지")
    func requestHeaders() async throws {
        server.stub(.response(status: 200, headers: ScreenWire.headers,
                              body: ScreenWire.record(#"{"kind":"state","frame":null}"#)))
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        var events: [BrowserPreviewEvent] = []
        for try await event in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d", control: control, small: true) {
            events.append(event)
        }
        #expect(events == [.frame(nil)])
        for try await _ in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d") {}
        try #require(server.requests.count == 2)
        let (small, plain) = (server.requests[0], server.requests[1])
        for request in [small, plain] {
            #expect(request.path == "/api/plugins/hejo_app/topics/t/deliveries/d/browser-preview")
            #expect(request.method == "GET")
            #expect(request.header("Accept") == ScreenWire.mediaType)
            #expect(request.header("Cache-Control") == "no-store")
            #expect(request.header("Cookie") == "hermes_session_at=sample")
            #expect(request.body.isEmpty && request.queryItems.isEmpty)
        }
        #expect(small.header("X-Hejo-Screen-Size") == "small")
        #expect(small.header("X-Hejo-Control")?.count == 64)
        #expect(plain.header("X-Hejo-Screen-Size") == nil)
        #expect(plain.header("X-Hejo-Control") == nil)
    }

    @Test("화면 헤더를 받기 전 연결 실패도 재시도 없이 전달한다")
    func failedStream() async {
        server.stub(.failure(.cannotConnectToHost))
        await #expect(throws: HejoError.self) {
            try await api.browserPreviewEvents(topicID: "t", deliveryID: "d")
        }
        #expect(server.requests.count == 1)
    }

    @Test("제어권 오류에서 계약 코드만 전달한다")
    func statusCode() async {
        server.stub(.json(409, #"{"error":{"code":"preview_stale","message":"example","details":{}}}"#))
        await #expect(throws: HejoError.conflict(.other, ServerMessage(code: "preview_stale"))) {
            _ = try await api.browserPreviewEvents(topicID: "t", deliveryID: "d")
        }
    }

    @Test("구 서버의 JSON 단건은 EOF에서 한 번만 읽고 화면 하나 뒤 정상 종료한다(AC-11b)")
    func legacy() async throws {
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/json"],
                              body: Data("{\n\"frame\":null\n}".utf8), chunkSize: 3))
        var received: [BrowserPreviewEvent] = []
        for try await item in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d") { received.append(item) }
        #expect(received == [.frame(nil)])

        let jpeg = ScreenWire.jpeg(size: 16).base64EncodedString()
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/json; charset=utf-8"],
                              body: Data(#"{"frame":"\#(jpeg)","frame_id":"frm_1","width":2,"height":4}"#.utf8)))
        received = []
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        for try await item in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d", control: control) {
            received.append(item)
        }
        guard received.count == 1, case .frame(let frame?) = received[0] else {
            Issue.record("단건 화면 하나가 필요하다")
            return
        }
        #expect(frame.isVerified && frame.frameID == "frm_1" && frame.scrollID == nil)

        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/json"],
                              body: Data(#"{"state":"waiting"}"#.utf8)))
        var states: [SecureScreenState] = []
        for try await state in try await api.secureScreenStream(id: "s", control: .init(id: "s")) { states.append(state) }
        #expect(states == [.waiting])
    }

    @Test("도움 화면은 같은 요청에만 증명을 보내고 잘못된 캐시·종류·상태를 거부한다")
    func secure() async throws {
        let control = SecureScreenControl(id: "s")
        await #expect(throws: HejoError.self) { try await api.secureScreenStream(id: "other", control: control) }
        #expect(server.requests.isEmpty)
        let waiting = ScreenWire.record(#"{"kind":"state","state":"waiting"}"#)
        server.stub(.response(status: 200, headers: ScreenWire.headers, body: waiting))
        var states: [SecureScreenState] = []
        for try await state in try await api.secureScreenStream(id: "s", control: control) { states.append(state) }
        #expect(states == [.waiting])
        let request = try #require(server.requests.first)
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/s/screen")
        #expect(request.header("X-Hejo-Control") == (try control.header(for: "s")))
        #expect(request.header("Accept") == ScreenWire.mediaType)
        #expect(request.header("X-Hejo-Screen-Size") == nil)
        for bad in [["Content-Type": ScreenWire.mediaType],
                    ["Cache-Control": "no-store", "Content-Type": "application/x-ndjson"],
                    ["Cache-Control": "no-store", "Content-Type": "text/html"]] {
            server.stub(.response(status: 200, headers: bad, body: waiting))
            await #expect(throws: HejoError.self) { try await api.secureScreenStream(id: "s", control: control) }
        }
        server.stub(.response(status: 200, headers: ScreenWire.headers,
                              body: ScreenWire.record(#"{"kind":"state","state":"waiting","png":""}"#)))
        await #expect(throws: HejoError.self) {
            for try await _ in try await api.secureScreenStream(id: "s", control: control) { Issue.record("혼합 응답") }
        }
    }

    @Test("잘린 레코드·긴 헤더·큰 본문·잘못된 그림은 받은 것 뒤에 오류로 끝나고 다시 요청하지 않는다(AC-12)")
    func malformed() async throws {
        let first = ScreenWire.record(#"{"kind":"state","frame":null}"#)
        let verified = ScreenWire.record(#"{"kind":"verified","image":"jpeg","frame_id":"f","width":2,"height":2}"#,
                                         ScreenWire.jpeg(size: 16))
        let bodies: [(Data, HejoError)] = [
            (first + verified.dropLast(3), .decoding("화면 응답이 도중에 끊겼다")),
            (first + ScreenWire.be32(65537) + Data(count: 16), .decoding("화면 레코드 헤더 길이 오류")),
            (first + ScreenWire.be32(2) + Data("{}".utf8) + ScreenWire.be32(512 * 1024 + 1), .decoding("화면 응답 크기 초과")),
            (first + ScreenWire.record(#"{"kind":"verified","image":"jpeg","frame_id":"f"}"#, Data("invalid".utf8)),
             .decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류")),
        ]
        for (body, error) in bodies {
            let before = server.requests.count
            server.stub(.response(status: 200, headers: ScreenWire.headers, body: body, chunkSize: 7))
            var received: [BrowserPreviewEvent] = []
            await #expect(throws: error) {
                for try await event in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d") {
                    received.append(event)
                }
            }
            #expect(received == [.frame(nil)], "\(error) \(received)")
            #expect(server.requests.count == before + 1)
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

    @Test("수신자가 스트림을 버리면 전송도 취소한다", .timeLimit(.minutes(1)))
    func dropped() async throws {
        let (chunks, source) = AsyncThrowingStream<Data, Error>.makeStream()
        let (ended, signal) = AsyncStream<Bool>.makeStream()
        source.onTermination = { reason in
            if case .cancelled = reason { signal.yield(true) }
            signal.finish()
        }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: ScreenTransport(chunks: chunks))
        do {
            let stream = try await client.browserPreviewEvents(topicID: "t", deliveryID: "d")
            source.yield(ScreenWire.record(#"{"kind":"state"}"#))
            var reader = stream.makeAsyncIterator()
            #expect(try await reader.next() == .alive)
        }
        var iterator = ended.makeAsyncIterator()
        #expect(await iterator.next() == true)
    }
}
