import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 6절 **스킬 전체 목록과 한글 검색**,
// docs/changes/skill-catalog/handoff.md 3.2절(경로 둘)·9절 T3(예전 플러그인 404·405, 오류 구별).

/// 요청을 그대로 기록하고 정해 둔 응답을 주는 가짜 전송(제한 시간까지 본다).
private final class CatalogFakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let responder: @Sendable (URLRequest) throws -> HTTPResponse

    init(_ responder: @escaping @Sendable (URLRequest) throws -> HTTPResponse) { self.responder = responder }

    convenience init(status: Int = 200, json: String) {
        self.init { _ in HTTPResponse(status: status, body: Data(json.utf8)) }
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try responder(request)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

private func catalogClient(_ transport: CatalogFakeTransport) -> SkillHubClient {
    let credential = HermesCredential.sessionCookie("hermes_session_at=tok_example_1")
    return SkillHubClient(
        hermes: HermesClient(credential: credential, transport: transport),
        plugin: PluginClient(credential: credential, transport: transport))
}

private let emptyPage = #"{"state":"ready","refreshing":false,"generated_at":null,"items":[],"total":0,"next":null,"match":null,"sources":[]}"#
private let emptyTerms = #"{"groups":[],"origin":"words","complete":true}"#
private let secretQuery = "비밀스러운검색어"

/// 두 경로의 요청. 오류 구별은 둘이 같아야 하므로 시험마다 모두 돌린다. 검색어 자리에는 오류 글에 남으면 안 되는 말을 넣는다.
private let catalogCalls: [(label: String, call: @Sendable (SkillHubClient) async throws -> Void)] = [
    ("catalog", { _ = try await $0.catalog(groups: [[secretQuery]], source: nil, cursor: nil, limit: 100) }),
    ("terms", { _ = try await $0.terms(query: secretQuery, generate: false) }),
    ("terms(AI)", { _ = try await $0.terms(query: secretQuery, generate: true) }),
]

@Suite("스킬 전체 목록과 검색어 풀이 요청(SkillHubClient, T3)")
struct SkillCatalogClientTests {
    /// 요청이 한 번만, 플러그인 경로로, 로그인 쿠키와 함께 갔는지 보고 본문을 돌려준다.
    private func body(of transport: CatalogFakeTransport, path: String, timeout: TimeInterval) throws -> JSONValue {
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/plugins/hejo_app" + path)
        #expect(request.url?.query == nil, "검색어나 직원이 주소에 실리지 않는다")
        #expect(request.timeoutInterval == timeout)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "hermes_session_at=tok_example_1")
        return try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
    }

    // MARK: 요청

    @Test("전체 목록: 고르지 않은 출처와 첫 쪽의 커서도 null로 보낸다(네 필드 모두 필수)")
    func catalogSendsNullForMissingFields() async throws {
        let transport = CatalogFakeTransport(json: emptyPage)
        _ = try await catalogClient(transport).catalog(groups: [], source: nil, cursor: nil, limit: 100)
        #expect(try body(of: transport, path: "/skills/catalog", timeout: 15)
            == .object(["groups": .array([]), "source": .null, "cursor": .null, "limit": .number(100)]))
    }

    @Test("전체 목록: 묶음·출처·커서·개수를 받은 그대로 보낸다")
    func catalogSendsEveryField() async throws {
        let transport = CatalogFakeTransport(json: emptyPage)
        _ = try await catalogClient(transport).catalog(
            groups: [["유튜브", "youtube"], ["a\"*"]], source: "skills.sh", cursor: "cur_example_skills_2", limit: 1)
        #expect(try body(of: transport, path: "/skills/catalog", timeout: 15) == .object([
            "groups": .array([.array([.string("유튜브"), .string("youtube")]), .array([.string("a\"*")])]),
            "source": .string("skills.sh"), "cursor": .string("cur_example_skills_2"), "limit": .number(1),
        ]))
    }

    @Test("검색어 풀이: AI를 부를 수 있을 때만 40초를 기다린다", arguments: [(false, 15.0), (true, 40.0)])
    func termsRequest(generate: Bool, timeout: TimeInterval) async throws {
        let transport = CatalogFakeTransport(json: emptyTerms)
        _ = try await catalogClient(transport).terms(query: " 블렌더 강좌 ", generate: generate)
        #expect(try body(of: transport, path: "/skills/terms", timeout: timeout)
            == .object(["query": .string(" 블렌더 강좌 "), "generate": .bool(generate)]))
    }

    // MARK: 응답

    @Test("전체 목록: 모든 필드를 읽는다")
    func catalogReplyIsDecoded() async throws {
        let transport = CatalogFakeTransport(json: #"""
        {"state":"ready","refreshing":true,"generated_at":"2026-12-24T03:00:00+00:00",
         "items":[{"identifier":"example/skills/video-notes","name":"video-notes","description":"","source":"github","trust_level":"trusted","repo":"example/skills"},
                  {"identifier":"example-weekly-report","name":"weekly-report","description":"d","source":"clawhub","trust_level":"community","repo":null}],
         "total":90000,"next":"cur_2","match":"any","sources":[{"id":"clawhub","count":60000},{"id":"github","count":30000}]}
        """#)
        let page = try await catalogClient(transport).catalog(groups: [["video"], ["notes"]], source: nil, cursor: nil, limit: 2)
        #expect(page == SkillCatalogPage(
            state: .ready, refreshing: true, generatedAt: "2026-12-24T03:00:00+00:00",
            items: [
                HubSkill(identifier: "example/skills/video-notes", name: "video-notes", source: "github",
                         trustLevel: "trusted", repo: "example/skills"),
                HubSkill(identifier: "example-weekly-report", name: "weekly-report", description: "d", source: "clawhub",
                         trustLevel: "community"),
            ],
            total: 90000, next: "cur_2", match: .any,
            sources: [SkillCatalogSource(id: "clawhub", count: 60000), SkillCatalogSource(id: "github", count: 30000)]))
    }

    @Test("전체 목록: 받는 중과 받지 못함은 오류가 아니라 상태다", arguments: [
        ("preparing", SkillCatalogPage.State.preparing), ("unavailable", .unavailable),
    ])
    func catalogStatesAreValues(raw: String, state: SkillCatalogPage.State) async throws {
        let transport = CatalogFakeTransport(json: emptyPage.replacingOccurrences(of: "\"ready\"", with: "\"\(raw)\""))
        let page = try await catalogClient(transport).catalog(groups: [], source: nil, cursor: nil, limit: 100)
        #expect(page == SkillCatalogPage(state: state))
    }

    @Test("검색어 풀이: 묶음·나온 곳·완전한지를 읽는다", arguments: [
        ("words", SkillTerms.Origin.words, false), ("saved", .saved, true), ("ai", .ai, true),
    ])
    func termsReplyIsDecoded(raw: String, origin: SkillTerms.Origin, complete: Bool) async throws {
        let transport = CatalogFakeTransport(json: #"{"groups":[["블렌더","blender"],["강좌"]],"origin":"\#(raw)","complete":\#(complete)}"#)
        let terms = try await catalogClient(transport).terms(query: "블렌더 강좌", generate: false)
        #expect(terms == SkillTerms(groups: [["블렌더", "blender"], ["강좌"]], origin: origin, complete: complete))
    }

    @Test("모르는 상태나 빠진 필드는 짐작하지 않고 해석 실패로 던진다")
    func malformedRepliesThrowDecoding() async throws {
        let catalog: @Sendable (SkillHubClient) async throws -> Void = {
            _ = try await $0.catalog(groups: [[secretQuery]], source: nil, cursor: nil, limit: 100)
        }
        let terms: @Sendable (SkillHubClient) async throws -> Void = { _ = try await $0.terms(query: secretQuery, generate: false) }
        let cases: [(String, @Sendable (SkillHubClient) async throws -> Void)] = [
            (emptyPage.replacingOccurrences(of: "\"ready\"", with: "\"later\""), catalog),
            (emptyPage.replacingOccurrences(of: "\"match\":null", with: "\"match\":\"some\""), catalog),
            (emptyPage.replacingOccurrences(of: "\"total\":0,", with: ""), catalog),
            ("<html>", catalog),
            (#"{"groups":[["\#(secretQuery)"]],"origin":"guess","complete":true}"#, terms),
            (#"{"groups":["\#(secretQuery)"],"origin":"words","complete":true}"#, terms),
            (#"{"groups":[["\#(secretQuery)"]],"origin":"words"}"#, terms),
        ]
        for (reply, call) in cases {
            await #expect("\(reply)") { try await call(catalogClient(CatalogFakeTransport(json: reply))) } throws: {
                guard case HejoError.decoding = $0 else { return false }
                return !everyText(of: $0).contains(secretQuery)
            }
        }
    }

    // MARK: 오류

    /// 오류에 실린 글 전부(코드·글·details와 사람이 읽는 설명).
    private func everyText(of error: Error) -> String {
        var texts = [String(describing: error), String(reflecting: error), error.localizedDescription]
        if let message = (error as? HejoError)?.serverMessage {
            texts += [message.code ?? "", message.message ?? "", JSONValue.object(message.details).compactText]
        }
        return texts.joined(separator: "\n")
    }

    @Test("경로가 없는 404와 코드 없는 405는 예전 플러그인이다", arguments: [
        (404, #"{"detail":"Not Found"}"#),
        (404, #"{"detail":"No such API endpoint: /api/plugins/hejo_app/skills/catalog"}"#),
        (405, #"{"detail":"Method Not Allowed"}"#),  // Hermes 웹앱이 없는 경로의 POST에 주는 답
        (405, ""),
    ])
    func missingRouteMeansOldPlugin(status: Int, body: String) async throws {
        for (label, call) in catalogCalls {
            let transport = CatalogFakeTransport(status: status, json: body)
            await #expect(throws: SkillHubError.catalogUnavailable, "\(label)") { try await call(catalogClient(transport)) }
            #expect(transport.requests.count == 1, "\(label): 다시 보내지 않는다")
        }
    }

    @Test("다른 실패는 예전 플러그인으로 바꾸지 않고 저마다의 오류로 던진다", arguments: [
        (404, #"{"detail":"Plugin not found"}"#, HejoError.pluginNotEnabled),
        (404, #"{"error":{"code":"profile_not_found","message":"m"}}"#, .notFound(.profile, ServerMessage(code: "profile_not_found", message: "m"))),
        (404, #"{"error":{"code":"not_found","message":"Not Found"}}"#, .http(status: 404, ServerMessage(code: "not_found", message: "Not Found"))),
        (404, #"{"detail":"Session not found"}"#, .http(status: 404, ServerMessage(message: "Session not found"))),
        (404, "", .http(status: 404, ServerMessage())),
        (405, #"{"error":{"code":"not_allowed","message":"m"}}"#, .http(status: 405, ServerMessage(code: "not_allowed", message: "m"))),
        (400, #"{"error":{"code":"invalid_cursor","message":"m"}}"#, .invalidCursor(ServerMessage(code: "invalid_cursor", message: "m"))),
        (400, #"{"error":{"code":"invalid_request","message":"m","details":{"field":"groups"}}}"#,
         .invalidRequest(ServerMessage(code: "invalid_request", message: "m", details: ["field": .string("groups")]))),
        (401, #"{"error":"unauthenticated","detail":"session expired"}"#, .unauthorized(ServerMessage(code: "unauthenticated", message: "session expired"))),
        (500, #"{"detail":"Not Found"}"#, .http(status: 500, ServerMessage(message: "Not Found"))),
        (502, #"{"error":{"code":"hermes_error","message":"m"}}"#, .hermesError(ServerMessage(code: "hermes_error", message: "m"))),
        (503, #"{"error":{"code":"hermes_unavailable","message":"m"}}"#, .hermesUnavailable(ServerMessage(code: "hermes_unavailable", message: "m"))),
    ])
    func otherFailuresKeepTheirType(status: Int, body: String, expected: HejoError) async throws {
        for (label, call) in catalogCalls {
            let transport = CatalogFakeTransport(status: status, json: body)
            await #expect("\(label) HTTP \(status)") { try await call(catalogClient(transport)) } throws: {
                $0 as? HejoError == expected && !everyText(of: $0).contains(secretQuery)
            }
        }
    }

    @Test("시간 초과와 연결 거부는 연결 실패로, 취소는 취소로 올리고 검색어를 싣지 않는다")
    func transportFailuresAreClassified() async throws {
        for (label, call) in catalogCalls {
            for (code, failure) in [(URLError.Code.timedOut, ConnectionFailure.timeout), (.cannotConnectToHost, .refused)] {
                let transport = CatalogFakeTransport { _ in throw URLError(code, userInfo: [NSLocalizedDescriptionKey: secretQuery]) }
                await #expect("\(label)") { try await call(catalogClient(transport)) } throws: {
                    $0 as? HejoError == .connectionFailed(failure) && !everyText(of: $0).contains(secretQuery)
                }
            }
            let cancelled = CatalogFakeTransport { _ in throw URLError(.cancelled) }
            await #expect(throws: CancellationError.self, "\(label)") { try await call(catalogClient(cancelled)) }
        }
    }
}
