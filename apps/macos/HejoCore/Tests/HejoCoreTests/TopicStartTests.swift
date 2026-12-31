import Foundation
import Testing

@testable import HejoCore

// hejo-v1-2 T-03-01: 주제와 첫 글 한 번에 만들기(`POST /projects/{project_id}/topics/start`)의 요청 본문과 응답 해석,
// 그리고 실패를 '확정된 거절'(4xx + 계약 오류 본문)과 '결과 모름'(그 밖 전부)으로 나누는 규칙(REQ-HV12-03 AC-04·05).
// 예시 재생은 `ContractExampleTests`의 `topics-start-*.json` 항목이 맡는다.

private let startPath = "/api/plugins/hejo_app/projects/proj_example_3/topics/start"

private func okBody() throws -> String {
    let example = try ExampleFiles.load("plugin", "topics-start-ok.json")
    return String(decoding: try JSONEncoder().encode(example.response), as: UTF8.self)
}

private func client(_ server: MockServer) -> PluginClient {
    PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
}

/// 한 번 호출하고 던져진 시작 실패를 돌려준다(성공하면 `nil`).
private func failure(_ outcome: MockOutcome) async -> TopicStartFailure? {
    let server = MockServer()
    server.stub(outcome)
    do {
        _ = try await client(server).startTopic(projectID: "proj_example_3", text: "메일 확인해 줘")
        return nil
    } catch let error as TopicStartFailure {
        return error
    } catch {
        Issue.record("TopicStartFailure가 아닌 오류 \(error)")
        return nil
    }
}

@Suite("hejo-v1-2 시작 요청(T-03-01)")
struct TopicStartTests {
    @Test func onlyMatchingPreflightErrorsAreDefinitive() async {
        for (status, code) in [(502, "hermes_error"), (503, "hermes_unavailable")] {
            let body = #"{"error":{"code":"\#(code)","message":"모델 목록 확인 실패"}}"#
            guard case .rejected? = await failure(.json(status, body)) else {
                Issue.record("쓰기 전 실패를 구분하지 못함 \(status)")
                continue
            }
            guard case .unknown? = await failure(.json(status == 502 ? 503 : 502, body)) else {
                Issue.record("상태와 코드가 다르면 결과 모름")
                continue
            }
        }
    }

    @Test func startOverridesEncodeOnlySelectedFields() async throws {
        let server = MockServer()
        server.stub(.json(201, try okBody()))
        let choice = TopicStartSettings(model: ModelRef(provider: "example", id: "alpha"), reasoning: .high, permission: .plan)
        _ = try await client(server).startTopic(projectID: "proj_example_3", text: "질문",
                                                settings: ["mira": choice, "nova": .init(reasoning: .low)])
        #expect(server.requests.first?.bodyJSON == .object([
            "text": .string("질문"), "settings": .object([
                "mira": .object(["model": .object(["provider": .string("example"), "id": .string("alpha")]),
                                 "reasoning": .string("High"), "permission": .string("Plan")]),
                "nova": .object(["reasoning": .string("Low")])
            ])
        ]))
    }

    // T-03-01: 글만 → 본문은 `{"text": …}` 하나(다른 키 없음). 응답의 topic·message·deliveries·recipient_rule을 해석한다.
    @Test func t03_01_textOnlyBodyAndResponseDecoding() async throws {
        let server = MockServer()
        server.stub(.json(201, try okBody()))
        let result = try await client(server).startTopic(projectID: "proj_example_3", text: "메일 확인해 줘")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST" && request.path == startPath)
        #expect(request.bodyJSON == .object(["text": .string("메일 확인해 줘")]))
        #expect(result.topic.id == "topic_example_20" && result.topic.flightCode == "HJ001")
        #expect(result.message.seq == 1 && result.message.authorKind == .user && result.message.topicID == result.topic.id)
        #expect(result.deliveries.map(\.recipientProfile) == ["mira"])
        #expect(result.recipientRule == .lead)
    }

    // T-03-01: `to`·첨부·`client_message_id`가 있으면 그대로 싣는다(첨부는 `{name, mime, data_base64}`). 빈 `to`·빈 첨부는 키를 뺀다.
    @Test func t03_01_mentionAttachmentAndClientMessageIDBody() async throws {
        let server = MockServer()
        server.stub(.json(201, try okBody()))
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        _ = try await client(server).startTopic(
            projectID: "proj_example_3", text: "@nova 봐 줘", to: ["nova", "mira"],
            attachments: [TopicStartAttachment(name: "a.png", mime: "image/png", data: bytes),
                          TopicStartAttachment(name: "b.txt", mime: "text/plain", data: Data("메모".utf8))],
            clientMessageID: "cmid_1")
        _ = try await client(server).startTopic(projectID: "proj_example_3", text: "글", to: [], attachments: [])
        let first = try #require(server.requests.first?.bodyJSON)
        #expect(first == .object([
            "text": .string("@nova 봐 줘"),
            "to": .array([.string("nova"), .string("mira")]),
            "attachments": .array([
                .object(["name": .string("a.png"), "mime": .string("image/png"), "data_base64": .string(bytes.base64EncodedString())]),
                .object(["name": .string("b.txt"), "mime": .string("text/plain"), "data_base64": .string(Data("메모".utf8).base64EncodedString())]),
            ]),
            "client_message_id": .string("cmid_1"),
        ]))
        #expect(server.requests.last?.bodyJSON == .object(["text": .string("글")]))
    }

    // 시크릿 대화: 켰을 때만 `secret: true`를 싣고(꺼져 있으면 키가 없다), 주제의 `secret`은 참일 때만 읽고 다시 내보낸다.
    @Test func secretIsSentAndReadOnlyWhenOn() async throws {
        let server = MockServer()
        let example = try ExampleFiles.load("plugin", "topics-start-secret.json")
        server.stub(.json(201, String(decoding: try JSONEncoder().encode(example.response), as: UTF8.self)))
        let result = try await client(server).startTopic(projectID: "proj_example_3", text: "글", secret: true)
        #expect(server.requests.first?.bodyJSON == .object(["text": .string("글"), "secret": .bool(true)]))
        #expect(result.topic.secret && result.topic.title == "시크릿 대화")

        server.stub(.json(201, try okBody()))
        let plain = try await client(server).startTopic(projectID: "proj_example_3", text: "글", secret: false)
        #expect(server.requests.last?.bodyJSON == .object(["text": .string("글")]))
        #expect(!plain.topic.secret)

        func keys(_ topic: Topic) throws -> Set<String> {
            Set(try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(topic)) as? [String: Any]).keys)
        }
        #expect(try keys(result.topic).contains("secret"))
        #expect(try !keys(plain.topic).contains("secret"))
    }

    // 확정된 거절: 4xx + 계약 오류 본문. 값은 기존 분류 그대로다.
    @Test func t03_01_fourHundredsWithContractErrorBodyAreRejections() async throws {
        let cases: [(Int, String)] = [
            (422, "no_recipient"), (422, "not_a_member"), (400, "invalid_request"), (413, "attachment_too_large"),
            (400, "too_many_attachments"), (404, "project_not_found"),
        ]
        for (status, code) in cases {
            let outcome = MockOutcome.json(status, #"{"error":{"code":"\#(code)","message":"거절","details":{}}}"#)
            let result = await failure(outcome)
            guard case .rejected(let error)? = result else {
                Issue.record("\(status) \(code): 확정된 거절이어야 한다 \(String(describing: result))")
                continue
            }
            #expect(error.serverMessage?.code == code)
        }
        if case .rejected(.noRecipient)? = await failure(.json(422, #"{"error":{"code":"no_recipient","message":"없음"}}"#)) {} else {
            Issue.record("422 no_recipient는 .noRecipient로 분류된다")
        }
    }

    // 결과 모름: 응답 없음 / 본문 없는 4xx·Hermes 모양 4xx / 쓰기 전 실패가 확인되지 않은 5xx / 2xx 해석 실패.
    @Test func t03_01_everythingElseIsUnknown() async throws {
        let outcomes: [(String, MockOutcome)] = [
            ("응답 없음(연결 거부)", .failure(.cannotConnectToHost)),
            ("응답 없음(시간 초과)", .failure(.timedOut)),
            ("본문 없는 404(옛 플러그인)", .response(status: 404)),
            ("Hermes 모양 404", .json(404, #"{"detail":"Plugin not found"}"#)),
            ("Hermes 모양 401", .json(401, #"{"detail":"Unauthorized"}"#)),
            ("error가 문자열인 400", .json(400, #"{"error":"bad"}"#)),
            ("본문 없는 502", .response(status: 502)),
            ("계약 코드 없는 문자열 오류", .json(502, #"{"error":"hermes_error"}"#)),
            ("계약 형식 500 internal_error", .json(500, #"{"error":{"code":"internal_error","message":"내부 오류"}}"#)),
            ("계약 형식 503 db_unavailable", .json(503, #"{"error":{"code":"db_unavailable","message":"DB"}}"#)),
            ("201에 잘린 JSON", .json(201, String(try okBody().prefix(120)))),
            ("201에 빈 본문", .response(status: 201)),
        ]
        for (label, outcome) in outcomes {
            let result = await failure(outcome)
            guard case .unknown? = result else {
                Issue.record("\(label): 결과 모름이어야 한다 \(String(describing: result))")
                continue
            }
        }
        if case .unknown(.internalError)? = await failure(.json(500, #"{"error":{"code":"internal_error","message":"x"}}"#)) {} else {
            Issue.record("계약 형식 500은 결과 모름(.internalError)")
        }
        if case .unknown(.connectionFailed(.refused))? = await failure(.failure(.cannotConnectToHost)) {} else {
            Issue.record("연결 거부는 결과 모름(.connectionFailed)")
        }
        if case .unknown(.decoding)? = await failure(.json(201, "{\"topic\":")) {} else {
            Issue.record("201 해석 실패는 결과 모름(.decoding)")
        }
    }

    // 계약 오류 본문 판정: 최상위 `error` 객체 안의 문자열 `code`만 인정한다.
    @Test func t03_01_contractErrorBodyDetection() {
        #expect(HejoError.hasContractErrorBody(Data(#"{"error":{"code":"no_recipient"}}"#.utf8)))
        #expect(!HejoError.hasContractErrorBody(Data()))
        #expect(!HejoError.hasContractErrorBody(Data("<html>".utf8)))
        #expect(!HejoError.hasContractErrorBody(Data(#"{"error":"unauthenticated","detail":"x"}"#.utf8)))
        #expect(!HejoError.hasContractErrorBody(Data(#"{"error":{"message":"코드 없음"}}"#.utf8)))
        #expect(!HejoError.hasContractErrorBody(Data(#"{"error":{"code":""}}"#.utf8)))
        #expect(!HejoError.hasContractErrorBody(Data(#"{"detail":"Not Found"}"#.utf8)))
    }
}
