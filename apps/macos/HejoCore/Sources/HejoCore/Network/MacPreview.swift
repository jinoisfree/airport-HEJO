import Foundation

/// 서버 맥 주 화면의 한 시점. 대화나 브라우저의 보관·입력 모델과 공유하지 않는다.
public struct MacPreview: Sendable, Decodable {
    public enum State: String, Sendable, Decodable { case idle, off, hidden, blocked, terminal, visible }
    public enum Motion: String, Sendable, Decodable { case watch, click, drag, up, down, left, right, type }
    public enum Shield: String, Sendable, Decodable { case clear, pending, protected, limited }
    public struct Pointer: Sendable, Decodable {
        public let x, y: Double
        public let fromX, fromY: Double?
        enum CodingKeys: String, CodingKey {
            case x, y
            case fromX = "from_x", fromY = "from_y"
        }

        fileprivate func valid(for motion: Motion) -> Bool {
            guard (0...1).contains(x), (0...1).contains(y) else { return false }
            if motion == .click { return fromX == nil && fromY == nil }
            guard motion == .drag, let fromX, let fromY else { return false }
            return (0...1).contains(fromX) && (0...1).contains(fromY)
        }
    }

    public let state: State
    public let frame: Data?
    public let step: Int?
    public let motion: Motion?
    public let pointer: Pointer?
    public let shield: Shield
    /// 사용자가 직접 가렸다.
    public let manual: Bool
    /// 자동 감지가 이 답의 화면 도구를 막는 중이고 사용자가 풀 수 있다.
    public let auto: Bool
    /// 거짓이면 서버에 도우미가 없다. 같은 답에서는 다시 읽지 않는다.
    public let available: Bool

    private enum CodingKeys: String, CodingKey { case state, frame, step, motion, pointer, shield, manual, auto, available }
    private static let limit = 384 * 1024
    fileprivate static let encodedLimit = limit / 3 * 4

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        state = try values.decode(State.self, forKey: .state)
        shield = try values.decodeIfPresent(Shield.self, forKey: .shield) ?? .clear
        manual = try values.decodeIfPresent(Bool.self, forKey: .manual) ?? false
        auto = try values.decodeIfPresent(Bool.self, forKey: .auto) ?? false
        available = try values.decodeIfPresent(Bool.self, forKey: .available) ?? true
        if state != .visible {
            guard try values.decodeNil(forKey: .frame), !values.contains(.pointer),
                  !values.contains(.step), !values.contains(.motion) else {
                throw HejoError.decoding("미니 모니터 상태 오류")
            }
            frame = nil
            step = nil
            motion = nil
            pointer = nil
            return
        }
        let number = try values.decode(Int.self, forKey: .step)
        let action = try values.decode(Motion.self, forKey: .motion)
        let position = try values.decode(Pointer?.self, forKey: .pointer)
        let encoded = try values.decode(String.self, forKey: .frame)
        guard number > 0, position?.valid(for: action) != false,
              encoded.utf8.count <= Self.encodedLimit, let jpeg = Data(base64Encoded: encoded),
              jpeg.count <= Self.limit, jpeg.starts(with: [0xff, 0xd8, 0xff]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
        else { throw HejoError.decoding("미니 모니터 화면 오류") }
        step = number
        motion = action
        pointer = position
        frame = jpeg
    }
}

extension PluginClient {
    private struct MacPreviewSetting: Decodable { let enabled: Bool }

    public func macPreviewEnabled() async throws -> Bool {
        try await requestMacPreview(MacPreviewSetting.self, body: ["action": "get"]).enabled
    }

    public func setMacPreviewEnabled(_ enabled: Bool) async throws -> Bool {
        struct Setting: Encodable { let action = "set"; let enabled: Bool }
        return try await requestMacPreview(MacPreviewSetting.self, body: Setting(enabled: enabled)).enabled
    }

    public func macPreview(topicID: String, deliveryID: String) async throws -> MacPreview {
        try await requestMacPreview(MacPreview.self, body: [
            "action": "read", "topic_id": topicID, "delivery_id": deliveryID
        ])
    }

    /// 요청값을 반영했는지만 돌려준다. 실제 차단은 다음 화면 응답의 shield로만 판정한다.
    public func setMacPreviewShield(topicID: String, deliveryID: String, enabled: Bool) async throws -> Bool {
        struct Request: Encodable {
            let action = "shield"
            let topic_id, delivery_id: String
            let enabled: Bool
        }
        struct Result: Decodable { let manual: Bool }
        let request = Request(topic_id: topicID, delivery_id: deliveryID, enabled: enabled)
        return try await requestMacPreview(Result.self, body: request).manual
    }

    private func requestMacPreview<T: Decodable>(_ type: T.Type, body: some Encodable) async throws -> T {
        _ = try ConnectionTarget(parsing: core.baseURL.absoluteString)
        guard case .sessionCookie(let cookie) = core.credential, !cookie.isEmpty else {
            throw HejoError.unauthorized(ServerMessage(code: "unauthorized"))
        }
        let data = try JSONEncoder().encode(body)
        guard data.count <= 1024 else { throw HejoError.invalidRequest(ServerMessage(code: "invalid_request")) }
        let response = try await sendSecureInput(method: "POST", path: "/head/mac-preview", body: data)
        try Task.checkCancellation()
        try Self.checkScreenStatus(response)
        try Self.requireScreenNoStore(response)
        // 서버가 잘못된 응답을 줘도 원문이나 디코더 오류에 든 좌표·그림을 전파하지 않는다.
        guard response.body.count <= MacPreview.encodedLimit + 1024,
              let result = try? JSONDecoder().decode(type, from: response.body)
        else { throw HejoError.decoding("미니 모니터 응답 오류") }
        return result
    }
}
