import Foundation
import Testing
@testable import HejoCore

/// 일반 응답 대역과 달리 URLSession에 실제 리디렉션 결정을 요청한다.
private final class SecureInputRedirect: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.lastPathComponent != "replayed" else {
            Issue.record("보안 입력 POST를 재전송했다")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var next = request
        next.url = url.appendingPathComponent("replayed")
        let status = url.lastPathComponent == "cancel" ? 308 : 307
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": next.url!.absoluteString])!
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("보안 입력 카드(75차)")
struct SecureInputTests {
    private let server = MockServer()

    private var api: PluginClient {
        PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: server.transport)
    }

    @Test("목록 디코드: 올바른 항목만 받고 요청은 쿼리 없는 GET")
    func decodesList() async throws {
        server.stub { _ in
            .json(200, #"""
            {"items":[
              {"id":"sin_1","mode":"text","label":"2단계 인증번호","origin":"https://example.com","expires":1899996400},
              {"id":"sin_2","mode":"keypad","label":"결제 비밀번호","origin":"https://example.com","expires":1899996500},
              {"id":"sin_3","mode":"voice","label":"모르는 방식","origin":"https://example.com","expires":1899996500},
              {"id":"","mode":"text","label":"빈 id","origin":"https://example.com","expires":1899996500},
              {"id":"sin_5","mode":"text","label":"","origin":"https://example.com","expires":1899996500},
              {"id":"sin_6","mode":"text","label":"시각 없음","origin":"https://example.com"}
            ]}
            """#)
        }
        let items = try await api.secureInputs(topicID: "t1")
        #expect(items == [
            SecureInputRequest(id: "sin_1", mode: .text, label: "2단계 인증번호", origin: "https://example.com", expires: 1899996400),
            SecureInputRequest(id: "sin_2", mode: .keypad, label: "결제 비밀번호", origin: "https://example.com", expires: 1899996500)
        ])
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/topics/t1/secure-inputs")
        #expect(request.queryItems.isEmpty)
        #expect(request.header("Cookie") == "hermes_session_at=sample")
    }

    @Test("값 넣기: 요청 본문 {value}와 entered")
    func submitRequestBody() async throws {
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        try await api.submitSecureInput(id: "sin_1", mode: .keypad, value: "000000")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_1")
        #expect(request.header("Content-Type") == "application/json")
        #expect(request.bodyJSON == .object(["value": .string("000000")]))
    }

    @Test("제출과 취소는 리디렉션으로 POST를 반복하지 않는다")
    func refusesRedirects() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SecureInputRedirect.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=sample"),
                                  transport: URLSessionTransport(session: session))
        await #expect(throws: HejoError.http(status: 307, ServerMessage())) {
            try await client.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
        }
        await #expect(throws: HejoError.http(status: 308, ServerMessage())) {
            try await client.cancelSecureInput(id: "sin_1")
        }
        await #expect(throws: HejoError.http(status: 307, ServerMessage())) {
            try await client.finishSecureInput(id: "sin_1")
        }
        await #expect(throws: HejoError.http(status: 307, ServerMessage())) {
            try await client.submitSecureInput(id: "sin_1", keys: Array(PictureFixture.keys().prefix(6)))
        }
        await #expect(throws: HejoError.http(status: 307, ServerMessage())) {
            _ = try await client.secureInputPicture(id: "sin_1")
        }
    }

    @Test("취소: 빈 본문 POST와 cancelled")
    func cancelRequestBody() async throws {
        server.stub { _ in .json(200, #"{"state":"cancelled"}"#) }
        try await api.cancelSecureInput(id: "sin_1")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_1/cancel")
        #expect(request.bodyJSON == .object([:]))
    }

    @Test("409 미입력·결과 불명과 404를 구별한다")
    func distinguishesFailures() async throws {
        func failure(_ status: Int, _ code: String, cancel: Bool = false) async -> SecureInputFailure? {
            server.stub { _ in .json(status, #"{"error":{"code":"\#(code)","message":"m","details":{}}}"#) }
            do {
                if cancel {
                    try await api.cancelSecureInput(id: "sin_1")
                } else {
                    try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
                }
                Issue.record("오류인데 성공")
                return nil
            } catch let error as HejoError {
                return error.secureInputFailure
            } catch {
                Issue.record(error)
                return nil
            }
        }
        #expect(await failure(409, "secure_input_stale") == .stale)
        #expect(await failure(409, "secure_input_rejected") == .rejected)
        #expect(await failure(409, "secure_input_unconfirmed") == .unconfirmed)
        #expect(await failure(404, "secure_input_rejected") == nil)
        #expect(await failure(409, "keypad_not_found") == .keypadNotFound)
        #expect(await failure(404, "secure_input_not_found") == .notFound)
        #expect(await failure(404, "secure_input_not_found", cancel: true) == .notFound)
        #expect(await failure(409, "topic_busy") == nil)
        #expect(await failure(404, "not_found") == nil)
        #expect(HejoError.invalidRequest(ServerMessage(code: "secure_input_stale")).secureInputFailure == nil)
        // 400은 코드와 무관하게 선점 전 거부(미입력 확정)로 따로 구별한다.
        func notDelivered(_ status: Int, _ code: String) async -> Bool {
            server.stub { _ in .json(status, #"{"error":{"code":"\#(code)","message":"m","details":{}}}"#) }
            do {
                try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
                return false
            } catch let error as HejoError {
                return error.isSecureInputNotDelivered && error.secureInputFailure == nil
            } catch {
                return false
            }
        }
        #expect(await notDelivered(400, "invalid_request"))
        #expect(await notDelivered(400, "other_code"))
        let notFound = await notDelivered(404, "secure_input_not_found")
        let stale = await notDelivered(409, "secure_input_stale")
        let internalError = await notDelivered(500, "internal_error")
        #expect(!notFound && !stale && !internalError)
        #expect(!HejoError.connectionFailed(.timeout).isSecureInputNotDelivered)
        #expect(SecureInputFailure.stale.isDefinitelyNotEntered && SecureInputFailure.rejected.isDefinitelyNotEntered)
        #expect(SecureInputFailure.keypadNotFound.isDefinitelyNotEntered)
        #expect(!SecureInputFailure.notFound.isDefinitelyNotEntered && !SecureInputFailure.unconfirmed.isDefinitelyNotEntered)
    }

    @Test("형식이 틀린 값은 보내지 않고 오류 설명에 값이 없다")
    func rejectsInvalidValuesWithoutEchoing() async {
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        let cases: [(SecureInputMode, String)] = [
            (.keypad, ""), (.keypad, "0000000000000"), (.keypad, "00a0"), (.keypad, "00 00"), (.keypad, "٠٠"),
            (.text, ""), (.text, String(repeating: "0", count: 65)), (.text, "000\n000"), (.text, "000\t000"),
            (.text, "000\u{7f}000"), (.text, "0\u{2028}0"), (.text, "0\u{2029}0")
        ]
        for (mode, value) in cases {
            do {
                try await api.submitSecureInput(id: "sin_1", mode: mode, value: value)
                Issue.record("틀린 값 수락")
            } catch let error as HejoError {
                guard case .invalidRequest = error else { Issue.record(error); continue }
                if !value.isEmpty {
                    #expect(!String(describing: error).contains(value))
                    #expect(!error.localizedDescription.contains(value))
                }
            } catch {
                Issue.record(error)
            }
        }
        #expect(server.requests.isEmpty)
    }

    @Test("값 형식 경계")
    func valueBounds() {
        #expect(SecureInputRequest.isValidValue("000000", mode: .keypad))
        #expect(SecureInputRequest.isValidValue(String(repeating: "0", count: 12), mode: .keypad))
        #expect(SecureInputRequest.isValidValue("000000", mode: .text))
        #expect(SecureInputRequest.isValidValue(String(repeating: "0", count: 64), mode: .text))
        #expect(SecureInputRequest.isValidValue("0 0", mode: .text))
    }

    @Test("성공 응답 형식이 틀리면 디코드 오류")
    func rejectsMalformedResponses() async {
        server.stub { _ in .json(202, #"{"state":"entered"}"#) }
        await #expect(throws: HejoError.self) {
            try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
        }
        #expect(server.requests.count == 1)
        server.stub { _ in .json(200, #"{"state":"entered","code":"secure_input_unconfirmed"}"#) }
        await #expect(throws: HejoError.self) {
            try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
        }
        server.stub { _ in .json(200, #"{"state":"cancelled"}"#) }
        await #expect(throws: HejoError.self) {
            try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
        }
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        await #expect(throws: HejoError.self) { try await api.cancelSecureInput(id: "sin_1") }
        server.stub { _ in .json(200, #"{"items":"x"}"#) }
        await #expect(throws: HejoError.self) { _ = try await api.secureInputs(topicID: "t1") }
    }

    // MARK: 그림 숫자판·대기 카드(83·84차)

    @Test("목록: picture·wait를 받고 image는 wait에서만 참, 모르는 방식과 틀린 image는 버린다")
    func decodesPictureAndWait() async throws {
        server.stub { _ in
            .json(200, #"""
            {"items":[
              {"id":"sin_p","mode":"picture","label":"결제 비밀번호","origin":"https://example.com","expires":1899996400},
              {"id":"sin_w","mode":"wait","label":"휴대폰 앱에서 승인","origin":"https://example.com","expires":1899996400},
              {"id":"sin_q","mode":"wait","label":"QR 코드 로그인","origin":"https://example.com","expires":1899996400,"image":true},
              {"id":"sin_t","mode":"text","label":"인증번호","origin":"https://example.com","expires":1899996400,"image":true},
              {"id":"sin_x","mode":"wait","label":"틀린 그림 표시","origin":"https://example.com","expires":1899996400,"image":"yes"},
              {"id":"sin_v","mode":"video","label":"모르는 방식","origin":"https://example.com","expires":1899996400}
            ]}
            """#)
        }
        let items = try await api.secureInputs(topicID: "t1")
        #expect(items.map(\.id) == ["sin_p", "sin_w", "sin_q", "sin_t"])
        #expect(items.map(\.mode) == [.picture, .wait, .wait, .text])
        #expect(items.map(\.image) == [false, false, true, false])
        // 계약 모양으로 다시 쓰면 image는 참일 때만 실린다.
        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(items[2]))
        #expect(encoded["image"] == .bool(true))
        let plain = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(items[1]))
        #expect(plain["image"] == nil)
        #expect(!SecureInputRequest.isValidValue("000000", mode: .picture))
        #expect(!SecureInputRequest.isValidValue("000000", mode: .wait))
    }

    @Test("그림 조회: 쿼리 없는 GET, no-store, 키 열 개를 위치와 함께 읽는다")
    func decodesPictureKeys() async throws {
        let body = PictureFixture.keysBody()
        server.stub { _ in .response(status: 200, headers: ["Content-Type": "application/json"], body: body) }
        let picture = try await api.secureInputPicture(id: "sin_p")
        guard case .keys(let keys) = picture else { Issue.record("키가 아니다"); return }
        #expect(keys.count == 10)
        #expect(keys.map { [$0.row, $0.column] } == PictureFixture.positions.map { [$0.0, $0.1] })
        #expect(keys.allSatisfy { $0.png == PictureFixture.png() })
        // 설명 문자열에 키 ID·그림이 없다.
        #expect(!String(describing: picture).contains(keys[0].id))
        #expect(!String(describing: keys[0]).contains(keys[0].id))
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_p/picture")
        #expect(request.queryItems.isEmpty)
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.body.isEmpty)
    }

    @Test("그림 조회: 대기 카드의 표시 그림")
    func decodesWaitImage() async throws {
        let png = PictureFixture.png(width: 1024, height: 1024)
        server.stub { _ in .json(200, #"{"image":"\#(png.base64EncodedString())"}"#) }
        #expect(try await api.secureInputPicture(id: "sin_q") == .image(png))
    }

    @Test("그림 조회: 형식·개수·위치·크기가 하나라도 틀리면 디코드 오류")
    func rejectsMalformedPictures() async {
        func keys(_ change: (inout [[String: JSONValue]]) -> Void) -> Data {
            var list = PictureFixture.keyObjects()
            change(&list)
            return try! JSONEncoder().encode(JSONValue.object(["keys": .array(list.map { .object($0) })]))
        }
        let big = PictureFixture.png(width: 1, height: 1, padding: 64 * 1024)
        let bodies: [(String, Data)] = [
            ("9개", keys { $0.removeLast() }),
            ("11개", keys { $0.append($0[0]) }),
            ("중복 ID", keys { $0[1]["id"] = $0[0]["id"] }),
            ("중복 위치", keys { $0[1]["column"] = .number(0) }),
            ("허용되지 않은 위치(3,0)", keys { $0[9]["column"] = .number(0) }),
            ("허용되지 않은 위치(0,3)", keys { $0[2]["column"] = .number(3) }),
            ("소수 위치", keys { $0[0]["row"] = .number(0.5) }),
            ("문자열 위치", keys { $0[0]["row"] = .string("0") }),
            ("대문자 ID", keys { $0[0]["id"] = .string(String(repeating: "A", count: 32)) }),
            ("31자 ID", keys { $0[0]["id"] = .string(String(repeating: "a", count: 31)) }),
            ("추가 필드", keys { $0[0]["label"] = .string("1") }),
            ("필드 누락", keys { $0[0]["png"] = nil }),
            ("PNG 아님", keys { $0[0]["png"] = .string(Data("GIF89a-not-a-png-0000000".utf8).base64EncodedString()) }),
            ("base64 아님", keys { $0[0]["png"] = .string("%%%") }),
            ("257px", keys { $0[0]["png"] = .string(PictureFixture.png(width: 257, height: 1).base64EncodedString()) }),
            ("64KiB 초과", keys { $0[0]["png"] = .string(big.base64EncodedString()) }),
            ("keys와 image", try! JSONEncoder().encode(JSONValue.object([
                "keys": .array(PictureFixture.keyObjects().map { .object($0) }),
                "image": .string(PictureFixture.png().base64EncodedString())]))),
            ("추가 최상위 필드", try! JSONEncoder().encode(JSONValue.object([
                "keys": .array(PictureFixture.keyObjects().map { .object($0) }), "x": .null]))),
            ("빈 객체", Data("{}".utf8)),
            ("1MiB 초과", Data(#"{"image":""#.utf8) + Data(repeating: 0x41, count: 1024 * 1024) + Data(#""}"#.utf8)),
            ("1025px 그림", Data(#"{"image":"\#(PictureFixture.png(width: 1025, height: 10).base64EncodedString())"}"#.utf8)),
            ("512KiB 초과 그림", Data(#"{"image":"\#(PictureFixture.png(width: 10, height: 10, padding: 512 * 1024).base64EncodedString())"}"#.utf8)),
            ("PNG 아닌 그림", Data(#"{"image":"\#(Data(repeating: 0, count: 32).base64EncodedString())"}"#.utf8)),
            ("문자열 아닌 그림", Data(#"{"image":true}"#.utf8))
        ]
        for (name, body) in bodies {
            server.stub { _ in .response(status: 200, headers: ["Content-Type": "application/json"], body: body) }
            do {
                _ = try await api.secureInputPicture(id: "sin_p")
                Issue.record("\(name): 틀린 그림 응답을 받았다")
            } catch let error as HejoError {
                guard case .decoding = error else { Issue.record("\(name): \(error)"); continue }
            } catch {
                Issue.record("\(name): \(error)")
            }
        }
        // 경계 안쪽(256px, 64KiB)은 받는다.
        let edge = PictureFixture.png(width: 256, height: 256, padding: 64 * 1024 - 33)
        #expect(edge.count == 64 * 1024)
        let edgeBody = keys { $0[0]["png"] = .string(edge.base64EncodedString()) }
        server.stub { _ in .response(status: 200, body: edgeBody) }
        await #expect(throws: Never.self) { _ = try await api.secureInputPicture(id: "sin_p") }
    }

    @Test("그림 조회 404는 notFound이고 본문을 그림으로 읽지 않는다")
    func pictureNotFound() async {
        server.stub { _ in .json(404, #"{"error":{"code":"secure_input_not_found","message":"m","details":{}}}"#) }
        do {
            _ = try await api.secureInputPicture(id: "sin_p")
            Issue.record("404인데 성공")
        } catch let error as HejoError {
            #expect(error.secureInputFailure == .notFound)
        } catch {
            Issue.record(error)
        }
    }

    @Test("그림 키 제출: {keys} 여섯 개를 순서대로, 반복 허용, no-store")
    func submitKeys() async throws {
        let keys = PictureFixture.keys()
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        let chosen = [keys[9], keys[0], keys[0], keys[4], keys[2], keys[9]]
        try await api.submitSecureInput(id: "sin_p", keys: chosen)
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_p")
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.bodyJSON == .object(["keys": .array(chosen.map { .string($0.id) })]))
    }

    @Test("그림 키가 여섯 개가 아니면 보내지 않는다")
    func rejectsWrongKeyCount() async {
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        let keys = PictureFixture.keys()
        for count in [0, 5, 7] {
            let chosen = Array(repeating: keys[0], count: count)
            await #expect(throws: HejoError.self) { try await api.submitSecureInput(id: "sin_p", keys: chosen) }
        }
        #expect(server.requests.isEmpty)
        // 값 본문은 picture·wait 방식으로 보내지 않는다.
        await #expect(throws: HejoError.self) { try await api.submitSecureInput(id: "sin_p", mode: .picture, value: "000000") }
        await #expect(throws: HejoError.self) { try await api.submitSecureInput(id: "sin_w", mode: .wait, value: "000000") }
        #expect(server.requests.isEmpty)
    }

    @Test("완료: {action:done}, 성공은 정확히 {state:done}뿐")
    func finishWait() async throws {
        server.stub { _ in .json(200, #"{"state":"done"}"#) }
        try await api.finishSecureInput(id: "sin_w")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_w")
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.bodyJSON == .object(["action": .string("done")]))
        for body in [#"{"state":"entered"}"#, #"{"state":"done","x":"1"}"#, #"{}"#, #"{"state":true}"#] {
            server.stub { _ in .json(200, body) }
            await #expect(throws: HejoError.self) { try await api.finishSecureInput(id: "sin_w") }
        }
        server.stub { _ in .json(201, #"{"state":"done"}"#) }
        await #expect(throws: HejoError.self) { try await api.finishSecureInput(id: "sin_w") }
    }

    @Test("PNG 머리 검사")
    func pngHeader() {
        let size = SecureInputPNG.size(PictureFixture.png(width: 3, height: 7))
        #expect(size?.width == 3 && size?.height == 7)
        #expect(SecureInputPNG.size(PictureFixture.png(width: 0, height: 7)) == nil)
        #expect(SecureInputPNG.size(Data(PictureFixture.png().prefix(23))) == nil)
        var wrongChunk = PictureFixture.png()
        wrongChunk[12] = 0x69
        #expect(SecureInputPNG.size(wrongChunk) == nil)
        #expect(SecureInputPictureKey(id: String(repeating: "0", count: 32), row: 3, column: 1, png: PictureFixture.png()) != nil)
        #expect(SecureInputPictureKey(id: String(repeating: "0", count: 32), row: 3, column: 2, png: PictureFixture.png()) == nil)
        #expect(SecureInputPictureKey(id: String(repeating: "g", count: 32), row: 0, column: 0, png: PictureFixture.png()) == nil)
    }
}

/// 합성 그림 숫자판(실제 사이트 그림 아님).
enum PictureFixture {
    static let positions: [(Int, Int)] = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (2, 0), (2, 1), (2, 2), (3, 1)]

    /// 서명과 IHDR만 맞춘 PNG 모양의 바이트(`padding`만큼 뒤에 0을 붙인다).
    static func png(width: Int = 1, height: Int = 1, padding: Int = 0) -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
        bytes += Array("IHDR".utf8)
        for value in [width, height] {
            bytes += [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
        }
        bytes += [8, 6, 0, 0, 0, 0, 0, 0, 0]
        return Data(bytes) + Data(repeating: 0, count: padding)
    }

    static func id(_ index: Int) -> String {
        String(format: "%032x", index + 1)
    }

    static func keyObjects() -> [[String: JSONValue]] {
        positions.enumerated().map { index, position in
            ["id": .string(id(index)), "row": .number(Double(position.0)), "column": .number(Double(position.1)),
             "png": .string(png().base64EncodedString())]
        }
    }

    static func keysBody() -> Data {
        try! JSONEncoder().encode(JSONValue.object(["keys": .array(keyObjects().map { .object($0) })]))
    }

    static func keys() -> [SecureInputPictureKey] {
        positions.enumerated().map { index, position in
            SecureInputPictureKey(id: id(index), row: position.0, column: position.1, png: png())!
        }
    }
}
