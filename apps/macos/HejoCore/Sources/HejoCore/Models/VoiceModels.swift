import Foundation

// 헤드 음성대화(계약 5절 "음성 표시 `voice`"·"HeadVoice", 6절 "헤드 음성대화"). 소리와 계정 정보는 어떤 타입에도 담지 않는다.

/// 음성 전달의 답 방식. 모르는 값은 `fast`로 읽는다(계약 5절).
public enum VoiceRoute: String, Sendable, Equatable, Codable {
    /// 가벼운 음성 모델.
    case fast
    /// 사용자가 요청한 고급 답(헤드의 원래 모델).
    case deep

    public init(from decoder: Decoder) throws {
        self = VoiceRoute(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .fast
    }
}

/// `Message.voice`: 음성으로 보낸 글과 그 답의 표시. 통화 맥락은 서버가 내보내지 않는다.
public struct MessageVoice: Sendable, Equatable, Codable {
    public var route: VoiceRoute

    public init(route: VoiceRoute) { self.route = route }
}

/// 메시지 전송에 싣는 `voice`. `context`는 글로 남지 않은 최근 통화 내용이고 뒤쪽 `contextMaxCharacters`자만 보낸다.
public struct VoiceSend: Sendable, Equatable, Encodable {
    /// 계약 3절 `VOICE_CONTEXT_MAX_CHARS`(서버는 코드 포인트로 센다).
    public static let contextMaxCharacters = 6000

    public let route: VoiceRoute
    public let context: String?

    public init(route: VoiceRoute, context: String? = nil) {
        self.route = route
        let trimmed = context?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.context = trimmed.isEmpty ? nil : String(String.UnicodeScalarView(trimmed.unicodeScalars.suffix(Self.contextMaxCharacters)))
    }
}

/// `GET·PUT /head/voice`의 응답.
public struct HeadVoice: Sendable, Equatable, Codable {
    /// 계약 3절 `HEAD_VOICE_INSTRUCTIONS_MAX_CHARS`(서버는 코드 포인트로 센다).
    public static let instructionsMaxCharacters = 500

    /// 지금의 헤드.
    public var profile: String
    /// 음성 계정 방식이 ChatGPT 계정(`subscription`)인가. 거짓이면 통화를 열지 않는다.
    public var ready: Bool
    /// 지금 계정 방식 `auto`·`subscription`·`api_key`·`nous`.
    public var auth: String
    /// 빠른 답의 모델. 정하지 않았으면 `nil`(헤드의 원래 모델이 답한다).
    public var model: ModelRef?
    /// 목소리. 기본이면 빈 문자열.
    public var voice: String
    /// 고를 수 있는 목소리.
    public var voices: [String]
    /// 말투.
    public var instructions: String
    /// 되돌릴 이전 값이 남아 있는가.
    public var restorable: Bool

    public init(
        profile: String, ready: Bool, auth: String, model: ModelRef? = nil, voice: String = "",
        voices: [String] = [], instructions: String = "", restorable: Bool = false
    ) {
        self.profile = profile
        self.ready = ready
        self.auth = auth
        self.model = model
        self.voice = voice
        self.voices = voices
        self.instructions = instructions
        self.restorable = restorable
    }

    enum CodingKeys: String, CodingKey { case profile, ready, auth, model, voice, voices, instructions, restorable }

    /// `model`은 정하지 않았어도 `null`로 낸다(계약 5절).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(profile, forKey: .profile)
        try c.encode(ready, forKey: .ready)
        try c.encode(auth, forKey: .auth)
        try c.encode(model, forKey: .model)
        try c.encode(voice, forKey: .voice)
        try c.encode(voices, forKey: .voices)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(restorable, forKey: .restorable)
    }
}

/// `PUT /head/voice`의 본문. 바꾸지 않을 값은 키를 뺀다. 빈 본문도 '음성대화 켜기'다.
public struct HeadVoiceChange: Sendable, Equatable, Encodable {
    public enum Model: Sendable, Equatable {
        case set(ModelRef)
        /// 모델 지정을 비운다(`null`).
        case clear
    }

    public var model: Model?
    public var voice: String?
    public var instructions: String?

    public init(model: Model? = nil, voice: String? = nil, instructions: String? = nil) {
        self.model = model
        self.voice = voice
        self.instructions = instructions
    }

    enum CodingKeys: String, CodingKey { case model, voice, instructions }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch model {
        case .set(let ref): try c.encode(ref, forKey: .model)
        case .clear: try c.encodeNil(forKey: .model)
        case nil: break
        }
        try c.encodeIfPresent(voice, forKey: .voice)
        try c.encodeIfPresent(instructions, forKey: .instructions)
    }
}

/// `DELETE /head/voice`의 응답. 헤드가 없으면 `voice`가 `nil`.
public struct HeadVoiceReset: Sendable, Equatable, Codable {
    public var voice: HeadVoice?

    public init(voice: HeadVoice?) { self.voice = voice }

    enum CodingKeys: String, CodingKey { case voice }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(voice, forKey: .voice)
    }
}

// MARK: - Hermes 통화 경로(계약 1.1절, 선택 표면)

/// `GET /api/audio/voice-live/status`에서 요금 관문이 읽는 값만. 모르는 모양은 값 없음이고, 값 없음은 통과가 아니다.
public struct VoiceLiveStatus: Sendable, Equatable, Decodable {
    public struct Engine: Sendable, Equatable, Decodable {
        public var available: Bool?
        public var auth: String?

        public init(available: Bool?, auth: String?) {
            self.available = available
            self.auth = auth
        }

        enum CodingKeys: String, CodingKey { case available, auth }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            available = try? c.decodeIfPresent(Bool.self, forKey: .available)
            auth = try? c.decodeIfPresent(String.self, forKey: .auth)
        }
    }

    /// `engines["gpt-live"]`. 응답 맨 위의 값은 다른 엔진의 것일 수 있어 읽지 않는다. 옛 Hermes에는 없다.
    public var gptLive: Engine?

    public init(gptLive: Engine?) { self.gptLive = gptLive }

    enum CodingKeys: String, CodingKey { case engines }
    enum EngineKeys: String, CodingKey { case gptLive = "gpt-live" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let engines = try? c.nestedContainer(keyedBy: EngineKeys.self, forKey: .engines)
        gptLive = try? engines?.decodeIfPresent(Engine.self, forKey: .gptLive)
    }
}

/// 통화를 열 때 미리 알려 주는 최근 대화 한 줄.
public struct VoiceHistoryItem: Sendable, Equatable {
    public enum Role: String, Sendable, Equatable { case user, assistant }

    public let role: Role
    public let text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

/// 요금 관문을 통과한 통화 연결 정보. 제품 코드에서는 `VoiceSessionGate`만 만든다(공개 생성자는 앱 시험의 가짜 서버용).
public struct VoiceSessionAnswer: Sendable, Equatable {
    /// 상대 쪽 SDP. 받은 바이트 그대로다(끝의 CRLF 포함).
    public let sdp: String
    public let `protocol`: String

    public init(sdp: String, protocol: String) {
        self.sdp = sdp
        self.protocol = `protocol`
    }
}
