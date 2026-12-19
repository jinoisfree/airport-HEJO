import Foundation

/// 보안 입력 방식(75차). `text`는 기억한 입력 칸에 글자를 넣고, `keypad`는 화면 숫자 키패드를 누른다.
public enum SecureInputMode: String, Sendable, Equatable, Codable {
    case text
    case keypad
}

/// 헤드가 요청한 보안 입력 한 건(계약 6절 **보안 입력 카드(75차)**). 값은 담지 않는다.
public struct SecureInputRequest: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let mode: SecureInputMode
    /// 사용자에게 보일 설명(1~80자).
    public let label: String
    /// 서버가 기억한 페이지 출처.
    public let origin: String
    /// 만료 시각(Unix 초).
    public let expires: Int

    public init(id: String, mode: SecureInputMode, label: String, origin: String, expires: Int) {
        self.id = id
        self.mode = mode
        self.label = label
        self.origin = origin
        self.expires = expires
    }

    /// 만료 시각.
    public var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expires)) }

    /// 형식 검사를 통과한 값만 받는다. 값이 틀린 항목은 카드로 보이지 않는다.
    static func validated(id: String, mode: SecureInputMode, label: String, origin: String, expires: Int) -> SecureInputRequest? {
        guard !id.isEmpty, id.utf8.count <= 256, isPrintable(id) else { return nil }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(label.count), isPrintable(label) else { return nil }
        guard origin.utf8.count <= 2048, isPrintable(origin) else { return nil }
        guard expires > 0 else { return nil }
        return SecureInputRequest(id: id, mode: mode, label: label, origin: origin, expires: expires)
    }

    /// 보내기 전 값 형식 검사(계약: `text`는 제어 문자 없는 1~64자, `keypad`는 `^[0-9]{1,12}$`).
    /// 값 자체는 어디에도 남기지 않는다.
    public static func isValidValue(_ value: String, mode: SecureInputMode) -> Bool {
        let scalars = value.unicodeScalars
        switch mode {
        case .text:
            return (1...64).contains(scalars.count) && !scalars.contains { $0.properties.generalCategory == .control }
        case .keypad:
            return (1...12).contains(scalars.count) && scalars.allSatisfy { ("0"..."9").contains($0) }
        }
    }

    static func isPrintable(_ value: String) -> Bool {
        !value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// 보안 입력 값 넣기·취소의 구별되는 실패(계약 12절).
public enum SecureInputFailure: Sendable, Equatable {
    /// 409 `secure_input_stale`: 요청 뒤 탭·출처·입력 요소가 바뀌어 아무것도 넣지 않았다. 헤드가 다시 요청한다.
    case stale
    /// 409 `keypad_not_found`: 숫자 버튼을 찾지 못했다(아무것도 누르지 않음). 미리보기에서 직접 누른다.
    case keypadNotFound
    /// 404 `secure_input_not_found`: 없거나 이미 끝난 요청. 카드를 지운다.
    case notFound
}

extension HejoError {
    /// 보안 입력 요청의 구별되는 실패. 그 밖의 오류는 nil.
    public var secureInputFailure: SecureInputFailure? {
        switch self {
        case .conflict(_, let message):
            switch message.code {
            case "secure_input_stale": return .stale
            case "keypad_not_found": return .keypadNotFound
            default: return nil
            }
        case .http(status: 404, let message) where message.code == "secure_input_not_found":
            return .notFound
        default:
            return nil
        }
    }
}

extension PluginClient {
    /// 헤드 주제의 대기 중인 보안 입력 요청 목록. 헤드 주제가 아니면 빈 목록이다.
    /// 형식이 틀린 항목은 건너뛴다(카드를 만들지 않는다).
    public func secureInputs(topicID: String) async throws -> [SecureInputRequest] {
        struct Item: Decodable {
            let id: String
            let mode: String
            let label: String
            let origin: String
            let expires: Int
        }
        struct Lossy: Decodable {
            let item: Item?
            init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
        }
        struct List: Decodable { let items: [Lossy] }
        let list = try await core.getJSON(List.self, path: "/topics/\(pathSegment(topicID))/secure-inputs")
        return list.items.compactMap { entry in
            guard let item = entry.item, let mode = SecureInputMode(rawValue: item.mode) else { return nil }
            return SecureInputRequest.validated(
                id: item.id, mode: mode, label: item.label, origin: item.origin, expires: item.expires)
        }
    }

    /// 보안 입력 값을 서버에 보낸다. 서버가 브라우저에 직접 넣는다.
    /// 값은 요청 본문에만 싣고 오류 설명·로그에 넣지 않는다. 형식이 틀리면 보내지 않는다.
    /// 409·404는 `HejoError.secureInputFailure`로 구별한다.
    public func submitSecureInput(id: String, mode: SecureInputMode, value: String) async throws {
        struct Body: Encodable { let value: String }
        struct State: Decodable { let state: String }
        guard SecureInputRequest.isValidValue(value, mode: mode) else {
            throw HejoError.invalidRequest(ServerMessage(message: mode == .keypad
                ? "숫자 1~12자만 입력할 수 있다" : "제어 문자 없는 1~64자만 입력할 수 있다"))
        }
        guard !id.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자가 없다")) }
        let result = try await core.sendJSON(
            State.self, method: "POST", path: "/secure-inputs/\(pathSegment(id))", body: Body(value: value))
        guard result.state == "entered" else { throw HejoError.decoding("보안 입력 응답 형식 오류") }
    }

    /// 보안 입력 요청을 취소한다. 404는 `HejoError.secureInputFailure == .notFound`.
    public func cancelSecureInput(id: String) async throws {
        struct State: Decodable { let state: String }
        guard !id.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자가 없다")) }
        let result = try await core.sendJSON(
            State.self, method: "POST", path: "/secure-inputs/\(pathSegment(id))/cancel", body: [String: String]())
        guard result.state == "cancelled" else { throw HejoError.decoding("보안 입력 취소 응답 형식 오류") }
    }
}
