import Foundation

/// 보안 입력 방식(75차, 83·84차). `text`는 기억한 입력 칸에 글자를 넣고, `keypad`는 화면 숫자 키패드를 누른다.
/// `picture`는 서버가 고른 그림 숫자판(사용자가 키 그림을 골라 `{keys}`로 보낸다), `wait`는 사용자가 다른 곳에서
/// 하는 인증의 대기(`{action:"done"}`로 끝낸다)다. 목록의 모르는 방식은 버린다.
public enum SecureInputMode: String, Sendable, Equatable, Codable {
    case text
    case keypad
    case picture
    case wait
    /// 전용 화면에서 사용자가 직접 조작하고 명시적으로 끝낸다.
    case screen
}

/// 헤드가 요청한 보안 입력 한 건(계약 6절 **보안 입력 카드**). 값은 담지 않는다.
public struct SecureInputRequest: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let mode: SecureInputMode
    /// 사용자에게 보일 설명(1~80자).
    public let label: String
    /// 전용 화면 목록에서는 "현재 탭"(이전 서버는 "격리 창")이며 실제 출처는 화면 조회 시 받는다. 다른 방식은 페이지 출처다.
    public let origin: String
    /// 만료 시각(Unix 초). 화면 요청의 0은 연결 중 입력 시한이 없음을 뜻한다.
    public let expires: Int
    /// 카드에 보일 그림(QR·확인 숫자)이 있다. `wait`에서만 참일 수 있고 그 밖의 방식에서는 늘 거짓이다.
    public let image: Bool

    public init(id: String, mode: SecureInputMode, label: String, origin: String, expires: Int, image: Bool = false) {
        self.id = id
        self.mode = mode
        self.label = label
        self.origin = origin
        self.expires = expires
        self.image = mode == .wait && image
    }

    enum CodingKeys: String, CodingKey {
        case id, mode, label, origin, expires, image
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), mode: try c.decode(SecureInputMode.self, forKey: .mode),
            label: try c.decode(String.self, forKey: .label), origin: try c.decode(String.self, forKey: .origin),
            expires: try c.decode(Int.self, forKey: .expires),
            image: try c.decodeIfPresent(Bool.self, forKey: .image) ?? false)
    }

    /// 계약 모양 그대로: `image`는 참일 때만 싣는다.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(mode, forKey: .mode)
        try c.encode(label, forKey: .label)
        try c.encode(origin, forKey: .origin)
        try c.encode(expires, forKey: .expires)
        if image { try c.encode(true, forKey: .image) }
    }

    /// 만료 시각.
    public var expiresAt: Date {
        if mode == .screen && expires == 0 { return .distantFuture }
        return Date(timeIntervalSince1970: TimeInterval(expires))
    }

    /// 형식 검사를 통과한 값만 받는다. 값이 틀린 항목은 카드로 보이지 않는다.
    static func validated(
        id: String, mode: SecureInputMode, label: String, origin: String, expires: Int, image: Bool = false
    ) -> SecureInputRequest? {
        guard !id.isEmpty, id.utf8.count <= 256, isPrintable(id) else { return nil }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(label.count), isPrintable(label) else { return nil }
        guard origin.utf8.count <= 2048, isPrintable(origin) else { return nil }
        if mode == .screen {
            guard origin == "현재 탭" || origin == "격리 창", !image, SecureScreenFrame.validID(id), id != ".", id != ".." else { return nil }
        }
        guard expires > 0 || (mode == .screen && expires == 0) else { return nil }
        return SecureInputRequest(id: id, mode: mode, label: label, origin: origin, expires: expires, image: image)
    }

    /// 보내기 전 값 형식 검사(계약: `text`는 제어 문자 없는 1~64자, `keypad`는 `^[0-9]{1,12}$`).
    /// `picture`·`wait`·`screen`은 일반 값 제출을 받지 않는다.
    public static func isValidValue(_ value: String, mode: SecureInputMode) -> Bool {
        let scalars = value.unicodeScalars
        switch mode {
        case .text:
            return (1...64).contains(scalars.count) && isPrintable(value)
        case .keypad:
            return (1...12).contains(scalars.count) && scalars.allSatisfy { ("0"..."9").contains($0) }
        case .picture, .wait, .screen:
            return false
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

/// 그림 숫자판의 키 하나(83차). 그림과 키 ID는 메모리에서만 다루고 디스크·로그·설정 저장소에 쓰지 않는다.
/// 설명 문자열에도 키 ID와 그림을 넣지 않는다.
public struct SecureInputPictureKey: Sendable, Equatable, Identifiable, CustomStringConvertible {
    /// 카드별 독립 난수 128비트의 소문자 hex(32자).
    public let id: String
    /// 0~3. 첫 세 줄은 0~2열, 마지막 줄(3)은 가운데(1열)만 있다.
    public let row: Int
    public let column: Int
    /// 버튼 안쪽만 자른 PNG(각 변 256px 이하, 64KiB 이하).
    public let png: Data

    /// 키 수(계약: 첫 세 줄 3열 + 마지막 줄 가운데).
    public static let count = 10
    /// 한 번에 보내는 키 수.
    public static let selectionLength = 6
    static let maxSide = 256
    static let maxBytes = 64 * 1024

    /// 형식(ID·위치·PNG 머리·크기)이 맞을 때만 만든다.
    public init?(id: String, row: Int, column: Int, png: Data) {
        guard Self.isValidID(id), Self.isAllowedPosition(row: row, column: column),
              png.count <= Self.maxBytes, let size = SecureInputPNG.size(png),
              size.width <= Self.maxSide, size.height <= Self.maxSide else { return nil }
        self.id = id
        self.row = row
        self.column = column
        self.png = png
    }

    public var description: String { "SecureInputPictureKey(row: \(row), column: \(column))" }

    /// 32자 소문자 hex.
    public static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func isAllowedPosition(row: Int, column: Int) -> Bool {
        ((0...2).contains(row) && (0...2).contains(column)) || (row == 3 && column == 1)
    }
}

/// `GET /secure-inputs/{id}/picture`의 결과. 메모리에서만 다룬다.
public enum SecureInputPicture: Sendable, Equatable, CustomStringConvertible {
    /// 그림 숫자판(`picture`)의 키 열 개.
    case keys([SecureInputPictureKey])
    /// `image: true`인 대기 카드(`wait`)의 표시 그림(PNG, 각 변 1024px 이하, 512KiB 이하).
    case image(Data)

    static let maxResponseBytes = 1024 * 1024
    static let maxImageSide = 1024
    static let maxImageBytes = 512 * 1024

    public var description: String {
        switch self {
        case .keys(let keys): return "SecureInputPicture.keys(\(keys.count))"
        case .image: return "SecureInputPicture.image"
        }
    }

    /// 응답 본문을 엄격하게 읽는다. 모양·개수·위치·PNG·크기 중 하나라도 어긋나면 nil.
    static func decode(_ body: Data) -> SecureInputPicture? {
        guard body.count <= maxResponseBytes,
              let json = try? JSONDecoder().decode(JSONValue.self, from: body),
              case .object(let object) = json, object.count == 1 else { return nil }
        if case .string(let encoded)? = object["image"] {
            guard let png = Data(base64Encoded: encoded), png.count <= maxImageBytes,
                  let size = SecureInputPNG.size(png), size.width <= maxImageSide, size.height <= maxImageSide
            else { return nil }
            return .image(png)
        }
        guard case .array(let list)? = object["keys"], list.count == SecureInputPictureKey.count else { return nil }
        var keys: [SecureInputPictureKey] = []
        for entry in list {
            guard case .object(let fields) = entry, fields.count == 4,
                  case .string(let id)? = fields["id"],
                  let row = integer(fields["row"]), let column = integer(fields["column"]),
                  case .string(let encoded)? = fields["png"],
                  let png = Data(base64Encoded: encoded),
                  let key = SecureInputPictureKey(id: id, row: row, column: column, png: png) else { return nil }
            keys.append(key)
        }
        guard Set(keys.map(\.id)).count == keys.count,
              Set(keys.map { $0.row * 10 + $0.column }).count == keys.count else { return nil }
        return .keys(keys)
    }

    private static func integer(_ value: JSONValue?) -> Int? {
        guard case .number(let number)? = value, number.rounded() == number, (0...16).contains(number) else { return nil }
        return Int(number)
    }
}

/// PNG 머리(서명 + IHDR)만 읽는 최소 검사. 그림을 풀지 않는다.
enum SecureInputPNG {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// PNG 서명과 첫 IHDR 덩어리의 너비·높이. 맞지 않으면 nil.
    static func size(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data.prefix(24))
        guard bytes.count == 24, Array(bytes[0..<8]) == signature,
              Array(bytes[12..<16]) == Array("IHDR".utf8) else { return nil }
        func be32(_ at: Int) -> Int {
            bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        let width = be32(16), height = be32(20)
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }
}

/// 보안 입력 값 넣기·취소의 구별되는 실패(계약 12절). 선점 전 `400` 거부는 이 열거에 넣지 않고
/// `HejoError.isSecureInputNotDelivered`로 구별한다(기존 화면의 망라 switch를 깨지 않기 위해).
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

    /// 브라우저에 아무것도 넣지 않은 것이 확정된 실패(“전달되지 않았습니다”).
    public var isDefinitelyNotEntered: Bool {
        switch self {
        case .stale, .rejected, .keypadNotFound: return true
        case .unconfirmed, .notFound: return false
        }
    }
}

extension HejoError {
    /// 보안 입력 요청이 선점 전에 `400`으로 거부됐다(본문 형식·모드 불일치 등, 계약: 카드는 그대로 남고 아무것도 넣지 않았다).
    /// 보내기 전에 클라이언트가 형식 검사로 멈춘 경우(`invalidRequest`)도 아무것도 보내지 않았으므로 참이다.
    public var isSecureInputNotDelivered: Bool {
        switch self {
        case .invalidRequest, .http(status: 400, _): return true
        default: return false
        }
    }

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
    /// 형식이 틀린 항목과 모르는 방식의 항목은 건너뛴다(카드를 만들지 않는다).
    public func secureInputs(topicID: String) async throws -> [SecureInputRequest] {
        struct Item: Decodable {
            let id: String
            let mode: String
            let label: String
            let origin: String
            let expires: Int
            let image: Bool?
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
                id: item.id, mode: mode, label: item.label, origin: item.origin, expires: item.expires,
                image: item.image ?? false)
        }
    }

    /// 그림 숫자판의 키 그림 또는 대기 카드의 표시 그림을 읽는다(`no-store`, 리디렉션을 따르지 않는다).
    /// 형식·크기가 계약과 다르면 `HejoError.decoding`. 404는 `secureInputFailure == .notFound`.
    /// 그림과 키 ID는 오류 설명·로그에 넣지 않는다.
    public func secureInputPicture(id: String) async throws -> SecureInputPicture {
        guard !id.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자가 없다")) }
        let response = try await sendSecureInput(method: "GET", path: "/secure-inputs/\(pathSegment(id))/picture", body: nil)
        guard response.status == 200 else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        guard let picture = SecureInputPicture.decode(response.body) else {
            throw HejoError.decoding("보안 입력 그림 형식 오류")
        }
        return picture
    }

    /// 보안 입력 값을 서버에 보낸다. 서버가 브라우저에 직접 넣는다.
    /// 값은 요청 본문에만 싣고 오류 설명·로그에 넣지 않는다. 형식이 틀리면 보내지 않는다.
    /// 409·404는 `HejoError.secureInputFailure`, 400은 `HejoError.isSecureInputNotDelivered`로 구별한다.
    public func submitSecureInput(id: String, mode: SecureInputMode, value: String) async throws {
        guard mode == .text || mode == .keypad else {
            throw HejoError.invalidRequest(ServerMessage(message: "값을 받지 않는 보안 입력 방식이다"))
        }
        guard SecureInputRequest.isValidValue(value, mode: mode) else {
            throw HejoError.invalidRequest(ServerMessage(message: mode == .keypad
                ? "숫자 1~12자만 입력할 수 있다" : "제어 문자 없는 1~64자만 입력할 수 있다"))
        }
        try await postSecureInput(id: id, body: try HTTPCore.encodeBody(["value": value]), expected: "entered")
    }

    /// 그림 숫자판에서 고른 키 여섯 개를 순서대로 보낸다(반복 가능). 키는 `secureInputPicture`로 받은 값만
    /// 쓸 수 있다(형식 검사를 통과한 키 타입). 여섯 개가 아니면 보내지 않는다.
    public func submitSecureInput(id: String, keys: [SecureInputPictureKey]) async throws {
        guard keys.count == SecureInputPictureKey.selectionLength,
              keys.allSatisfy({ SecureInputPictureKey.isValidID($0.id) }) else {
            throw HejoError.invalidRequest(ServerMessage(message: "그림 키 여섯 개를 골라야 한다"))
        }
        try await postSecureInput(id: id, body: try HTTPCore.encodeBody(["keys": keys.map(\.id)]), expected: "entered")
    }

    /// 대기 카드를 끝낸다. 성공은 정확히 `{"state":"done"}`뿐이다. 인증 성공을 뜻하지 않는다.
    public func finishSecureInput(id: String) async throws {
        try await postSecureInput(id: id, body: try HTTPCore.encodeBody(["action": "done"]), expected: "done")
    }

    /// 전용 인증 화면은 조회·입력과 같은 제어권으로만 끝낸다.
    public func finishSecureInput(id: String, control: SecureScreenControl) async throws {
        try await postSecureInput(id: id, body: HTTPCore.encodeBody(["action": "done"]), expected: "done",
                                  proof: control.header(for: id))
    }

    /// 보안 입력 요청을 취소한다. 404는 `HejoError.secureInputFailure == .notFound`.
    public func cancelSecureInput(id: String) async throws {
        try await postSecureInput(id: id, body: try HTTPCore.encodeBody([String: String]()), expected: "cancelled",
                                  suffix: "/cancel")
    }

    /// 입력·완료·취소 모두 307·308을 따라 본문을 다시 보내지 않는다.
    private func postSecureInput(id: String, body: Data, expected: String, suffix: String = "",
                                 proof: String? = nil) async throws {
        guard !id.isEmpty else { throw HejoError.invalidRequest(ServerMessage(message: "보안 입력 식별자가 없다")) }
        let response = try await sendSecureInput(method: "POST", path: "/secure-inputs/\(pathSegment(id))" + suffix,
                                                 body: body, proof: proof)
        guard response.status == 200 else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        guard (try? core.decode([String: String].self, from: response)) == ["state": expected] else {
            throw HejoError.decoding("보안 입력 응답 형식 오류")
        }
    }

    /// `no-store`를 싣고 리디렉션을 따르지 않는 전송으로 보낸다.
    func sendSecureInput(method: String, path: String, body: Data?, proof: String? = nil) async throws -> HTTPResponse {
        var request = try core.makeRequest(method: method, path: path, body: body)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(proof, forHTTPHeaderField: "X-Hejo-Control")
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
        if proof != nil { try Self.checkScreenStatus(response) }
        return response
    }
}
