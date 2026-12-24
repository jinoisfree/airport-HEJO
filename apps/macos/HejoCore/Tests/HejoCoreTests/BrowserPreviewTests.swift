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

    private func events(_ records: Data..., control: BrowserPreviewControl? = nil) async throws -> [BrowserPreviewEvent] {
        let body = records.reduce(Data(), +)
        // 작은 레코드는 길이 필드 중간에서도 나뉘게 하고 큰 그림은 조각 수를 줄인다.
        server.stub(.response(status: 200, headers: ScreenWire.headers, body: body, chunkSize: body.count > 4096 ? 4099 : 9))
        var received: [BrowserPreviewEvent] = []
        for try await event in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d", control: control) {
            received.append(event)
        }
        return received
    }

    private func frames(_ events: [BrowserPreviewEvent]) -> [BrowserPreviewFrame] {
        events.compactMap { if case .frame(let frame?) = $0 { frame } else { nil } }
    }

    @Test("제어 중인 연속 미리보기 그림에서만 스크롤 순번을 받고 같은 증명을 보낸다")
    func wheel() async throws {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        let id = String(repeating: "ab", count: 16)
        let jpeg = jpegEnvelope(size: 512 * 1024)
        let record = ScreenWire.record(
            #"{"kind":"verified","image":"jpeg","frame_id":"f","width":2,"height":4,"scroll_id":"\#(id)","scroll_seq":0}"#, jpeg)
        server.stub(.response(status: 200, headers: ScreenWire.headers, body: record, chunkSize: 16001))
        await #expect(throws: HejoError.decoding("스크롤이 허용되지 않은 화면")) {
            for try await _ in try await api.browserPreviewEvents(topicID: "t", deliveryID: "d") {
                Issue.record("제어권 없이 스크롤을 받았다")
            }
        }
        let stream = try await api.browserPreviewEvents(topicID: "t", deliveryID: "d", control: control)
        var reader = stream.makeAsyncIterator()
        guard case .frame(let frame?) = try await reader.next() else {
            Issue.record("확인된 그림이 필요하다")
            return
        }
        #expect(frame.jpeg == jpeg && frame.isVerified)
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

    @Test("사이트 이름은 출처 모양일 때만 받고, 없거나 틀려도 화면은 그대로 보인다")
    func decodesOrigin() async throws {
        let base = #","frame_id":"frm_1","width":10,"height":10"#
        #expect(try await frame(base + #","origin":"https://example.com:8443""#)?.origin == "https://example.com:8443")
        #expect(try await frame(base)?.origin == nil)
        for bad in [#""https://example.com/path""#, #""https://user@example.com""#, #""https://example.com?q=1""#,
                    #""javascript:alert(1)""#, #""""#, "1", "null"] {
            let result = try #require(try await frame(base + #","origin":"# + bad))
            #expect(result.origin == nil && result.frameID == "frm_1", "\(bad)")
        }
    }

    @Test("화면에 보내는 글은 2000자까지와 줄바꿈·탭을 받고, 보안 카드의 64자는 그대로다")
    func screenTextLimits() async throws {
        let longest = String(repeating: "가", count: ScreenText.maxLength - 3) + "\n\t끝"
        #expect(ScreenText.isValid(longest))
        #expect(try BrowserPreviewInput.text(longest).fields() == ["text": .string(longest)])
        for bad in ["", longest + "x", "a\rb", "a\u{0}b", "a\u{2028}b", "a\u{2029}b"] {
            #expect(!ScreenText.isValid(bad))
            #expect(throws: HejoError.self) { try BrowserPreviewInput.text(bad).fields() }
        }
        #expect(!SecureInputRequest.isValidValue(String(repeating: "a", count: 65), mode: .text))
        #expect(!SecureInputRequest.isValidValue("a\nb", mode: .text))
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
            _ = try await client.browserPreviewEvents(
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
            .text(""), .text("a\r"), .text(String(repeating: "가", count: 2001)), .key("F5"),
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

    @Test("연속 전송: 화면 없음·확인 그림·표시 그림·포인터·연결 확인을 해석하고 잘못된 포인터와 모르는 종류는 버린다")
    func streamEvents() async throws {
        let verified = jpegEnvelope(size: 16)
        let display = jpegEnvelope(size: 32)
        let received = try await events(
            ScreenWire.record(#"{"kind":"state","frame":null}"#),
            ScreenWire.record(#"{"kind":"verified","image":"jpeg","profile":"atlas","frame_id":"frm_1","width":1280,"height":720}"#, verified),
            ScreenWire.record(#"{"kind":"display","image":"jpeg","profile":"atlas","width":1280,"height":720}"#, display),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"move","x":1,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"move","x":-0.1,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"drag","x":0.1,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"move","x":"0.1","y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"move","x":1e400,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer"}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"move","x":0.25,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"click","x":0,"y":0.999}}"#),
            ScreenWire.record(#"{"kind":"future","frame":7}"#),
            ScreenWire.record(#"{"kind":"state"}"#))
        let move = try #require(ScreenPointer(kind: .move, x: 0.25, y: 0.5))
        let click = try #require(ScreenPointer(kind: .click, x: 0, y: 0.999))
        try #require(received.count == 6)
        #expect(received[0] == .frame(nil))
        #expect(received[3...] == [.pointer(move), .pointer(click), .alive])
        let pictures = frames(received)
        try #require(pictures.count == 2)
        #expect(pictures[0].isVerified && pictures[0].isInteractive && pictures[0].frameID == "frm_1")
        #expect(pictures[0].jpeg == verified && pictures[0].imageFormat == .jpeg && pictures[0].profile == "atlas")
        #expect(!pictures[1].isVerified && pictures[1].frameID == nil && pictures[1].jpeg == display)
        #expect(pictures[1].width == 1280 && pictures[1].height == 720 && pictures[1].profile == "atlas")
        #expect(String(reflecting: move) == "ScreenPointer" && Mirror(reflecting: move).children.isEmpty)
        for (x, y) in [(Double.nan, 0.5), (0.5, .infinity), (1, 0), (0, -0.0001)] {
            #expect(ScreenPointer(kind: .click, x: x, y: y) == nil)
        }
    }

    @Test("연속 전송: 표시 그림의 frame_id는 쓰지 않고 사용자 제어 연결에서는 포인터를 무시한다")
    func streamControl() async throws {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        let id = String(repeating: "cd", count: 16)
        let received = try await events(
            ScreenWire.record(#"{"kind":"pointer","pointer":{"kind":"click","x":0.5,"y":0.5}}"#),
            ScreenWire.record(#"{"kind":"display","image":"jpeg","frame_id":"frm_9","width":2,"height":4,"scroll_id":"\#(id)","scroll_seq":3}"#,
                              jpegEnvelope(size: 16)),
            control: control)
        try #require(received.count == 1)
        let frame = try #require(frames(received).first)
        #expect(!frame.isVerified && frame.frameID == nil)
        #expect(frame.scrollID == id && frame.scrollSeq == 3 && frame.width == 2 && frame.height == 4)
    }

    @Test("연속 전송: 스크롤 쌍은 제어 중인 그림 레코드에만, JPEG 서명·크기·종류를 검사한다")
    func streamRejects() async throws {
        let control = BrowserPreviewControl(topicID: "t", deliveryID: "d")
        let scroll = #","scroll_id":"\#(String(repeating: "ab", count: 16))","scroll_seq":1"#
        let picture = jpegEnvelope(size: 16)
        let cases: [(Data, BrowserPreviewControl?, HejoError)] = [
            (ScreenWire.record(#"{"kind":"display","image":"jpeg"\#(scroll)}"#, picture), nil,
             .decoding("스크롤이 허용되지 않은 화면")),
            (ScreenWire.record(#"{"kind":"state","frame":null\#(scroll)}"#), control, .decoding("스크롤이 허용되지 않은 화면")),
            (ScreenWire.record(#"{"kind":"display","image":"jpeg","scroll_id":"abc","scroll_seq":1}"#, picture), control,
             .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"display","image":"jpeg"}"#, Data([0xff, 0xd8, 0xfe, 0xff, 0xd9])), nil,
             .decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류")),
            (ScreenWire.record(#"{"kind":"verified","image":"jpeg","frame_id":"f"}"#, Data([0xff, 0xd8, 0xff, 0x00])), nil,
             .decoding("브라우저 미리보기 JPEG 형식 또는 크기 오류")),
            (ScreenWire.record(#"{"kind":"display","image":"jpeg"}"#, jpegEnvelope(size: 512 * 1024 + 1)), nil,
             .decoding("화면 응답 크기 초과")),
            (ScreenWire.record(#"{"kind":"display","image":"png"}"#, picture), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"display"}"#, picture), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"display","image":"jpeg"}"#), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"display","image":"jpeg","frame":"x"}"#, picture), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"state","frame":"x"}"#), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record(#"{"kind":"state","frame":null}"#, picture), nil, .decoding("미리보기 응답 형식 오류")),
            (ScreenWire.record("not json"), nil, .decoding("미리보기 응답 형식 오류")),
        ]
        for (record, control, error) in cases {
            await #expect(throws: error) { _ = try await events(record, control: control) }
        }
        let largest = try await events(ScreenWire.record(#"{"kind":"display","image":"jpeg"}"#, jpegEnvelope(size: 512 * 1024)))
        #expect(frames(largest).first?.jpeg.count == 512 * 1024)
    }

    @Test("성능 기록: 120KB JPEG의 옛 JSON+Base64 해석과 새 레코드 해석(합격선 없음)")
    func decodeTiming() throws {
        let jpeg = jpegEnvelope(size: 120 * 1024)
        let fields = #""frame_id":"frm_1","width":1280,"height":720"#
        let line = Data(#"{"frame":"\#(jpeg.base64EncodedString())",\#(fields)}"#.utf8) + Data([0x0A])
        let record = ScreenWire.record(#"{"kind":"verified","image":"jpeg",\#(fields)}"#, jpeg)
        let runs = 500
        let clock = ContinuousClock()
        var decoded = 0
        let old = try clock.measure {
            for _ in 0..<runs {
                // 옛 방식: 줄 끝을 찾아 한 줄을 모은 뒤 JSON과 Base64를 푼다.
                let end = try #require(line.firstIndex(of: 0x0A))
                var buffer = Data()
                buffer.append(line[..<end])
                if try PluginClient.decodeBrowserPreview(buffer, allowsScroll: false) != nil { decoded += 1 }
            }
        }
        let new = try clock.measure {
            for _ in 0..<runs {
                var parser = ScreenRecordParser(maxBody: 512 * 1024)
                for item in parser.append(record) {
                    if case .ready(.frame(_?), _) = try PluginClient.previewItem(item.header, item.body, allowsScroll: false) {
                        decoded += 1
                    }
                }
            }
        }
        #expect(decoded == runs * 2)
        func average(_ duration: Duration) -> String {
            String(format: "%.1fµs", Double(duration.components.attoseconds) / 1e12 / Double(runs)
                + Double(duration.components.seconds) * 1e6 / Double(runs))
        }
        print("화면 해석 평균(\(runs)회, 120KB): JSON+Base64 \(average(old)), 이진 레코드 \(average(new))")
    }
}
