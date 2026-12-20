import Foundation

/// 보안 입력 방식(75차). `text`는 기억한 입력 칸에 글자를 넣고, `keypad`는 화면 숫자 키패드를 누른다.
public enum SecureInputMode: String, Sendable, Equatable, Codable {
    case text
    case keypad
}

/// 헤드가 요청한 보안 입력 한 건(계약 6절 **보안 입력 카드**). 값은 담지 않는다.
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
            return (1...64).contains(scalars.count) && isPrintable(value)
        case .keypad:
            return (1...12).contains(scalars.count) && scalars.allSatisfy { ("0"..."9").contains($0) }
        }
    }

    static func isPrintable(_ value: String) -> Bool {
        !value.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
    }
}

/// 보안 입력 값 넣기·취소의 구별되는 실패(계약 12절).
public enum SecureInputFailure: Sendable, Equatable {
    /// 전송 전에 탭·문서·입력 요소가 바뀌었다.
    case stale
    /// 전송 전에 입력 제한을 확인해 중지했다.
    case rejected
    /// 일부 또는 전부 입력됐을 수 있다.
    case unconfirmed
    /// 첫 누름 전에 숫자 버튼을 확인하지 못했다.
    case keypadNotFound
    /// 없거나 처리 중이거나 이미 끝난 요청. 제출 결과를 단정할 수 없다.
    case notFound
}

extension HejoError {
    /// 보안 입력 요청의 구별되는 실패. 그 밖의 오류는 nil.
    public var secureInputFailure: SecureInputFailure? {
        switch self {
        case .conflict(_, let message):
            switch message.code {
            case "secure_input_stale": return .stale
            case "secure_input_rejected": return .rejected
            case "secure_input_unconfirmed": return .unconfirmed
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
        guard SecureInputRequest.isValidValue(value, mode: mode) else {
            throw HejoError.invalidRequest(ServerMessage(message: mode == .keypad
                ? "숫자 1~12자만 입력할 수 있다" : "제어 문자 없는 1~64자만 입력할 수 있다"))
        }
        try await postSecureInput(id: id, value: value)
    }

    /// 보안 입력 요청을 취소한다. 404는 `HejoError.secureInputFailure == .notFound`.
    public func cancelSecureInput(id: String) async throws {
        try await postSecureInput(id: id, value: nil)
    }

    /// 입력과 취소 모두 307·308을 따라 본문을 다시 보내지 않는다.
    private func postSecureInput(id: String, value: String?) async throws {
        guard !id.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자가 없다")) }
        let path = "/secure-inputs/\(pathSegment(id))" + (value == nil ? "/cancel" : "")
        let body = try HTTPCore.encodeBody(value.map { ["value": $0] } ?? [:])
        var request = try core.makeRequest(method: "POST", path: path, body: body)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        try Task.checkCancellation()
        let response: HTTPResponse
        do {
            if let transport = core.transport as? URLSessionTransport {
                response = try await transport.sendVault(request)
            } else {
                response = try await core.transport.send(request)
            }
        } catch {
            throw HejoError.fromTransport(error)
        }
        guard response.status == 200 else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        let expected = value == nil ? "cancelled" : "entered"
        guard (try? core.decode([String: String].self, from: response)) == ["state": expected] else {
            throw HejoError.decoding("보안 입력 응답 형식 오류")
        }
    }
}
