import Foundation
import Testing
@testable import HejoCore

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

    @Test("취소: 빈 본문 POST와 cancelled")
    func cancelRequestBody() async throws {
        server.stub { _ in .json(200, #"{"state":"cancelled"}"#) }
        try await api.cancelSecureInput(id: "sin_1")
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/secure-inputs/sin_1/cancel")
        #expect(request.bodyJSON == .object([:]))
    }

    @Test("409 secure_input_stale·keypad_not_found, 404 secure_input_not_found를 구별한다")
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
        #expect(await failure(409, "keypad_not_found") == .keypadNotFound)
        #expect(await failure(404, "secure_input_not_found") == .notFound)
        #expect(await failure(404, "secure_input_not_found", cancel: true) == .notFound)
        #expect(await failure(409, "topic_busy") == nil)
        #expect(await failure(404, "not_found") == nil)
        #expect(HejoError.invalidRequest(ServerMessage(code: "secure_input_stale")).secureInputFailure == nil)
    }

    @Test("형식이 틀린 값은 보내지 않고 오류 설명에 값이 없다")
    func rejectsInvalidValuesWithoutEchoing() async {
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        let cases: [(SecureInputMode, String)] = [
            (.keypad, ""), (.keypad, "0000000000000"), (.keypad, "00a0"), (.keypad, "00 00"), (.keypad, "٠٠"),
            (.text, ""), (.text, String(repeating: "0", count: 65)), (.text, "000\n000"), (.text, "000\t000"),
            (.text, "000\u{7f}000")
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
        server.stub { _ in .json(200, #"{"state":"cancelled"}"#) }
        await #expect(throws: HejoError.self) {
            try await api.submitSecureInput(id: "sin_1", mode: .text, value: "000000")
        }
        server.stub { _ in .json(200, #"{"state":"entered"}"#) }
        await #expect(throws: HejoError.self) { try await api.cancelSecureInput(id: "sin_1") }
        server.stub { _ in .json(200, #"{"items":"x"}"#) }
        await #expect(throws: HejoError.self) { _ = try await api.secureInputs(topicID: "t1") }
    }
}
