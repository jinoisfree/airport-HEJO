import Foundation
import Testing
@testable import HejoCore

/// URLSession이 리디렉션을 따라가면 두 번째 요청도 이 대역에 도착한다.
private final class KeypadRedirect: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.lastPathComponent == "keypad" else {
            Issue.record("키패드 요청이 리디렉션 대상에 도착했다")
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

    @Test("숫자 입력은 리디렉션을 따라 재전송하지 않는다", arguments: [307, 308])
    func keypadRefusesRedirect(status: Int) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [KeypadRedirect.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: URLSessionTransport(session: session))
        await #expect(throws: HejoError.http(status: status, ServerMessage())) {
            _ = try await client.pressBrowserPreviewKeypad(
                topicID: "t\(status)", deliveryID: "d2", frameID: "frm_1", digits: "000000")
        }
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
