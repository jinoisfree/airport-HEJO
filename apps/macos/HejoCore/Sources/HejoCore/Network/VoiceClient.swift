import Foundation

// 헤드 음성대화의 요청(계약 1.1·6절). 통화 세션은 `VoiceSessionGate`로만 연다.

extension PluginClient {
    /// 헤드 음성대화 설정(`GET /head/voice`). 헤드가 없으면 `.conflict(.other, _)`(코드 `head_not_assigned`).
    public func headVoice() async throws -> HeadVoice {
        try await core.getJSON(HeadVoice.self, path: "/head/voice")
    }

    /// 음성대화 켜기와 설정 고치기(`PUT /head/voice`). 빈 `change`도 켜기다. **사용자가 영향 안내를 보고 누른 때만 부른다.**
    public func setHeadVoice(_ change: HeadVoiceChange = HeadVoiceChange()) async throws -> HeadVoice {
        try await core.sendJSON(HeadVoice.self, method: "PUT", path: "/head/voice", body: change)
    }

    /// 음성대화 끄기(`DELETE /head/voice`): HEJO가 쓴 값만 켜기 전 값으로 되돌린다. 실패하면 다시 불러도 된다.
    public func resetHeadVoice() async throws -> HeadVoiceReset {
        try await core.sendJSON(HeadVoiceReset.self, method: "DELETE", path: "/head/voice")
    }
}

extension HermesClient {
    /// Hermes가 세션을 여는 데 쓰는 최대 시간(40초)보다 길게 기다린다. 짧으면 열린 세션이 답 없이 남는다.
    static let voiceSessionTimeout: TimeInterval = 45

    /// 그 프로필의 음성 상태. `profile`이 빠지면 Hermes가 시작 프로필을 읽으므로 빈 값은 보내기 전에 거절한다.
    func voiceLiveStatus(profile: String) async throws -> VoiceLiveStatus {
        try await core.getJSON(
            VoiceLiveStatus.self, path: "/api/audio/voice-live/status", query: [("profile", try Self.required(profile))])
    }

    /// 통화 연결 정보를 교환한다. 답은 판정 전이라 `VoiceSessionGate`만 쓴다.
    func openVoiceLiveSession(profile: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionReply {
        struct Body: Encodable {
            struct Item: Encodable {
                struct Content: Encodable { let type: String; let text: String }
                let type = "message"
                let role: String
                let content: [Content]
            }
            let engine = "gpt-live"
            let sdp: String
            let history: [Item]
        }
        let body = Body(sdp: sdp, history: history.map {
            .init(role: $0.role.rawValue, content: [.init(type: $0.role == .assistant ? "output_text" : "input_text", text: $0.text)])
        })
        let response = try await core.execute(
            method: "POST", path: "/api/audio/voice-live/session", query: [("profile", try Self.required(profile))],
            body: try HTTPCore.encodeBody(body), timeout: Self.voiceSessionTimeout)
        return try core.decode(VoiceSessionReply.self, from: response)
    }

    private static func required(_ profile: String) throws -> String {
        guard !profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HejoError.unexpected("음성대화 요청에 헤드 프로필이 없다")
        }
        return profile
    }
}

/// 세션 답에서 관문이 보는 값.
struct VoiceSessionReply: Decodable, Equatable {
    struct Transport: Decodable, Equatable { let sdp: String }

    let transport: Transport?
    let `protocol`: String?
    /// 다른 계정으로 넘어갔거나(`auth_fallback`) Nous 크레딧으로 열린(`release_id`) 표시가 있는가. 모양은 보지 않는다.
    let movedAccount: Bool

    enum CodingKeys: String, CodingKey {
        case transport
        case `protocol`
        case authFallback = "auth_fallback"
        case releaseID = "release_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transport = try? c.decodeIfPresent(Transport.self, forKey: .transport)
        self.protocol = try? c.decodeIfPresent(String.self, forKey: .protocol)
        func present(_ key: CodingKeys) throws -> Bool { c.contains(key) ? try !c.decodeNil(forKey: key) : false }
        movedAccount = try present(.authFallback) || present(.releaseID)
    }
}

/// 통화를 열지 못한 이유. 화면 문구는 앱이 정하고 Hermes 원문(API 키 권유 등)은 담지 않는다.
public enum VoiceSessionBlock: Error, Sendable, Equatable {
    /// 헤드가 지정되지 않았다.
    case headMissing
    /// 헤드가 통화를 시작할 때와 다르다.
    case headChanged
    /// 아직 켜지 않았다(`ready`가 거짓).
    case notEnabled
    /// Hermes가 낮거나(v1.0.4 미만) 음성 기능이 없다.
    case unsupported
    /// ChatGPT 로그인이 없거나 만료됐다.
    case signIn
    /// ChatGPT 계정 경로라고 확인되지 않아 막았다.
    case costProtection
    /// ChatGPT 음성 한도를 다 썼다. 자동으로 다시 시도하지 않는다.
    case quota
    /// HEJO 서버·Hermes에 닿지 못했거나 그 밖의 실패.
    case failed
}

/// 요금 관문(계약 6절 "요금 관문"). 세 가지를 모두 확인한 답만 돌려준다. 값이 없거나 모르는 모양이면 막는다.
public struct VoiceSessionGate: Sendable {
    /// 세션 답의 `protocol`은 ChatGPT 계정 경로에서만 이 값이다.
    static let chatGPTProtocol = "frameless_bidi"
    static let minimumHermes = [1, 0, 4]

    let plugin: PluginClient
    let hermes: HermesClient

    public init(plugin: PluginClient, hermes: HermesClient) {
        self.plugin = plugin
        self.hermes = hermes
    }

    /// 통화를 시작할 수 있는지 확인하고 지금 설정을 돌려준다. 세션은 열지 않는다.
    @discardableResult
    public func check(head: String) async throws -> HeadVoice {
        try await Self.classified {
            let voice: HeadVoice
            do {
                voice = try await plugin.headVoice()
            } catch let error as HejoError where error.isUnsupportedByServer {
                throw VoiceSessionBlock.unsupported  // 플러그인이 앱보다 낮다
            }
            guard voice.profile == head, !head.isEmpty else { throw VoiceSessionBlock.headChanged }
            guard Self.supports(try await hermes.status().version) else { throw VoiceSessionBlock.unsupported }
            guard voice.ready else { throw VoiceSessionBlock.notEnabled }
            guard let engine = try await hermes.voiceLiveStatus(profile: head).gptLive else { throw VoiceSessionBlock.unsupported }
            guard engine.auth == "subscription" else { throw VoiceSessionBlock.costProtection }
            guard engine.available == true else { throw VoiceSessionBlock.signIn }
            return voice
        }
    }

    /// 세 관문을 차례로 지나 통화를 연다(다시 연결할 때도 매번 처음부터).
    public func open(head: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionAnswer {
        try await check(head: head)
        return try await Self.classified {
            let reply = try await hermes.openVoiceLiveSession(profile: head, sdp: sdp, history: history)
            guard reply.protocol == Self.chatGPTProtocol, !reply.movedAccount else { throw VoiceSessionBlock.costProtection }
            guard let answer = reply.transport?.sdp, !answer.isEmpty else { throw VoiceSessionBlock.failed }
            return VoiceSessionAnswer(sdp: answer, protocol: Self.chatGPTProtocol)
        }
    }

    /// `v`가 앞에 붙거나 뒤에 꼬리표가 붙은 버전도 읽는다. 읽지 못하면 지원하지 않는 것으로 본다.
    static func supports(_ version: String) -> Bool {
        let core = version.drop { $0 == "v" || $0 == "V" }.prefix { $0.isNumber || $0 == "." }
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3 else { return false }
        return !parts.prefix(3).lexicographicallyPrecedes(minimumHermes)
    }

    private static func classified<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let block as VoiceSessionBlock {
            throw block
        } catch let error as HejoError {
            throw block(for: error)
        }
    }

    static func block(for error: HejoError) -> VoiceSessionBlock {
        if error.serverMessage?.code == "head_not_assigned" { return .headMissing }
        if error.isUnsupportedByServer { return .unsupported }
        guard case .http(let status, let message) = error else { return .failed }
        if status == 503 { return .signIn }
        guard status == 502, let text = message.message else { return .failed }
        if text.contains("(429:") { return .quota }
        // ChatGPT가 로그인을 거절했다(만료·권한 없음).
        return text.contains("(401:") || text.contains("(403:") ? .signIn : .failed
    }
}
