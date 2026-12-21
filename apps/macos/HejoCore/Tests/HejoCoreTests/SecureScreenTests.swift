import Foundation
import Testing
@testable import HejoCore

@Suite("전용 인증 화면")
struct SecureScreenTests {
    private let server = MockServer()
    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    private let frame = #"{"frame_id":"frame_example_1","png":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==","width":1,"height":1}"#

    private func success(_ json: String) {
        server.stub(.response(status: 200, headers: ["Cache-Control": "private, no-store"], body: Data(json.utf8)))
    }

    @Test("전용 화면 조회와 두 입력 형식은 쿼리·캐시 없이 전송하고 완료는 기존 경로로 보낸다")
    func lifecycle() async throws {
        server.stub(.json(200, #"{"items":[{"id":"sin_1","mode":"screen","label":"인증","origin":"https://example.com","expires":1899996400}]}"#))
        let items = try await api.secureInputs(topicID: "t1")
        #expect(items.map(\.mode) == [.screen])
        success(frame)
        let first = try await api.secureInputScreen(id: "sin_1")
        #expect(first.frameID == "frame_example_1")
        #expect(first.width == 1 && first.height == 1)
        #expect(String(reflecting: first) == "SecureScreenFrame")
        success(#"{"applied":true}"#)
        try await api.submitSecureScreen(id: "sin_1", frameID: first.frameID, x: 0, y: 0.75)
        try await api.submitSecureScreen(id: "sin_1", frameID: "frame_example_2", text: "입력")
        server.stub(.json(200, #"{"state":"done"}"#))
        try await api.finishSecureInput(id: "sin_1")
        let requests = server.requests
        try #require(requests.count == 5)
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

    @Test("화면 식별자·화면 크기·PNG·캐시 정책·입력 성공 응답을 엄격하게 검사한다")
    func invalidResponses() async {
        for (old, new) in [("frame_example_1", ""), ("frame_example_1", "a\\nb"), ("iVBOR", "ZZZZZ"),
                           ("rkJggg==", ""), (#""width":1"#, #""width":2"#), (#""height":1"#, #""height":true"#),
                           ("}", #","extra":0}"#)] {
            success(frame.replacingOccurrences(of: old, with: new))
            await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "sin_1") }
        }
        server.stub(.json(200, frame))
        await #expect(throws: HejoError.self) { try await api.secureInputScreen(id: "sin_1") }
        for body in [#"{"applied":false}"#, #"{"applied":1}"#, #"{"applied":true,"extra":true}"#, #"{"state":"done"}"#] {
            success(body)
            await #expect(throws: HejoError.self) {
                try await api.submitSecureScreen(id: "sin_1", frameID: "frame_example_1", text: "example")
            }
        }
    }

    @Test("잘못된 값과 일반 값 제출은 한 번도 전송하지 않는다")
    func noInvalidSubmission() async {
        for bad in [-0.01, 1, Double.infinity, Double.nan] {
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", x: bad, y: 0) }
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", x: 0, y: bad) }
        }
        for bad in ["", "a\n", String(repeating: "e\u{301}", count: 33)] {
            await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "f", text: bad) }
        }
        await #expect(throws: HejoError.self) { try await api.submitSecureScreen(id: "s", frameID: "", text: "example") }
        await #expect(throws: HejoError.self) { try await api.submitSecureInput(id: "s", mode: .screen, value: "example") }
        #expect(server.requests.isEmpty)
    }

    @Test("실패 코드는 유지하되 반사된 본문을 버리고 전송 결과가 불명확해도 재시도하지 않는다")
    func noReplay() async {
        for code in ["secure_input_stale", "secure_input_unconfirmed"] {
            server.stub(.json(409, #"{"error":{"code":"\#(code)","message":"example","details":{"text":"example"}}}"#))
            await #expect(throws: HejoError.conflict(.other, ServerMessage(code: code))) {
                try await api.submitSecureScreen(id: "s", frameID: "f", text: "example")
            }
        }
        server.stub(.failure(.timedOut))
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await api.submitSecureScreen(id: "s", frameID: "f", text: "example")
        }
        #expect(server.requests.count == 3)
    }
}
