import Foundation
import Testing
@testable import HejoCore

/// 조회를 취소한 직후 전송 계층이 이미 받은 응답을 돌려주는 경우.
struct CancelledScreenTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        #expect(request.httpMethod == "GET")
        withUnsafeCurrentTask { $0?.cancel() }
        return HTTPResponse(status: 200, headers: ["Cache-Control": "no-store"], body: Data("{}".utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        throw URLError(.unsupportedURL)
    }
}

/// URLSession이 리디렉션을 따라가면 두 번째 요청도 이 대역에 도착한다.
private final class KeypadRedirect: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, ["keypad", "input", "control", "browser-preview", "screen"].contains(url.lastPathComponent) else {
            Issue.record("입력 요청이 리디렉션 대상에 도착했다")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let status = url.pathComponents.contains("t307") ? 307 : 308
        let target = url.appendingPathComponent("replayed")
        var next = request
        next.url = target
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": target.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("헤드 브라우저 미리보기")
struct BrowserPreviewTests {
    private let server = MockServer()

    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    private func preview(_ json: String) async throws -> Data? {
        server.stub { _ in .json(200, json) }
        return try await api.browserPreview(topicID: "t1", deliveryID: "d2")
    }

    private func frame(_ fields: String) async throws -> BrowserPreviewFrame? {
        let data = jpegEnvelope(size: 16).base64EncodedString()
        server.stub { _ in .json(200, #"{"frame":"\#(data)"\#(fields)}"#) }
        return try await api.browserPreviewFrame(topicID: "t1", deliveryID: "d2")
    }

    private func jpegEnvelope(size: Int) -> Data {
        Data([0xff, 0xd8, 0xff]) + Data(count: size - 5) + Data([0xff, 0xd9])
    }

    private func success(_ json: String) {
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store"], body: Data(json.utf8)))
    }

    @Test("제어 중인 연속 미리보기 그림에서만 스크롤 순번을 받고 같은 증명을 보낸다")
    func wheel() async throws {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        let id = String(repeating: "ab", count: 16)
        let jpeg = jpegEnvelope(size: 512 * 1024)
        let body = #"{"frame":"\#(jpeg.base64EncodedString())","frame_id":"f","width":2,"height":4,"scroll_id":"\#(id)","scroll_seq":0}"#
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store", "Content-Type": "application/x-ndjson"],
                              body: Data((body + "\n").utf8), chunkSize: 16001))
        await #expect(throws: HejoError.self) {
            for try await _ in try await api.browserPreviewStream(topicID: "t", deliveryID: "d") {
                Issue.record("제어권 없이 스크롤을 받았다")
            }
        }
        let stream = try await api.browserPreviewStream(topicID: "t", deliveryID: "d", control: control)
        var reader = stream.makeAsyncIterator()
        let frame = try #require(try await reader.next() ?? nil)
        #expect(frame.jpeg == jpeg)
        #expect(frame.scrollID == id && frame.scrollSeq == 0)
        #expect(!String(reflecting: frame).contains(id))
        success(#"{"applied":true}"#)
        try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", scrollID: id, scrollSeq: 1,
                                          scroll: -800, x: 0.5, y: 0, control: control)
        let proof = try #require(server.requests[1].header("X-Hejo-Control"))
        #expect(server.requests.last?.header("X-Hejo-Control") == proof)
        for (badID, seq) in [(id, 0), (id, 2147483648), (id.uppercased(), 1), ("abcd", 1)] {
            await #expect(throws: HejoError.self) {
                try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", scrollID: badID, scrollSeq: seq,
                                                  scroll: 10, x: 0, y: 0, control: control)
            }
        }
        #expect(server.requests.count == 3)
    }

    @Test("가져온 제어권은 해당 미리보기의 조회·조작·반환에만 쓴다")
    func controlLifecycle() async throws {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        #expect(String(reflecting: control) == "BrowserPreviewControl")
        #expect(Mirror(reflecting: control).children.isEmpty)
        success(#"{"owner":"user"}"#)
        try await api.takeBrowserPreviewControl(topicID: "t", deliveryID: "d", frameID: "a", control: control)
        let jpeg = jpegEnvelope(size: 16)
        success(#"{"frame":"\#(jpeg.base64EncodedString())"}"#)
        let image = try await api.browserPreview(topicID: "t", deliveryID: "d", control: control)
        #expect(image == jpeg)
        success(#"{"clicked":true}"#)
        try await api.clickBrowserPreview(topicID: "t", deliveryID: "d", frameID: "b", x: 0.5, y: 0, control: control)
        success(#"{"applied":true}"#)
        try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "c", input: .key("Tab"), control: control)
        success(#"{"pressed":1}"#)
        _ = try await api.pressBrowserPreviewKeypad(topicID: "t", deliveryID: "d", frameID: "e", digits: "0", control: control)
        success(#"{"owner":"ai"}"#)
        try await api.releaseBrowserPreviewControl(topicID: "t", deliveryID: "d", control: control)
        let requests = server.requests
        try #require(requests.count == 6)
        let proof = try #require(requests[0].header("X-Hejo-Control"))
        #expect(proof.utf8.count == 64 && proof.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(requests.allSatisfy { $0.header("X-Hejo-Control") == proof && $0.header("Cache-Control") == "no-store" })
        #expect(requests[0].bodyJSON == .object(["action": .string("take"), "frame_id": .string("a")]))
        #expect(requests[5].bodyJSON == .object(["action": .string("release")]))
        #expect(requests[5].path == requests[0].path && requests[5].method == "POST")
        success(#"{"owner":"user"}"#)
        try await api.takeBrowserPreviewControl(topicID: "t", deliveryID: "d", frameID: "f",
                                                control: .init(topicID: "t", deliveryID: "d"))
        #expect(server.requests.last?.header("X-Hejo-Control") != proof)
    }

    @Test("다른 대상과 잘못된 프레임은 전송 전에 거부하고 응답 주인과 캐시 정책을 확인한다")
    func controlFailures() async {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        await #expect(throws: HejoError.self) {
            _ = try await api.browserPreviewFrame(topicID: "t", deliveryID: "other", control: control)
        }
        await #expect(throws: HejoError.self) {
            try await api.releaseBrowserPreviewControl(topicID: "other", deliveryID: "d", control: control)
        }
        await #expect(throws: HejoError.self) {
            try await api.takeBrowserPreviewControl(topicID: "t", deliveryID: "d", frameID: "", control: control)
        }
        #expect(server.requests.isEmpty)
        success(#"{"owner":"ai"}"#)
        await #expect(throws: HejoError.self) {
            try await api.takeBrowserPreviewControl(topicID: "t", deliveryID: "d", frameID: "a", control: control)
        }
        success(#"{"owner":"user"}"#)
        await #expect(throws: HejoError.self) {
            try await api.releaseBrowserPreviewControl(topicID: "t", deliveryID: "d", control: control)
        }
        server.stub(.json(200, #"{"owner":"ai"}"#))
        await #expect(throws: HejoError.self) {
            try await api.releaseBrowserPreviewControl(topicID: "t", deliveryID: "d", control: control)
        }
        server.stub(.json(409, #"{"error":{"code":"preview_stale","message":"example","details":{}}}"#))
        await #expect(throws: HejoError.conflict(.other, ServerMessage(code: "preview_stale"))) {
            _ = try await api.browserPreviewFrame(topicID: "t", deliveryID: "d", control: control)
        }
        #expect(server.requests.count == 4)
    }

    @Test func authenticatedRequestAndEmptyFrame() async throws {
        let data = jpegEnvelope(size: 512 * 1024)
        let result = try await preview(#"{"frame":"\#(data.base64EncodedString())"}"#)
        #expect(result == data)
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/topics/t1/deliveries/d2/browser-preview")
        #expect(request.queryItems.isEmpty)
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        let empty = try await preview(#"{"frame":null}"#)
        #expect(empty == nil)
    }

    @Test func rejectsInvalidFrames() async {
        for frame in ["!", "YWJj", jpegEnvelope(size: 512 * 1024 + 1).base64EncodedString()] {
            do {
                _ = try await preview(#"{"frame":"\#(frame)"}"#)
                Issue.record("잘못된 미리보기 수락")
            } catch HejoError.decoding {
            } catch {
                Issue.record(error)
            }
        }
    }

    @Test("취소된 미리보기 조회는 뒤늦게 도착한 빈 응답을 표시하지 않는다")
    func cancelledRead() async {
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: CancelledScreenTransport())
        let read = Task { try await client.browserPreviewFrame(topicID: "t", deliveryID: "d") }
        await #expect(throws: CancellationError.self) { try await read.value }
    }

    @Test("73차 선택 필드 frame_id·width·height 디코드")
    func decodesInteractionFields() async throws {
        let full = try #require(try await frame(#","profile":"atlas","frame_id":"frm_1","width":1280,"height":720"#))
        #expect(full.frameID == "frm_1" && full.width == 1280 && full.height == 720)
        #expect(full.isInteractive && full.profile == "atlas")

        // 구 서버(필드 없음)와 일부만 있거나 틀린 값은 화면만 보이고 누르기는 숨긴다.
        for fields in ["", #","frame_id":"frm_1""#, #","frame_id":"frm_1","width":1280"#,
                       #","frame_id":"","width":1280,"height":720"#, #","frame_id":"frm_1","width":0,"height":720"#,
                       #","frame_id":7,"width":1280,"height":720"#, #","frame_id":"frm_1","width":"1280","height":720"#] {
            let result = try #require(try await frame(fields), "\(fields)")
            #expect(!result.isInteractive && result.frameID == nil && result.width == nil && result.height == nil, "\(fields)")
            #expect(result.jpeg.count == 16)
        }
    }

    @Test("화면 직접 누르기: 요청 본문과 성공")
    func clickRequestBody() async throws {
        server.stub { _ in .json(200, #"{"clicked":true}"#) }
        try await api.clickBrowserPreview(topicID: "t1", deliveryID: "d2", frameID: "frm_1", x: 0.5, y: 0.75)
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/topics/t1/deliveries/d2/browser-preview/click")
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        #expect(request.bodyJSON == .object(["frame_id": .string("frm_1"), "x": .number(0.5), "y": .number(0.75)]))
    }

    @Test("화면 직접 누르기: 범위 밖 비율은 보내지 않는다")
    func clickRejectsOutOfRange() async {
        server.stub { _ in .json(200, #"{"clicked":true}"#) }
        for (x, y) in [(-0.01, 0.5), (0.5, 1.01), (.nan, 0.5), (0.5, .infinity)] {
            do {
                try await api.clickBrowserPreview(topicID: "t1", deliveryID: "d2", frameID: "frm_1", x: x, y: y)
                Issue.record("범위 밖 누르기 수락")
            } catch HejoError.invalidRequest {
            } catch {
                Issue.record(error)
            }
        }
        #expect(server.requests.isEmpty)
    }

    @Test("숫자 입력: 요청 본문과 누른 수")
    func keypadRequestBody() async throws {
        server.stub { _ in .json(200, #"{"pressed":6}"#) }
        let pressed = try await api.pressBrowserPreviewKeypad(topicID: "t1", deliveryID: "d2", frameID: "frm_1", digits: "000000")
        #expect(pressed == 6)
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/topics/t1/deliveries/d2/browser-preview/keypad")
        #expect(request.bodyJSON == .object(["frame_id": .string("frm_1"), "digits": .string("000000")]))
    }

    @Test("확대 화면과 숫자 입력은 리디렉션을 따라 재전송하지 않는다", arguments: [307, 308])
    func keypadRefusesRedirect(status: Int) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KeypadRedirect.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: URLSessionTransport(session: session))
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            _ = try await client.browserPreviewStream(
                topicID: "t\(status)", deliveryID: "d2", control: .init(topicID: "t\(status)", deliveryID: "d2"))
        }
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            _ = try await client.secureScreenStream(id: "t\(status)", control: .init(id: "t\(status)"))
        }
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            try await client.takeBrowserPreviewControl(
                topicID: "t\(status)", deliveryID: "d2", frameID: "frm_1",
                control: .init(topicID: "t\(status)", deliveryID: "d2"))
        }
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            try await client.inputBrowserPreview(
                topicID: "t\(status)", deliveryID: "d2", frameID: "frm_1", input: .text("example"))
        }
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            _ = try await client.pressBrowserPreviewKeypad(
                topicID: "t\(status)", deliveryID: "d2", frameID: "frm_1", digits: "000000")
        }
    }

    @Test("확대 화면은 각 프레임에 입력 한 종류만 보내며 값은 설명에 담지 않는다")
    func previewInputs() async throws {
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store"], body: Data(#"{"applied":true}"#.utf8)))
        let text = BrowserPreviewInput.text("입력")
        #expect(String(reflecting: text) == "BrowserPreviewInput")
        #expect(Mirror(reflecting: text).children.isEmpty)
        try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "a", input: text)
        try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "b", input: .key("Backspace"))
        try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "c", input: .scroll(-800, x: 0, y: 0.25))
        let requests = server.requests
        try #require(requests.count == 3)
        #expect(requests.allSatisfy { $0.header("Cache-Control") == "no-store" && $0.header("X-Hejo-Control") == nil })
        #expect(requests[0].bodyJSON == .object(["frame_id": .string("a"), "text": .string("입력")]))
        #expect(requests[1].bodyJSON == .object(["frame_id": .string("b"), "key": .string("Backspace")]))
        #expect(requests[2].bodyJSON == .object(["frame_id": .string("c"), "scroll": .number(-800),
                                                "x": .number(0), "y": .number(0.25)]))
    }

    @Test("확대 화면은 잘못된 요청을 전송하지 않는다")
    func invalidInputs() async {
        let inputs: [BrowserPreviewInput] = [
            .text(""), .text("a\n"), .text(String(repeating: "가", count: 65)), .key("F5"),
            .scroll(0, x: 0, y: 0), .scroll(801, x: 0, y: 0), .scroll(1, x: 1, y: 0), .scroll(1, x: 0, y: .nan)
        ]
        for input in inputs {
            await #expect(throws: HejoError.self) {
                try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "f", input: input)
            }
        }
        await #expect(throws: HejoError.self) {
            try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "", input: .key("Enter"))
        }
        #expect(server.requests.isEmpty)
    }

    @Test("확대 화면 입력은 실패 시 값을 노출하거나 재전송하지 않고 성공 응답을 엄격히 검사한다")
    func inputFailures() async {
        func submit() async throws {
            try await api.inputBrowserPreview(topicID: "t", deliveryID: "d", frameID: "f", input: .text("example"))
        }
        server.stub(.json(409, #"{"error":{"code":"preview_stale","message":"example","details":{"text":"example"}}}"#))
        await #expect(throws: HejoError.conflict(.other, ServerMessage(code: "preview_stale"))) { try await submit() }
        server.stub(.failure(.timedOut))
        await #expect(throws: HejoError.connectionFailed(.timeout)) { try await submit() }
        server.stub(.json(200, #"{"applied":true}"#))
        await #expect(throws: HejoError.self) { try await submit() }
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store"], body: Data(#"{"applied":false}"#.utf8)))
        await #expect(throws: HejoError.self) { try await submit() }
        #expect(server.requests.count == 4)
    }

    @Test("숫자 입력: 형식이 틀리면 보내지 않고 오류 설명에 값이 없다")
    func keypadRejectsInvalidDigitsWithoutEchoing() async {
        server.stub { _ in .json(200, #"{"pressed":1}"#) }
        for digits in ["", "0000000000000", "00a0", "00 00", "٠٠"] {
            do {
                _ = try await api.pressBrowserPreviewKeypad(topicID: "t1", deliveryID: "d2", frameID: "frm_1", digits: digits)
                Issue.record("틀린 숫자 수락")
            } catch let error as HejoError {
                guard case .invalidRequest = error else { Issue.record(error); continue }
                if !digits.isEmpty { #expect(!String(describing: error).contains(digits)) }
            } catch {
                Issue.record(error)
            }
        }
        #expect(server.requests.isEmpty)
    }

    @Test("409 preview_stale·keypad_not_found를 구별한다")
    func distinguishesConflicts() async throws {
        func failure(_ code: String, keypad: Bool) async -> BrowserPreviewActionFailure? {
            server.stub { _ in .json(409, #"{"error":{"code":"\#(code)","message":"m","details":{}}}"#) }
            do {
                if keypad {
                    _ = try await api.pressBrowserPreviewKeypad(topicID: "t1", deliveryID: "d2", frameID: "frm_1", digits: "000000")
                } else {
                    try await api.clickBrowserPreview(topicID: "t1", deliveryID: "d2", frameID: "frm_1", x: 0, y: 1)
                }
                Issue.record("409인데 성공")
                return nil
            } catch let error as HejoError {
                return error.browserPreviewFailure
            } catch {
                Issue.record(error)
                return nil
            }
        }
        #expect(await failure("preview_stale", keypad: false) == .stale)
        #expect(await failure("preview_stale", keypad: true) == .stale)
        #expect(await failure("keypad_not_found", keypad: true) == .keypadNotFound)
        #expect(await failure("topic_busy", keypad: false) == nil)
        #expect(HejoError.invalidRequest(ServerMessage(code: "preview_stale")).browserPreviewFailure == nil)
    }

    @Test("성공 응답 형식이 틀리면 디코드 오류")
    func rejectsMalformedActionResponses() async {
        server.stub { _ in .json(200, #"{"clicked":false}"#) }
        await #expect(throws: HejoError.self) {
            try await api.clickBrowserPreview(topicID: "t1", deliveryID: "d2", frameID: "frm_1", x: 0.5, y: 0.5)
        }
        server.stub { _ in .json(200, #"{"pressed":-1}"#) }
        await #expect(throws: HejoError.self) {
            _ = try await api.pressBrowserPreviewKeypad(topicID: "t1", deliveryID: "d2", frameID: "frm_1", digits: "000000")
        }
    }
}
