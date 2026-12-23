import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 1.1절의 스킬 장터 행과 6절 **스킬 준비물과 쉬운 설명**,
// docs/changes/skill-market/handoff.md 4절(버튼 표의 요청·제한 시간)·4.1절(없음 판정)·4.2절(키 규칙).

/// 요청을 그대로 기록하고 정해 둔 응답을 주는 가짜 전송. `URLRequest`를 그대로 남겨 제한 시간까지 본다.
private final class SkillHubFakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let responder: @Sendable (URLRequest) throws -> HTTPResponse

    init(_ responder: @escaping @Sendable (URLRequest) throws -> HTTPResponse) { self.responder = responder }

    convenience init(status: Int = 200, json: String) {
        self.init { _ in HTTPResponse(status: status, body: Data(json.utf8)) }
    }

    var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try responder(request)
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

private func skillHubClient(_ transport: SkillHubFakeTransport) -> SkillHubClient {
    let credential = HermesCredential.sessionCookie("hermes_session_at=tok_example_1")
    return SkillHubClient(
        hermes: HermesClient(credential: credential, transport: transport),
        plugin: PluginClient(credential: credential, transport: transport))
}

private extension URLRequest {
    var queryPairs: [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
    var jsonBody: JSONValue? { httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) } }
}

/// 요청 하나의 기대 모양.
private struct SkillHubExpectation: Sendable {
    let label: String
    let method: String
    let path: String
    var query: [String: String] = [:]
    var body: JSONValue?
    var timeout: TimeInterval = 15
    let reply: String
    let call: @Sendable (SkillHubClient) async throws -> Void
}

private let skillSample = #"{"identifier":"official/finance/stocks","name":"stocks"}"#
private let actionSample = #"{"ok":true,"pid":4242,"name":"skills-update"}"#
private let mount = "/api/plugins/hejo_app"

private let skillHubExpectations: [SkillHubExpectation] = [
    .init(label: "officialSkills", method: "GET", path: "/api/skills/hub/official", query: ["profile": "atlas"],
          reply: #"{"skills":[\#(skillSample)]}"#) {
        try await #expect(try await $0.officialSkills(profile: "atlas").map(\.identifier) == ["official/finance/stocks"])
    },
    .init(label: "sources", method: "GET", path: "/api/skills/hub/sources", query: ["profile": "atlas"], timeout: 40,
          reply: #"{"sources":[{"id":"github","rate_limited":true}],"installed":{"official/finance/stocks":{"name":"stocks"}}}"#) {
        let state = try await $0.sources(profile: "atlas")
        #expect(state.sources == [HubSource(id: "github", label: "github", searchable: true, rateLimited: true)])
        #expect(state.installed == ["official/finance/stocks": HubInstalledEntry(name: "stocks")])
    },
    .init(label: "search", method: "GET", path: "/api/skills/hub/search",
          query: ["q": "회의 a+b", "source": "skills-sh", "limit": "50", "profile": "atlas"], timeout: 40,
          reply: #"{"results":[\#(skillSample)],"timed_out":["lobehub"]}"#) {
        let found = try await $0.search(query: "회의 a+b", source: "skills-sh", profile: "atlas")
        #expect(found.results.count == 1 && found.timedOut == ["lobehub"])
    },
    .init(label: "preview", method: "GET", path: "/api/skills/hub/preview",
          query: ["identifier": "official/finance/stocks", "profile": "atlas"], timeout: 40,
          reply: ##"{"identifier":"official/finance/stocks","name":"stocks","description":"","source":"official","trust_level":"builtin","repo":null,"skill_md":"# Stocks\n","files":["SKILL.md"]}"##) {
        try await #expect(try await $0.preview(identifier: "official/finance/stocks", profile: "atlas").skillMD == "# Stocks\n")
    },
    .init(label: "scan", method: "GET", path: "/api/skills/hub/scan",
          query: ["identifier": "official/finance/stocks", "profile": "atlas"], timeout: 90,
          reply: #"{"name":"stocks","identifier":"official/finance/stocks","trust_level":"builtin","verdict":"safe","policy":"ask","policy_reason":"r","findings":[]}"#) {
        try await #expect(try await $0.scan(identifier: "official/finance/stocks", profile: "atlas").isAllowed == false)
    },
    .init(label: "install", method: "POST", path: "/api/skills/hub/install",
          body: ["identifier": "official/finance/stocks", "profile": "atlas"], reply: actionSample) {
        try await #expect(try await $0.install(identifier: "official/finance/stocks", profile: "atlas") == HubAction(name: "skills-update", pid: 4242))
    },
    .init(label: "uninstall", method: "POST", path: "/api/skills/hub/uninstall",
          body: ["name": "stocks", "profile": "atlas"], reply: actionSample) {
        try await #expect(try await $0.uninstall(name: "stocks", profile: "atlas").pid == 4242)
    },
    .init(label: "updateAll", method: "POST", path: "/api/skills/hub/update", body: ["profile": "atlas"], reply: actionSample) {
        try await #expect(try await $0.updateAll(profile: "atlas").name == "skills-update")
    },
    .init(label: "updates", method: "GET", path: "/api/skills/hub/updates", query: ["profile": "atlas"], timeout: 40,
          reply: #"{"updates":[{"name":"stocks","identifier":"official/finance/stocks","source":"official"}]}"#) {
        try await #expect(try await $0.updates(profile: "atlas") == [HubUpdate(name: "stocks", identifier: "official/finance/stocks")])
    },
    // 작업 상태에는 직원을 붙이지 않는다.
    .init(label: "actionStatus", method: "GET", path: "/api/actions/skills-update/status", query: ["lines": "50"],
          reply: #"{"name":"skills-update","running":false,"exit_code":1,"pid":null,"lines":["a"]}"#) {
        try await #expect(try await $0.actionStatus(name: "skills-update")
            == HubActionStatus(name: "skills-update", running: false, exitCode: 1, pid: nil, lines: ["a"]))
    },
    .init(label: "installedSkills", method: "GET", path: "/api/skills", query: ["profile": "atlas"],
          reply: #"[{"name":"stocks","description":"d","category":null,"locked":true,"enabled":false,"usage":3,"provenance":"agent"}]"#) {
        try await #expect(try await $0.installedSkills(profile: "atlas")
            == [InstalledSkill(name: "stocks", description: "d", category: nil, locked: true, enabled: false, provenance: "agent")])
    },
    .init(label: "setLocked", method: "PUT", path: "/api/skills/lock",
          body: ["name": "stocks", "locked": true, "profile": "atlas"], reply: #"{"ok":true}"#) {
        try await $0.setLocked(name: "stocks", locked: true, profile: "atlas")
    },
    // 서버 경로(`path`)는 읽지 않는다. 본문만 돌려준다.
    .init(label: "content", method: "GET", path: "/api/skills/content", query: ["name": "stocks", "profile": "atlas"],
          reply: ##"{"name":"stocks","content":"# Stocks\n","path":"/example/skills/stocks/SKILL.md"}"##) {
        try await #expect(try await $0.content(name: "stocks", profile: "atlas") == "# Stocks\n")
    },
    .init(label: "updateContent", method: "PUT", path: "/api/skills/content",
          body: ["name": "stocks", "content": "# 새 글\n", "profile": "atlas"], reply: #"{"success":true}"#) {
        try await $0.updateContent(name: "stocks", content: "# 새 글\n", profile: "atlas")
    },
    .init(label: "createSkill", method: "POST", path: "/api/skills",
          body: ["name": "notes", "content": "# Notes\n", "category": "office", "profile": "atlas"], reply: #"{"success":true}"#) {
        try await $0.createSkill(name: "notes", content: "# Notes\n", category: "office", profile: "atlas")
    },
    .init(label: "createSkill(분류 없음)", method: "POST", path: "/api/skills",
          body: ["name": "notes", "content": "# Notes\n", "profile": "atlas"], reply: #"{"success":true}"#) {
        try await $0.createSkill(name: "notes", content: "# Notes\n", category: nil, profile: "atlas")
    },
    // 가린 값(`redacted_value`)이 있어도 자료형에 담을 자리가 없다.
    .init(label: "keys", method: "GET", path: "/api/env", query: ["profile": "atlas"],
          reply: #"{"A_KEY":{"is_set":true,"redacted_value":"tok_...1","category":"provider","url":null,"channel_managed":false,"provider":"example","provider_profiles":[]},"B_KEY":{"is_set":false,"redacted_value":null,"category":"skill","url":"https://example.com","channel_managed":true,"provider":"","provider_profiles":["p"]}}"#) {
        try await #expect(try await $0.keys(profile: "atlas") == [
            "A_KEY": HubKeyState(isSet: true, category: "provider", url: nil, ownedByProvider: true, channelManaged: false),
            "B_KEY": HubKeyState(isSet: false, category: "skill", url: "https://example.com", ownedByProvider: true, channelManaged: true),
        ])
    },
    .init(label: "messagingKeyNames", method: "GET", path: "/api/messaging/platforms", query: ["profile": "atlas"],
          reply: #"{"platforms":[{"id":"telegram","env_vars":[{"key":"TELEGRAM_BOT_TOKEN"},{"key":"TELEGRAM_HOME"}]},{"id":"slack","env_vars":[{"key":"SLACK_BOT_TOKEN"}]}]}"#) {
        try await #expect(try await $0.messagingKeyNames(profile: "atlas") == ["TELEGRAM_BOT_TOKEN", "TELEGRAM_HOME", "SLACK_BOT_TOKEN"])
    },
    .init(label: "saveKey", method: "PUT", path: "/api/env",
          body: ["key": "EXAMPLE_API_KEY", "value": "tok_example_new", "profile": "atlas"], reply: #"{"ok":true}"#) {
        try await $0.saveKey(name: "EXAMPLE_API_KEY", value: "tok_example_new", profile: "atlas")
    },
    .init(label: "requirements", method: "POST", path: mount + "/skills/requirements",
          body: ["agent": "atlas", "skill_md": "# Notes\n"],
          reply: #"{"keys":[{"name":"EXAMPLE_API_KEY","prompt":"p","help":null,"optional":true,"blocked":"referenced"}],"commands":["jq"]}"#) {
        try await #expect(try await $0.requirements(agent: "atlas", skillMD: "# Notes\n") == SkillRequirements(
            keys: [SkillKeyRequirement(name: "EXAMPLE_API_KEY", prompt: "p", help: nil, optional: true, blocked: .referenced)],
            commands: ["jq"]))
    },
    // 저장된 설명만 읽을 때는 보통 제한 시간, AI를 기다릴 때는 90초.
    .init(label: "explain(저장된 것만)", method: "POST", path: mount + "/skills/explain",
          body: ["identifier": "clawhub/notes", "name": "notes", "generate": false],
          reply: #"{"explanation":null,"origin":null,"reason":null}"#) {
        try await #expect(try await $0.explain(identifier: "clawhub/notes", name: "notes", generate: false) == SkillExplainReply())
    },
    .init(label: "explain(만들기)", method: "POST", path: mount + "/skills/explain",
          body: ["identifier": "clawhub/notes", "name": "notes", "generate": true], timeout: 90,
          reply: #"{"explanation":null,"origin":null,"reason":"unreachable"}"#) {
        try await #expect(try await $0.explain(identifier: "clawhub/notes", name: "notes", generate: true).reason == .unreachable)
    },
    .init(label: "agents", method: "GET", path: mount + "/agents", reply: #"{"items":[]}"#) {
        try await #expect(try await $0.agents().isEmpty)
    },
    .init(label: "setSkill", method: "PUT", path: mount + "/agents/atlas/skills/stocks", body: ["enabled": true],
          reply: #"{"name":"stocks","enabled":true}"#) {
        try await #expect(try await $0.setSkill(profile: "atlas", name: "stocks", enabled: true) == AgentSkill(name: "stocks", enabled: true))
    },
    .init(label: "setToolset", method: "PUT", path: mount + "/agents/atlas/toolsets/skills", body: ["enabled": true],
          reply: #"{"name":"skills","enabled":true,"configured":true,"description":""}"#) {
        try await #expect(try await $0.setToolset(profile: "atlas", name: "skills", enabled: true).enabled)
    },
]

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
}

@Suite("스킬 장터 요청(SkillHubClient, T1)")
struct SkillHubClientTests {
    @Test("요청마다 경로·메서드·쿼리·본문·제한 시간이 계약과 같고 로그인 쿠키가 붙는다")
    func everyRequestHasTheContractShape() async throws {
        for expected in skillHubExpectations {
            let transport = SkillHubFakeTransport(json: expected.reply)
            try await expected.call(skillHubClient(transport))
            let requests = transport.requests
            #expect(requests.count == 1, "\(expected.label): 요청은 한 번")
            guard let request = requests.first else { continue }
            #expect(request.httpMethod == expected.method, "\(expected.label): 메서드")
            #expect(request.url?.path == expected.path, "\(expected.label): 경로")
            #expect(request.queryPairs == expected.query, "\(expected.label): 쿼리")
            #expect(request.jsonBody == expected.body, "\(expected.label): 본문")
            #expect(request.timeoutInterval == expected.timeout, "\(expected.label): 제한 시간")
            #expect(request.value(forHTTPHeaderField: "Cookie") == "hermes_session_at=tok_example_1", "\(expected.label): 인증")
        }
    }

    @Test("agentConfig는 플러그인의 직원 설정 경로로 간다")
    func agentConfigGoesToPlugin() async throws {
        let transport = SkillHubFakeTransport(status: 404, json: #"{"error":{"code":"profile_not_found","message":"없는 직원"}}"#)
        await #expect { try await skillHubClient(transport).agentConfig(profile: "ghost") } throws: {
            if case HejoError.notFound(.profile, _) = $0 { return true }
            return false
        }
        #expect(transport.requests.first?.url?.path == mount + "/agents/ghost/config")
        #expect(transport.requests.first?.httpMethod == "GET")
    }

    @Test("검색어의 +와 한글, 작업 이름의 /는 서버가 그대로 읽게 인코딩된다")
    func specialCharactersAreEncoded() async throws {
        let search = SkillHubFakeTransport(json: #"{"results":[],"timed_out":[]}"#)
        _ = try await skillHubClient(search).search(query: "a+b c", source: "all", profile: "atlas")
        #expect(search.requests.first?.url?.query?.contains("q=a%2Bb%20c") == true)

        let status = SkillHubFakeTransport(json: #"{"name":"x","running":true,"lines":[]}"#)
        _ = try await skillHubClient(status).actionStatus(name: "a/b")
        #expect(status.requests.first?.url?.absoluteString.contains("/api/actions/a%2Fb/status") == true)
    }

    @Test("직원 이름이 비면 요청을 보내지 않는다(Hermes는 빈 profile을 기본 직원으로 읽는다)")
    func emptyProfileSendsNothing() async throws {
        let transport = SkillHubFakeTransport(json: "{}")
        let client = skillHubClient(transport)
        await #expect(throws: HejoError.self) { try await client.saveKey(name: "EXAMPLE_API_KEY", value: "tok_example_1", profile: "") }
        await #expect(throws: HejoError.self) { _ = try await client.install(identifier: "official/a/b", profile: "") }
        await #expect(throws: HejoError.self) { _ = try await client.installedSkills(profile: "") }
        await #expect(throws: HejoError.self) { try await client.createSkill(name: "n", content: "c", category: nil, profile: "") }
        #expect(transport.requests.isEmpty)
    }

    // MARK: 404 세 갈래

    @Test("공식 목록: 경로가 없는 404만 장터 없음이고 모르는 직원의 404는 그대로 던진다")
    func officialDistinguishesMissingMarketFromMissingProfile() async throws {
        for body in [#"{"detail":"Not Found"}"#, ""] {
            let missing = SkillHubFakeTransport(status: 404, json: body)
            await #expect(throws: SkillHubError.marketUnavailable) { _ = try await skillHubClient(missing).officialSkills(profile: "atlas") }
        }

        let ghost = SkillHubFakeTransport(status: 404, json: #"{"detail":"Profile 'ghost' does not exist."}"#)
        await #expect { _ = try await skillHubClient(ghost).officialSkills(profile: "ghost") } throws: {
            if case HejoError.http(status: 404, let m) = $0 { return m.message == "Profile 'ghost' does not exist." }
            return false
        }

        // 다른 실패는 장터 없음으로 바꾸지 않는다.
        let broken = SkillHubFakeTransport(status: 502, json: #"{"detail":"Official catalog failed: x"}"#)
        await #expect { _ = try await skillHubClient(broken).officialSkills(profile: "atlas") } throws: {
            if case HejoError.http(status: 502, _) = $0 { return true }
            return false
        }
        let refused = SkillHubFakeTransport { _ in throw URLError(.cannotConnectToHost) }
        await #expect(throws: HejoError.connectionFailed(.refused)) { _ = try await skillHubClient(refused).officialSkills(profile: "atlas") }
    }

    @Test("다른 장터 요청의 404는 장터 없음으로 바꾸지 않는다")
    func otherRoutesKeepTheir404() async throws {
        let transport = SkillHubFakeTransport(status: 404, json: #"{"detail":"Skill not found: official/a/b"}"#)
        await #expect { _ = try await skillHubClient(transport).preview(identifier: "official/a/b", profile: "atlas") } throws: {
            if case HejoError.http(status: 404, let m) = $0 { return m.message == "Skill not found: official/a/b" }
            return false
        }
    }

    @Test("본문 읽기: Hermes가 그 이름이 없다고 확인한 404만 nil이다")
    func contentIsNilOnlyForConfirmedAbsence() async throws {
        let absent = SkillHubFakeTransport(status: 404, json: #"{"detail":"Skill 'stocks' not found."}"#)
        #expect(try await skillHubClient(absent).content(name: "stocks", profile: "atlas") == nil)
    }

    @Test("본문 읽기: 없음으로 읽으면 덮어쓰게 되는 404와 실패는 모두 던진다", arguments: [
        (404, #"{"detail":"Skill 'stocks' has no SKILL.md."}"#),   // 폴더가 이미 있다
        (404, #"{"detail":"Profile 'atlas' does not exist."}"#),   // 직원 없음
        (404, #"{"detail":"Not Found"}"#),                         // 경로 없음
        (404, ""),                                                 // 본문 없는 404(중간 서버 등)
        (404, #"{"detail":"Skill 'other' not found."}"#),          // 다른 이름에 대한 답
        (404, #"{"detail":"skill 'stocks' not found."}"#),         // 글자가 다른 답
        (404, #"{"error":{"code":"not_found","message":"Skill 'stocks' not found."}}"#),  // Hermes의 모양이 아님
        (500, #"{"detail":"Skill 'stocks' not found."}"#),
        (401, #"{"detail":"Skill 'stocks' not found."}"#),
    ])
    func contentThrowsOnEveryOther404(status: Int, body: String) async throws {
        let transport = SkillHubFakeTransport(status: status, json: body)
        await #expect(throws: HejoError.self) { _ = try await skillHubClient(transport).content(name: "stocks", profile: "atlas") }
        #expect(transport.requests.count == 1)
    }

    @Test("본문 읽기: 연결 실패와 본문 없는 200도 없음이 아니다")
    func contentThrowsWhenUnconfirmed() async throws {
        let timedOut = SkillHubFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: HejoError.connectionFailed(.timeout)) { _ = try await skillHubClient(timedOut).content(name: "stocks", profile: "atlas") }
        let odd = SkillHubFakeTransport(json: #"{"name":"stocks"}"#)
        await #expect { _ = try await skillHubClient(odd).content(name: "stocks", profile: "atlas") } throws: {
            if case HejoError.decoding = $0 { return true }
            return false
        }
    }

    // MARK: 키

    /// 오류에 실린 글 전부(코드·글·details와 사람이 읽는 설명).
    private func everyText(of error: Error) -> String {
        var texts = [String(describing: error), String(reflecting: error), "\(error)"]
        if let message = (error as? HejoError)?.serverMessage {
            texts.append(message.code ?? "")
            texts.append(message.message ?? "")
            texts.append(JSONValue.object(message.details).compactText)
        }
        return texts.joined(separator: "\n")
    }

    @Test("키 저장 실패: 오류의 어느 글에도 입력값이 남지 않는다", arguments: [
        "tok_example_secret_1",
        "  tok_example_secret_2\n",
        "tok \"example\" \\ secret/3=#",
        "tok_예시_비밀_4 값",
        "TOK_Example+Secret&5",
    ])
    func saveKeyFailureHidesTheValue(value: String) async throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonEscaped = String(decoding: try JSONEncoder().encode(trimmed), as: UTF8.self).dropFirst().dropLast()
        let asciiEscaped = trimmed.unicodeScalars.map { $0.isASCII ? String($0) : String(format: "\\u%04x", $0.value) }.joined()
        var strict = CharacterSet.alphanumerics
        strict.insert(charactersIn: "-._~")
        let percent = try #require(trimmed.addingPercentEncoding(withAllowedCharacters: strict))
        let leaks = [
            value, trimmed, String(jsonEscaped), asciiEscaped, percent, percent.lowercased(),
            percent.replacingOccurrences(of: "%20", with: "+"),
            try #require(trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)),
        ]
        let hermesBodies: [JSONValue] = leaks.flatMap { leak -> [JSONValue] in
            [
                ["detail": .string("Failed to save: \(leak) is not valid"), "error": .string("bad \(leak)"), "reason": .string(leak)],
                ["error": ["code": .string("invalid_value \(leak)"), "message": .string("값 '\(leak)'"),
                           "details": ["field": .string(leak), "nested": ["list": .array([.string("x\(leak)y")]), .init(stringLiteral: leak): "k"]]]],
            ]
        }
        for status in [400, 401, 403, 409, 422, 500, 502] {
            for body in hermesBodies {
                let transport = SkillHubFakeTransport { _ in HTTPResponse(status: status, body: try JSONEncoder().encode(body)) }
                do {
                    try await skillHubClient(transport).saveKey(name: "EXAMPLE_API_KEY", value: value, profile: "atlas")
                    Issue.record("실패 응답인데 성공했다")
                } catch {
                    let text = everyText(of: error)
                    for leak in Set(leaks) {
                        #expect(!text.contains(leak), "HTTP \(status): 오류 글에 입력값이 남았다")
                        #expect(!text.lowercased().contains(leak.lowercased()), "HTTP \(status): 대소문자만 다른 모양이 남았다")
                    }
                    #expect(error is HejoError)
                }
            }
        }
    }

    @Test("키 저장 실패: 값만 가리고 분류와 나머지 글은 남긴다")
    func saveKeyFailureKeepsTheReason() async throws {
        let transport = SkillHubFakeTransport(status: 400, json: #"{"detail":"Refusing to store tok_example_secret_1: reserved name"}"#)
        await #expect(throws: HejoError.http(status: 400, ServerMessage(message: "Refusing to store [가림]: reserved name"))) {
            try await skillHubClient(transport).saveKey(name: "PATH", value: " tok_example_secret_1 ", profile: "atlas")
        }
        let auth = SkillHubFakeTransport(status: 401, json: #"{"error":"unauthenticated","detail":"session expired"}"#)
        await #expect(throws: HejoError.unauthorized(ServerMessage(code: "unauthenticated", message: "session expired"))) {
            try await skillHubClient(auth).saveKey(name: "EXAMPLE_API_KEY", value: "tok_example_secret_1", profile: "atlas")
        }
    }

    @Test("키 저장 실패: JSON이 아닌 오류 본문과 연결 실패에도 값이 남지 않는다")
    func saveKeyFailureWithoutJSON() async throws {
        let html = SkillHubFakeTransport { _ in HTTPResponse(status: 500, body: Data("<p>tok_example_secret_1</p>".utf8)) }
        await #expect(throws: HejoError.http(status: 500, ServerMessage())) {
            try await skillHubClient(html).saveKey(name: "EXAMPLE_API_KEY", value: "tok_example_secret_1", profile: "atlas")
        }
        let timedOut = SkillHubFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await skillHubClient(timedOut).saveKey(name: "EXAMPLE_API_KEY", value: "tok_example_secret_1", profile: "atlas")
        }
    }

    @Test("키 저장: 본문은 key·value·profile뿐이고 값은 받은 그대로 한 번만 간다")
    func saveKeySendsOnlyThreeFields() async throws {
        // 성공 응답이 무엇을 담든 읽지 않는다.
        let transport = SkillHubFakeTransport(json: #"{"ok":true,"value":"tok_example_echo"}"#)
        let value = String(repeating: "가a\"=#", count: 2000)
        try await skillHubClient(transport).saveKey(name: "EXAMPLE_API_KEY", value: value, profile: "atlas")
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.jsonBody == ["key": "EXAMPLE_API_KEY", "value": .string(value), "profile": "atlas"])
        #expect(request.url?.query == nil, "값이나 직원이 주소에 실리지 않는다")
    }

    @Test("코드에 키를 지우거나 다시 읽는 경로가 없다(DELETE /api/env, /api/env/reveal)")
    func sourceHasNoDeleteOrReveal() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() }
        let source = try String(
            contentsOf: url.appendingPathComponent("Sources/HejoCore/Network/SkillHubClient.swift"), encoding: .utf8)
        #expect(!source.contains("reveal"))
        #expect(!source.contains("\"DELETE\""))
        #expect(!source.contains("redacted_value"))
        #expect(!source.contains("/api/skills/toggle"), "켜기·끄기는 플러그인 경로만 쓴다")
        #expect(source.components(separatedBy: "\"/api/env\"").count == 3, "/api/env는 읽기와 새 키 저장 두 곳뿐")
    }

    // MARK: 해석 실패

    @Test("키 목록: 소유를 가르는 항목이 하나라도 빠지면 해석 실패다", arguments: [
        "is_set", "category", "channel_managed", "provider", "provider_profiles",
    ])
    func keysFailWhenAnOwnershipFieldIsMissing(missing: String) async throws {
        var row: [String: JSONValue] = [
            "is_set": false, "category": "skill", "channel_managed": false, "provider": "", "provider_profiles": .array([]),
        ]
        row.removeValue(forKey: missing)
        let body = try JSONEncoder().encode(JSONValue.object(["EXAMPLE_API_KEY": .object(row)]))
        let transport = SkillHubFakeTransport { _ in HTTPResponse(status: 200, body: body) }
        await #expect { _ = try await skillHubClient(transport).keys(profile: "atlas") } throws: {
            if case HejoError.decoding = $0 { return true }
            return false
        }
    }

    @Test("모양이 다른 응답은 빈 값으로 바꾸지 않고 해석 실패로 던진다")
    func malformedRepliesThrowDecoding() async throws {
        let calls: [(String, @Sendable (SkillHubClient) async throws -> Void)] = [
            (#"{"platforms":[{"id":"telegram"}]}"#, { _ = try await $0.messagingKeyNames(profile: "atlas") }),
            (#"{"signature":"x"}"#, { _ = try await $0.messagingKeyNames(profile: "atlas") }),
            (#"{"sources":[]}"#, { _ = try await $0.sources(profile: "atlas") }),
            (#"{"results":[]}"#, { _ = try await $0.officialSkills(profile: "atlas") }),
            (#"{"ok":true,"name":"skills-update"}"#, { _ = try await $0.install(identifier: "official/a/b", profile: "atlas") }),
            (#"{"skills":[]}"#, { _ = try await $0.installedSkills(profile: "atlas") }),
            (#"{"name":"x","verdict":"safe"}"#, { _ = try await $0.scan(identifier: "official/a/b", profile: "atlas") }),
            ("<html>", { _ = try await $0.keys(profile: "atlas") }),
        ]
        for (reply, call) in calls {
            let transport = SkillHubFakeTransport(json: reply)
            await #expect("\(reply)") { try await call(skillHubClient(transport)) } throws: {
                if case HejoError.decoding = $0 { return true }
                return false
            }
        }
    }

    @Test("제한 시간을 넘기면 연결 실패(시간 초과)로, 취소는 취소로 올린다")
    func transportFailuresAreClassified() async throws {
        let timedOut = SkillHubFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: HejoError.connectionFailed(.timeout)) { _ = try await skillHubClient(timedOut).scan(identifier: "official/a/b", profile: "atlas") }
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            _ = try await skillHubClient(timedOut).explain(identifier: "official/a/b", name: "b", generate: true)
        }
        let cancelled = SkillHubFakeTransport { _ in throw URLError(.cancelled) }
        await #expect(throws: CancellationError.self) { _ = try await skillHubClient(cancelled).search(query: "a", source: "all", profile: "atlas") }
    }
}
