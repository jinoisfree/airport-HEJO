import Foundation
import Testing
@testable import HejoCore

@Suite("전용 인증 화면")
struct SecureScreenTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    private let frame = #"{"frame_id":"frame_example_1","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1,"origin":"https://example.com"}"#

    private func success(_ json: String) {
        server.stub(.response(status: 200, headers: ["Cache-Control": "private, no-store"], body: Data(json.utf8)))
    }

    @Test("연속 도움 화면의 스크롤 쌍은 입력 가능한 그림에서만 받는다")
    func wheel() async throws {
        let control = SecureScreenControl(id: "s")
        let id = String(repeating: "01", count: 16)
        let headers = ["Cache-Control": "no-store", "Content-Type": "application/x-ndjson"]
        let fields = #""scroll_id":"\#(id)","scroll_seq":2147483646"#
        let body = frame.dropLast() + "," + fields + "}\n"
        server.stub(.response(status: 200, headers: headers, body: Data(body.utf8)))
        let stream = try await api.secureScreenStream(id: "s", control: control)
        var reader = stream.makeAsyncIterator()
        guard case .frame(let picture) = try await reader.next() else {
            Issue.record("도움 화면 누락")
            return
        }
        #expect(picture.scrollID == id && picture.scrollSeq == 2147483646)
        success(#"{"applied":true}"#)
        try await api.submitSecureScreen(id: "s", scrollID: id, scrollSeq: 2147483647,
                                         scroll: 800, x: 0, y: 0, control: control)
        #expect(server.requests.last?.header("X-Hejo-Control") == (try control.header(for: "s")))
        success(String(body))
        await #expect(throws: HejoError.self) { try await api.secureInputScreenState(id: "s", control: control) }
        for invalid in [#""scroll_id":"\#(id)""#, #""scroll_seq":0"#, fields + #","extra":0"#,
                        #""scroll_id":"\#(id)","scroll_seq":-1"#, #""scroll_id":"\#(id)","scroll_seq":true"#] {
            let line = frame.dropLast() + "," + invalid + "}\n"
            server.stub(.response(status: 200, headers: headers, body: Data(line.utf8)))
            await #expect(throws: HejoError.self) {
                for try await _ in try await api.secureScreenStream(id: "s", control: control) {
                    Issue.record("잘못된 스크롤 쌍")
                }
            }
        }
    }

    @Test("취소된 화면 조회는 뒤늦게 도착한 응답을 디코딩하지 않는다")
    func cancelledRead() async {
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: CancelledScreenTransport())
        let read = Task { try await client.secureInputScreenState(id: "s", control: .init(id: "s")) }
        await #expect(throws: CancellationError.self) { try await read.value }
    }

    @Test("전용 화면 조회와 두 입력 형식은 쿼리·캐시 없이 전송하고 완료는 기존 경로로 보낸다")
    func lifecycle() async throws {
        let control = SecureScreenControl(id: "sin_1")
        server.stub(.json(200, #"{"items":[{"id":"sin_1","mode":"screen","label":"인증","origin":"격리 창","expires":1899996400},{"id":"sin_2","mode":"screen","label":"인증","origin":"https://example.com","expires":1899996400}]}"#))
        let items = try await api.secureInputs(topicID: "t1")
        #expect(items.map(\.mode) == [.screen])
        #expect(items.first?.origin == "격리 창")
        success(frame)
        let first = try await api.secureInputScreen(id: "sin_1", control: control)
        #expect(first.frameID == "frame_example_1")
        #expect(first.width == 1 && first.height == 1)
        #expect(String(reflecting: first) == "SecureScreenFrame")
        success(#"{"applied":true}"#)
        try await api.submitSecureScreen(id: "sin_1", frameID: first.frameID, x: 0, y: 0.75, control: control)
        try await api.submitSecureScreen(id: "sin_1", frameID: "frame_example_2", text: "입력", control: control)
        server.stub(.json(200, #"{"state":"done"}"#))
        try await api.finishSecureInput(id: "sin_1", control: control)
        let requests = server.requests
        try #require(requests.count == 5)
        let proof = try #require(requests[1].header("X-Hejo-Control"))
        #expect(proof.utf8.count == 64)
        #expect(proof.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(requests[0].header("X-Hejo-Control") == nil)
        #expect(requests.dropFirst().allSatisfy { $0.header("X-Hejo-Control") == proof })
        #expect(String(reflecting: control) == "SecureScreenControl")
        #expect(Mirror(reflecting: control).children.isEmpty)
        #expect(requests.map(\.method) == ["GET", "GET", "POST", "POST", "POST"])
        for request in requests[1...3] {
            #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_1/screen")
            #expect(request.queryItems.isEmpty)
            #expect(request.header("Cache-Control") == "no-store")
            #expect(request.header("Cookie") == "hermes_session_at=sample")
        }
        #expect(requests[1].body.isEmpty)
        #expect(requests[2].bodyJSON == .object(["frame_id": .string("frame_example_1"), "x": .number(0), "y": .number(0.75)]))
        #expect(requests[3].bodyJSON == .object(["frame_id": .string("frame_example_2"), "text": .string("입력")]))
        #expect(requests[4].path == "/api/plugins/hejo_app/secure-inputs/sin_1")
        #expect(requests[4].bodyJSON == .object(["action": .string("done")]))
    }

    @Test("화면 요청만 만료값 0을 무기한으로 읽고 이전 서버의 양수 시각은 유지한다")
    func screenExpiration() async throws {
        server.stub(.json(200, """
        {"items":[
          {"id":"live","mode":"screen","label":"인증","origin":"현재 탭","expires":0},
          {"id":"legacy","mode":"screen","label":"인증","origin":"격리 창","expires":1899996400},
          {"id":"invalid","mode":"screen","label":"인증","origin":"현재 탭","expires":-1},
          {"id":"text","mode":"text","label":"인증","origin":"https://example.com","expires":0},
          {"id":"keypad","mode":"keypad","label":"인증","origin":"https://example.com","expires":0},
          {"id":"picture","mode":"picture","label":"인증","origin":"https://example.com","expires":0},
          {"id":"wait","mode":"wait","label":"인증","origin":"https://example.com","expires":0}
        ]}
        """))
        let items = try await api.secureInputs(topicID: "t1")
        try #require(items.map(\.id) == ["live", "legacy"])
        #expect(items[0].expires == 0)
        #expect(items[0].expiresAt == .distantFuture)
        #expect(items[1].expiresAt == Date(timeIntervalSince1970: 1899996400))
    }

    @Test("화면을 열 때마다 새 증명을 만들고 다른 요청에는 보내지 않는다")
    func isolation() async throws {
        success(frame)
        let first = SecureScreenControl(id: "s")
        _ = try await api.secureInputScreen(id: "s", control: first)
        _ = try await api.secureInputScreen(id: "s", control: .init(id: "s"))
        _ = try await api.secureInputScreen(id: "other", control: .init(id: "other"))
        await #expect(throws: HejoError.self) {
            try await api.finishSecureInput(id: "other", control: first)
        }
        let proofs = server.requests.compactMap { $0.header("X-Hejo-Control") }
        #expect(server.requests.count == 3)
        #expect(Set(proofs).count == 3)
        server.stub(.json(200, #"{"state":"done"}"#))
        try await api.finishSecureInput(id: "wait")
        server.stub(.json(200, #"{"state":"cancelled"}"#))
        try await api.cancelSecureInput(id: "s")
        #expect(server.requests.suffix(2).allSatisfy { $0.header("X-Hejo-Control") == nil })
    }

    @Test("완료 거절 응답이 증명을 반사해도 오류에는 코드만 남는다")
    func finishFailure() async throws {
        let control = SecureScreenControl(id: "s")
        success(frame)
        _ = try await api.secureInputScreen(id: "s", control: control)
        let proof = try #require(server.requests.first?.header("X-Hejo-Control"))
        server.stub(.json(409, #"{"error":{"code":"secure_input_stale","message":"\#(proof)"}}"#))
        await #expect(throws: HejoError.conflict(.other, ServerMessage(code: "secure_input_stale"))) {
            try await api.finishSecureInput(id: "s", control: control)
        }
        #expect(server.requests.count == 2)
    }

    @Test("출처 변경 시 명시적 승인 한 번만 보내고 스크롤 양 끝값을 허용한다")
    func transitions() async throws {
        let control = SecureScreenControl(id: "s")
        success(#"{"state":"confirm","origin":"https://example.com","confirmation_id":"confirm_example_1"}"#)
        let confirm = try await api.secureInputScreenState(id: "s", control: control)
        #expect(confirm == .confirm(origin: "https://example.com", confirmationID: "confirm_example_1"))
        #expect(String(reflecting: confirm) == "SecureScreenState")
        #expect(server.requests.map(\.method) == ["GET"])
        success(#"{"applied":true}"#)
        try await api.approveSecureScreen(id: "s", confirmationID: "confirm_example_1", control: control)
        try await api.submitSecureScreen(id: "s", frameID: "a", scroll: -800, control: control)
        try await api.submitSecureScreen(id: "s", frameID: "b", scroll: 800, control: control)
        let requests = server.requests
        try #require(requests.map(\.method) == ["GET", "POST", "POST", "POST"])
        let proof = try #require(requests[0].header("X-Hejo-Control"))
        #expect(requests.allSatisfy { $0.header("X-Hejo-Control") == proof })
        #expect(requests[1].bodyJSON == .object(["confirmation_id": .string("confirm_example_1")]))
        #expect(requests[2].bodyJSON == .object(["frame_id": .string("a"), "scroll": .number(-800)]))
        #expect(requests[3].bodyJSON == .object(["frame_id": .string("b"), "scroll": .number(800)]))
    }

    private var preview: String {
        frame.replacingOccurrences(of: #""frame_id":"frame_example_1""#, with: #""state":"preview""#)
    }

    @Test("대기와 표시 전용 화면은 입력용 화면으로 사용할 수 없고 같은 증명으로 조회만 이어간다")
    func readiness() async throws {
        let control = SecureScreenControl(id: "s")
        success(#"{"state":"waiting"}"#)
        let waiting = try await api.secureInputScreenState(id: "s", control: control)
        #expect(waiting == .waiting)
        await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "s", control: control) }
        success(preview)
        guard case .preview(let image) = try await api.secureInputScreenState(id: "s", control: control) else {
            Issue.record("표시 전용 화면이 필요하다")
            return
        }
        #expect(String(reflecting: image) == "SecureScreenPreview")
        #expect(Mirror(reflecting: image).children.isEmpty)
        await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "s", control: control) }
        success(frame)
        let ready = try await api.secureInputScreen(id: "s", control: control)
        #expect(ready.preview == image)
        let proof = try #require(server.requests.first?.header("X-Hejo-Control"))
        #expect(server.requests.count == 5)
        #expect(server.requests.allSatisfy { $0.method == "GET" && $0.header("X-Hejo-Control") == proof })
    }

    @Test("대기와 표시 전용 화면에서 권한 혼합, 잘못된 그림, 캐시 허용을 거절한다")
    func invalidPreviews() async {
        for response in [
            #"{"state":"waiting","frame_id":"f"}"#,
            #"{"state":"waiting","origin":"https://example.com"}"#,
            preview.replacingOccurrences(of: "}", with: #","frame_id":"f"}"#),
            preview.replacingOccurrences(of: "preview", with: "unknown"),
            preview.replacingOccurrences(of: "https:", with: "http:"),
            preview.replacingOccurrences(of: "iVBOR", with: "ZZZZZ"),
            preview.replacingOccurrences(of: #""width":1"#, with: #""width":2"#)
        ] {
            success(response)
            await #expect(throws: HejoError.self) { try await api.secureInputScreenState(id: "s", control: .init(id: "s")) }
        }
        for response in [#"{"state":"waiting"}"#, preview] {
            server.stub(.json(200, response))
            await #expect(throws: HejoError.self) { try await api.secureInputScreenState(id: "s", control: .init(id: "s")) }
        }
    }

    @Test("출처 없는 구형 화면·상태 혼합·잘못된 전환을 거부한다")
    func invalidStates() async {
        for response in [
            frame.replacingOccurrences(of: #","origin":"https://example.com""#, with: ""),
            frame.replacingOccurrences(of: "https:", with: "http:"),
            #"{"state":"start"}"#,
            #"{"state":"start","origin":"https://example.com"}"#,
            #"{"state":"confirm","origin":"https://example.com","confirmation_id":" "}"#,
            #"{"state":"confirm","origin":"http://example.com","confirmation_id":"c"}"#,
            #"{"state":"confirm","origin":"https://example.com","confirmation_id":"c","png":""}"#
        ] {
            success(response)
            await #expect(throws: HejoError.self) { try await api.secureInputScreenState(id: "s", control: .init(id: "s")) }
        }
    }

    @Test("이동 후 새 출처에는 기본 포트가 아닌 명시적 포트를 표시한다")
    func documentPort() async throws {
        success(#"{"state":"confirm","origin":"https://example.com:8443","confirmation_id":"c"}"#)
        let state = try await api.secureInputScreenState(id: "s", control: .init(id: "s"))
        #expect(state == .confirm(origin: "https://example.com:8443", confirmationID: "c"))
    }

    @Test("화면 식별자·화면 크기·PNG·캐시 정책·입력 성공 응답을 엄격하게 검사한다")
    func invalidResponses() async {
        for (old, new) in [("frame_example_1", ""), ("frame_example_1", "a\\nb"), ("iVBOR", "ZZZZZ"),
                           ("rkJggg==", ""), (#""width":1"#, #""width":2"#), (#""height":1"#, #""height":true"#),
                           (#""width":1"#, #""width":"1""#), ("rkJggg==", "rkJggg!!"),
                           ("}", #","extra":0}"#), ("}", #","state":null}"#)] {
            success(frame.replacingOccurrences(of: old, with: new))
            await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "sin_1", control: .init(id: "sin_1")) }
        }
        server.stub(.json(200, frame))
        await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "sin_1", control: .init(id: "sin_1")) }
        for body in [#"{"applied":false}"#, #"{"applied":1}"#, #"{"applied":true,"extra":true}"#, #"{"state":"done"}"#] {
            success(body)
            await #expect(throws: HejoError.self) {
                try await api.submitSecureScreen(id: "sin_1", frameID: "frame_example_1", text: "example", control: .init(id: "sin_1"))
            }
        }
    }

    @Test("잘못된 출처의 화면은 표시하지 않고 추가 요청도 보내지 않는다")
    func invalidOrigins() async throws {
        for origin in ["http://example.com", "https://example.com/", "https://example.com:443",
                       "https://example.com?", "https://example.com#", "https://user@example.com",
                       "https://localhost", "https://127.0.0.1", "https://example..com", "https://example.com\n"] {
            let encoded = String(decoding: try JSONEncoder().encode(origin), as: UTF8.self)
            success(frame.replacingOccurrences(of: #""https://example.com""#, with: encoded))
            await #expect(throws: HejoError.self) { try await api.secureInputScreenState(id: "s", control: .init(id: "s")) }
        }
        #expect(server.requests.allSatisfy { $0.method == "GET" })
    }

    @Test("특수키는 한 화면에 하나씩 제어권 증명과 함께 보낸다")
    func specialKeys() async throws {
        let control = SecureScreenControl(id: "s")
        let keys = ["Enter", "Backspace", "Delete", "Tab", "Escape", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"]
        success(#"{"applied":true}"#)
        for (index, key) in keys.enumerated() {
            try await api.submitSecureScreen(id: "s", frameID: "f\(index)", key: key, control: control)
        }
        let requests = server.requests
        try #require(requests.count == keys.count)
        let proof = try #require(requests.first?.header("X-Hejo-Control"))
        for (index, request) in requests.enumerated() {
            #expect(request.header("X-Hejo-Control") == proof)
            #expect(request.bodyJSON == .object(["frame_id": .string("f\(index)"), "key": .string(keys[index])]))
        }
    }

    @Test("잘못된 값과 일반 값 제출은 한 번도 전송하지 않는다")
    func noInvalidSubmission() async {
        for key in ["", "enter", "Enter\n", "a", "Control+A", "F5"] {
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", key: key, control: .init(id: "s")) }
        }
        for scroll in [Int.min, -801, 0, 801, Int.max] {
            await #expect(throws: HejoError.self) {
                try await api.submitSecureScreen(id: "s", frameID: "f", scroll: scroll, x: 0, y: 0, control: .init(id: "s"))
            }
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", scroll: scroll, control: .init(id: "s")) }
        }
        await #expect(throws: HejoError.self) { try await api.approveSecureScreen(id: "s", confirmationID: "x y", control: .init(id: "s")) }
        for bad in [-0.01, 1, Double.infinity, Double.nan] {
            await #expect(throws: HejoError.self) {
                try await api.submitSecureScreen(id: "s", frameID: "f", scroll: 1, x: bad, y: 0, control: .init(id: "s"))
            }
            await #expect(throws: HejoError.self) {
                try await api.submitSecureScreen(id: "s", frameID: "f", scroll: -1, x: 0, y: bad, control: .init(id: "s"))
            }
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", x: bad, y: 0, control: .init(id: "s")) }
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", x: 0, y: bad, control: .init(id: "s")) }
        }
        for bad in ["", "a\n", String(repeating: "e\u{301}", count: 33)] {
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", text: bad, control: .init(id: "s")) }
        }
        await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "", text: "example", control: .init(id: "s")) }
        await #expect(throws: HejoError.self) { try await api.submitSecureInput(id: "s", mode: .screen, value: "example") }
        #expect(server.requests.isEmpty)
    }

    @Test("실패 코드는 유지하되 반사된 본문을 버리고 전송 결과가 불명확해도 재시도하지 않는다")
    func noReplay() async {
        for code in ["secure_input_stale", "secure_input_unconfirmed"] {
            server.stub(.json(409, #"{"error":{"code":"\#(code)","message":"example","details":{"text":"example"}}}"#))
            await #expect(throws: HejoError.conflict(.other, ServerMessage(code: code))) {
                try await api.submitSecureScreen(id: "s", frameID: "f", text: "example", control: .init(id: "s"))
            }
        }
        server.stub(.failure(.timedOut))
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await api.submitSecureScreen(id: "s", frameID: "f", text: "example", control: .init(id: "s"))
        }
        #expect(server.requests.count == 3)
    }
}
