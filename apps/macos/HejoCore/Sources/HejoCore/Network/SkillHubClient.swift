import Foundation

/// 스킬 장터 요청(`SkillHubService`)의 실제 구현. Hermes 표준 경로는 `HermesClient`의 연결을, 직원 설정·준비물·쉬운 설명은 `PluginClient`를 쓴다.
/// 모든 Hermes 요청에 고른 직원을 넣는다(읽기는 `?profile=`, 쓰기는 본문의 `profile`). 빠지면 Hermes가 기본 직원에게 쓴다.
public struct SkillHubClient: SkillHubService {
    /// 검색·미리보기·업데이트 확인·출처 목록처럼 Hermes가 바깥 네트워크를 기다리는 요청의 제한 시간(초).
    static let networkTimeout: TimeInterval = 40
    /// 보안 검사와 쉬운 설명 생성(AI)의 제한 시간(초).
    static let slowTimeout: TimeInterval = 90
    /// 검색어 풀이가 AI를 기다릴 때의 제한 시간(초).
    static let termsTimeout: TimeInterval = 40
    /// 작업 상태에서 읽는 로그 줄 수.
    static let statusLines = 50
    /// 다른 출처 검색에서 받는 최대 결과 수(Hermes 상한).
    static let searchLimit = 50
    /// 오류 글에서 입력값을 가린 자리에 넣는 말.
    static let mask = "[가림]"

    let core: HTTPCore
    let plugin: PluginClient

    public init(hermes: HermesClient, plugin: PluginClient) {
        core = hermes.core
        self.plugin = plugin
    }

    // MARK: 장터

    public func officialSkills(profile: String) async throws -> [HubSkill] {
        struct Reply: Decodable { let skills: [HubSkill] }
        do {
            return try await get(Reply.self, "/api/skills/hub/official", [], profile: profile).skills
        } catch let error as HejoError {
            // 경로가 없는 404만 "장터 없음"이다. 모르는 직원의 404는 장터가 있다는 뜻이므로 그대로 올린다.
            if case .http(status: 404, let message) = error, message.code == nil, !Self.isMissingProfile(message.message) {
                throw SkillHubError.marketUnavailable
            }
            throw error
        }
    }

    public func sources(profile: String) async throws -> HubSourcesState {
        try await get(HubSourcesState.self, "/api/skills/hub/sources", [], profile: profile, timeout: Self.networkTimeout)
    }

    public func search(query: String, source: String, profile: String) async throws -> HubSearchResult {
        try await get(
            HubSearchResult.self, "/api/skills/hub/search",
            [("q", query), ("source", source), ("limit", String(Self.searchLimit))],
            profile: profile, timeout: Self.networkTimeout)
    }

    public func preview(identifier: String, profile: String) async throws -> HubPreview {
        try await get(
            HubPreview.self, "/api/skills/hub/preview", [("identifier", identifier)],
            profile: profile, timeout: Self.networkTimeout)
    }

    public func scan(identifier: String, profile: String) async throws -> HubScan {
        try await get(
            HubScan.self, "/api/skills/hub/scan", [("identifier", identifier)],
            profile: profile, timeout: Self.slowTimeout)
    }

    public func install(identifier: String, profile: String) async throws -> HubAction {
        struct Body: Encodable { let identifier: String; let profile: String }
        return try await write(
            HubAction.self, "POST", "/api/skills/hub/install",
            Body(identifier: identifier, profile: try Self.chosen(profile)))
    }

    public func uninstall(name: String, profile: String) async throws -> HubAction {
        struct Body: Encodable { let name: String; let profile: String }
        return try await write(
            HubAction.self, "POST", "/api/skills/hub/uninstall", Body(name: name, profile: try Self.chosen(profile)))
    }

    public func updateAll(profile: String) async throws -> HubAction {
        struct Body: Encodable { let profile: String }
        return try await write(HubAction.self, "POST", "/api/skills/hub/update", Body(profile: try Self.chosen(profile)))
    }

    public func updates(profile: String) async throws -> [HubUpdate] {
        struct Reply: Decodable { let updates: [HubUpdate] }
        return try await get(Reply.self, "/api/skills/hub/updates", [], profile: profile, timeout: Self.networkTimeout).updates
    }

    /// 작업 로그는 직원별이 아니라 작업 이름별이다. 그래서 `profile`을 붙이지 않는다.
    public func actionStatus(name: String) async throws -> HubActionStatus {
        let response = try await send(
            core, "GET", "/api/actions/\(pathSegment(name))/status", query: [("lines", String(Self.statusLines))])
        return try core.decode(HubActionStatus.self, from: response)
    }

    // MARK: 직원의 스킬

    public func installedSkills(profile: String) async throws -> [InstalledSkill] {
        try await get([InstalledSkill].self, "/api/skills", [], profile: profile)
    }

    public func setLocked(name: String, locked: Bool, profile: String) async throws {
        struct Body: Encodable { let name: String; let locked: Bool; let profile: String }
        _ = try await send(
            core, "PUT", "/api/skills/lock",
            body: try HTTPCore.encodeBody(Body(name: name, locked: locked, profile: try Self.chosen(profile))))
    }

    public func content(name: String, profile: String) async throws -> String? {
        struct Reply: Decodable { let content: String }
        do {
            return try await get(Reply.self, "/api/skills/content", [("name", name)], profile: profile).content
        } catch HejoError.http(status: 404, let message)
            where message.code == nil && message.message == "Skill '\(name)' not found." {
            // Hermes가 그 이름의 스킬이 없다고 확인한 답만 "없음"이다. 직원 없음·경로 없음·"has no SKILL.md"(폴더는 있음)를
            // 없음으로 읽으면 설치가 같은 이름의 스킬을 덮어쓴다(핸드오프 4.1절). 그것들은 위 조건에 걸리지 않아 그대로 던져진다.
            return nil
        }
    }

    public func updateContent(name: String, content: String, profile: String) async throws {
        struct Body: Encodable { let name: String; let content: String; let profile: String }
        _ = try await send(
            core, "PUT", "/api/skills/content",
            body: try HTTPCore.encodeBody(Body(name: name, content: content, profile: try Self.chosen(profile))))
    }

    public func createSkill(name: String, content: String, category: String?, profile: String) async throws {
        struct Body: Encodable { let name: String; let content: String; let category: String?; let profile: String }
        _ = try await send(
            core, "POST", "/api/skills",
            body: try HTTPCore.encodeBody(
                Body(name: name, content: content, category: category, profile: try Self.chosen(profile))))
    }

    // MARK: 키

    public func keys(profile: String) async throws -> [String: HubKeyState] {
        try await get([String: HubKeyState].self, "/api/env", [], profile: profile)
    }

    public func messagingKeyNames(profile: String) async throws -> Set<String> {
        // 항목이 빠진 응답을 "메신저 키 없음"으로 짐작하지 않는다(핸드오프 4.2절: 확인하지 못하면 막는다).
        struct Reply: Decodable {
            struct Platform: Decodable {
                struct Variable: Decodable { let key: String }
                let variables: [Variable]
                enum CodingKeys: String, CodingKey { case variables = "env_vars" }
            }
            let platforms: [Platform]
        }
        let reply = try await get(Reply.self, "/api/messaging/platforms", [], profile: profile)
        return Set(reply.platforms.flatMap { $0.variables.map(\.key) })
    }

    public func saveKey(name: String, value: String, profile: String) async throws {
        struct Body: Encodable { let key: String; let value: String; let profile: String }
        let request = try core.makeRequest(
            method: "PUT", path: "/api/env",
            body: try HTTPCore.encodeBody(Body(key: name, value: value, profile: try Self.chosen(profile))))
        let response: HTTPResponse
        do {
            response = try await core.transport.send(request)
        } catch {
            throw HejoError.fromTransport(error)
        }
        guard (200..<300).contains(response.status) else {
            // Hermes의 오류 글이 보낸 값을 되돌려 줄 수 있다. 분류하기 전에 응답의 모든 글에서 값을 가린다.
            throw HejoError.classify(status: response.status, body: Self.redacting(value, in: response.body))
        }
    }

    // MARK: 플러그인

    public func requirements(agent: String, skillMD: String) async throws -> SkillRequirements {
        struct Body: Encodable {
            let agent: String
            let skillMD: String
            enum CodingKeys: String, CodingKey { case agent, skillMD = "skill_md" }
        }
        let response = try await send(
            plugin.core, "POST", "/skills/requirements",
            body: try HTTPCore.encodeBody(Body(agent: agent, skillMD: skillMD)))
        return try plugin.core.decode(SkillRequirements.self, from: response)
    }

    /// 본문을 보내는 칸이 없다. AI가 읽는 글은 플러그인이 직접 받은 공개 원문뿐이다(핸드오프 4.3절).
    public func explain(identifier: String, name: String, generate: Bool) async throws -> SkillExplainReply {
        struct Body: Encodable { let identifier: String; let name: String; let generate: Bool }
        let response = try await send(
            plugin.core, "POST", "/skills/explain",
            body: try HTTPCore.encodeBody(Body(identifier: identifier, name: name, generate: generate)),
            timeout: generate ? Self.slowTimeout : HTTPCore.requestTimeout)
        return try plugin.core.decode(SkillExplainReply.self, from: response)
    }

    public func catalog(groups: [[String]], source: String?, cursor: String?, limit: Int) async throws -> SkillCatalogPage {
        struct Body: Encodable {
            let groups: [[String]]
            let source: String?
            let cursor: String?
            let limit: Int
            enum CodingKeys: String, CodingKey { case groups, source, cursor, limit }

            // 네 필드가 모두 필수다. 합성 구현은 nil인 필드를 빼므로 `null`로 직접 적는다.
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(groups, forKey: .groups)
                try c.encode(source, forKey: .source)
                try c.encode(cursor, forKey: .cursor)
                try c.encode(limit, forKey: .limit)
            }
        }
        return try await catalogReply(
            SkillCatalogPage.self, "/skills/catalog",
            Body(groups: groups, source: source, cursor: cursor, limit: limit), timeout: HTTPCore.requestTimeout)
    }

    public func terms(query: String, generate: Bool) async throws -> SkillTerms {
        struct Body: Encodable { let query: String; let generate: Bool }
        return try await catalogReply(
            SkillTerms.self, "/skills/terms", Body(query: query, generate: generate),
            timeout: generate ? Self.termsTimeout : HTTPCore.requestTimeout)
    }

    /// 전체 목록·검색어 풀이 공통. 경로가 없는 404·405만 "예전 플러그인"이고, 플러그인 꺼짐과 코드가 있는 404·405는 그대로 올린다.
    /// Hermes 웹앱은 모든 주소를 받는 GET 경로가 있어, 없는 경로로 보낸 POST에 404가 아니라 405로 답한다.
    private func catalogReply<T: Decodable, B: Encodable>(
        _ type: T.Type, _ path: String, _ body: B, timeout: TimeInterval
    ) async throws -> T {
        let response: HTTPResponse
        do {
            response = try await send(plugin.core, "POST", path, body: try HTTPCore.encodeBody(body), timeout: timeout)
        } catch HejoError.http(let status, let message)
            where message.code == nil && (status == 405 || (status == 404 && Self.isMissingRoute(message.message))) {
            throw SkillHubError.catalogUnavailable
        }
        return try plugin.core.decode(type, from: response)
    }

    public func agents() async throws -> [AgentSummary] { try await plugin.agents() }

    public func agentConfig(profile: String) async throws -> AgentConfig { try await plugin.agentConfig(profile: profile) }

    public func setSkill(profile: String, name: String, enabled: Bool) async throws -> AgentSkill {
        try await plugin.setSkill(profile: profile, name: name, enabled: enabled)
    }

    public func setToolset(profile: String, name: String, enabled: Bool) async throws -> AgentToolset {
        try await plugin.setToolset(profile: profile, name: name, enabled: enabled)
    }

    // MARK: 전송

    /// 요청별 제한 시간으로 보내고 2xx가 아니면 계약대로 분류한 `HejoError`를 던진다.
    private func send(
        _ core: HTTPCore, _ method: String, _ path: String, query: HTTPCore.Query = [], body: Data? = nil,
        timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> HTTPResponse {
        let request = try core.makeRequest(method: method, path: path, query: query, body: body, timeout: timeout)
        let response: HTTPResponse
        do {
            response = try await core.transport.send(request)
        } catch {
            throw HejoError.fromTransport(error)
        }
        guard (200..<300).contains(response.status) else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        return response
    }

    private func get<T: Decodable>(
        _ type: T.Type, _ path: String, _ query: HTTPCore.Query, profile: String,
        timeout: TimeInterval = HTTPCore.requestTimeout
    ) async throws -> T {
        let response = try await send(
            core, "GET", path, query: query + [("profile", try Self.chosen(profile))], timeout: timeout)
        return try core.decode(type, from: response)
    }

    private func write<T: Decodable, B: Encodable>(_ type: T.Type, _ method: String, _ path: String, _ body: B) async throws -> T {
        try core.decode(type, from: try await send(core, method, path, body: try HTTPCore.encodeBody(body)))
    }

    /// 빈 직원 이름으로는 보내지 않는다. Hermes는 `profile`이 비면 기본 직원을 대상으로 삼는다.
    private static func chosen(_ profile: String) throws -> String {
        guard !profile.isEmpty else { throw HejoError.unexpected("직원을 고르지 않았다") }
        return profile
    }

    /// Hermes가 모르는 직원에게 주는 404 글(`Profile '<이름>' does not exist.`).
    static func isMissingProfile(_ message: String?) -> Bool {
        guard let message else { return false }
        return message.hasPrefix("Profile '") && message.hasSuffix("' does not exist.")
    }

    /// 경로가 없을 때의 404 글: FastAPI 기본값과 Hermes 웹앱이 모르는 `/api/` 경로에 주는 글.
    static func isMissingRoute(_ message: String?) -> Bool {
        guard let message else { return false }
        return message == "Not Found" || message.hasPrefix("No such API endpoint: ")
    }

    // MARK: 값 가리기

    /// 오류 응답 본문(JSON)의 모든 글과 항목 이름에서 `secret`을 가린다. JSON이 아니면 빈 본문으로 바꾼다(글을 하나도 쓰지 않는다).
    static func redacting(_ secret: String, in body: Data) -> Data {
        guard !body.isEmpty, let json = try? JSONDecoder().decode(JSONValue.self, from: body) else { return Data() }
        let forms = secretForms(secret)
        return (try? JSONEncoder().encode(redacted(json, forms))) ?? Data()
    }

    private static func redacted(_ value: JSONValue, _ forms: [String]) -> JSONValue {
        switch value {
        case .string(let text): return .string(redacted(text, forms))
        case .array(let list): return .array(list.map { redacted($0, forms) })
        case .object(let object):
            var out: [String: JSONValue] = [:]
            for (key, item) in object { out[redacted(key, forms)] = redacted(item, forms) }
            return .object(out)
        default: return value
        }
    }

    static func redacted(_ text: String, _ forms: [String]) -> String {
        var out = text
        for form in forms { out = out.replacingOccurrences(of: form, with: mask, options: [.caseInsensitive, .literal]) }
        return out
    }

    /// 서버 글에 값이 나타날 수 있는 모양들(긴 것부터): 그대로, 앞뒤를 뗀 것, 그리고 각각의 JSON·퍼센트 인코딩.
    static func secretForms(_ secret: String) -> [String] {
        var forms = Set<String>()
        for plain in [secret, secret.trimmingCharacters(in: .whitespacesAndNewlines)] where !plain.isEmpty {
            forms.insert(plain)
            for escaped in jsonForms(plain) { forms.insert(escaped) }
            for encoded in percentForms(plain) { forms.insert(encoded) }
        }
        forms.remove("")
        return forms.sorted { ($0.count, $0) > ($1.count, $1) }
    }

    /// JSON 문자열로 적었을 때의 속 글자(따옴표 제외). 비 ASCII를 그대로 둔 것과 `\uXXXX`로 바꾼 것, `/`를 `\/`로 쓴 것.
    private static func jsonForms(_ plain: String) -> [String] {
        func escape(asciiOnly: Bool, slash: Bool) -> String {
            var out = ""
            for unit in plain.utf16 {
                switch unit {
                case 0x22: out += "\\\""
                case 0x5C: out += "\\\\"
                case 0x2F: out += slash ? "\\/" : "/"
                case 0x08: out += "\\b"
                case 0x0C: out += "\\f"
                case 0x0A: out += "\\n"
                case 0x0D: out += "\\r"
                case 0x09: out += "\\t"
                case 0..<0x20: out += String(format: "\\u%04x", unit)
                case 0x7F...: out += asciiOnly ? String(format: "\\u%04x", unit) : String(utf16CodeUnits: [unit], count: 1)
                default: out += String(UnicodeScalar(UInt8(unit)))
                }
            }
            return out
        }
        // 짝이 맞지 않는 대리 문자를 낱개로 붙이면 글이 깨질 수 있어, 그대로 두는 쪽은 스칼라 단위로 다시 만든다.
        func escapeKeepingUnicode(slash: Bool) -> String {
            var out = ""
            for scalar in plain.unicodeScalars {
                switch scalar.value {
                case 0x22: out += "\\\""
                case 0x5C: out += "\\\\"
                case 0x2F: out += slash ? "\\/" : "/"
                case 0x08: out += "\\b"
                case 0x0C: out += "\\f"
                case 0x0A: out += "\\n"
                case 0x0D: out += "\\r"
                case 0x09: out += "\\t"
                case 0..<0x20: out += String(format: "\\u%04x", scalar.value)
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out
        }
        return [
            escapeKeepingUnicode(slash: false), escapeKeepingUnicode(slash: true),
            escape(asciiOnly: true, slash: false), escape(asciiOnly: true, slash: true),
        ]
    }

    /// 주소나 폼에 적었을 때의 모양. 안전 글자 집합이 구현마다 달라 좁은 것과 넓은 것을 모두 만든다.
    private static func percentForms(_ plain: String) -> [String] {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var withSlash = unreserved
        withSlash.insert(charactersIn: "/")
        var forms: [String] = []
        for allowed in [unreserved, withSlash, .urlQueryAllowed, .urlPathAllowed] {
            guard let encoded = plain.addingPercentEncoding(withAllowedCharacters: allowed) else { continue }
            forms.append(encoded)
            forms.append(encoded.replacingOccurrences(of: "%20", with: "+"))
        }
        return forms
    }
}
