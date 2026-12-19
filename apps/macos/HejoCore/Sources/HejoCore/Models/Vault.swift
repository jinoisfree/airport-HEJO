import CryptoKit
import Foundation

/// 금고에서 읽을 수 있는 표시 정보만 보관한다.
public struct VaultItem: Decodable, Sendable, Hashable {
    public let id: String
    public let backend: String
    public let kind: String
    public let label: String
    public let origin: String
    public let revision: Int?

    // 서버 응답의 임의 필드로 직원 귀속을 바꿀 수 없도록 요청한 직원으로만 채운다.
    var owner: String?
    private enum CodingKeys: String, CodingKey { case id, backend, kind, label, origin, revision }

    public init(id: String, backend: String, kind: String, label: String, origin: String, revision: Int? = nil) {
        self.id = id
        self.backend = backend
        self.kind = kind
        self.label = label
        self.origin = origin
        self.revision = revision
    }
}

public struct VaultSource: Decodable, Sendable, Hashable {
    public let name: String
    public let enabled: Bool
    public let installed: Bool
    public let unlocked: Bool

    public init(name: String, enabled: Bool, installed: Bool, unlocked: Bool) {
        self.name = name
        self.enabled = enabled
        self.installed = installed
        self.unlocked = unlocked
    }
}

/// 전송·디코딩 진단이나 서버 메시지는 비밀을 포함할 수 있어 보관하지 않는다.
public enum VaultClientError: Error, Equatable, Sendable {
    case revisionConflict, invalidRequest, unavailable, unauthorized, unknownProfile, failed, timedOut, unsafeConnection
}

public struct VaultPending: Decodable, Sendable {
    public let registered: Bool
    public let items: [VaultChallenge]
    public let staff: [String: String]?
}

public struct VaultChallenge: Codable, Hashable, Sendable, Identifiable {
    public let server, device, session, head, profile, requester, action, manager, id, nonce: String
    public let expires: Int

    public init(server: String, device: String, session: String, head: String, profile: String,
                requester: String, action: String, manager: String, id: String, nonce: String, expires: Int) {
        self.server = server
        self.device = device
        self.session = session
        self.head = head
        self.profile = profile
        self.requester = requester
        self.action = action
        self.manager = manager
        self.id = id
        self.nonce = nonce
        self.expires = expires
    }

    public func signingData(decision: String) throws -> Data {
        guard ["approve", "deny"].contains(decision), action == "lock",
              ["onepassword", "bitwarden"].contains(manager), profile != head, expires > 0
        else { throw VaultClientError.invalidRequest }
        var data = Data()
        for value in ["HEJO-Vault-v1", server, device, session, head, profile, requester,
                      action, manager, id, decision, nonce, String(expires)] {
            guard (1...1024).contains(value.utf8.count),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { throw VaultClientError.invalidRequest }
            var length = UInt32(value.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(contentsOf: value.utf8)
        }
        return data
    }
}

/// 카드 입력 허용(`vault.consent`) 항목의 서명 밖 화면 상태. 화면은 메모리에서만 다룬다.
public enum VaultConsentScreen: Hashable, Sendable {
    /// 서버가 화면을 찍지 못했다(`screenDigest == "none"`).
    case none
    /// 형식·크기·서명된 해시가 모두 맞는 JPEG.
    case valid(Data)
    /// 화면이 없거나 형식·크기·해시가 서명된 값과 다르다. 화면을 보이지 않는다.
    case unverifiable

    public static let maxBytes = 512 * 1024

    /// mime이 image/jpeg이고 표준 Base64를 디코딩한 크기가 512 KiB 이하이며 SHA-256 소문자 hex가 digest와 같을 때만 유효하다.
    public static func verify(_ screen: JSONValue?, digest: String) -> VaultConsentScreen {
        if digest == "none" { return .none }
        guard case .object(let object)? = screen, object.count == 2,
              object["mime"] == .string("image/jpeg"), case .string(let encoded)? = object["data"],
              encoded.utf8.count <= ((maxBytes + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maxBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { return .unverifiable }
        return .valid(data)
    }
}

public struct VaultChallengeV2: Decodable, Hashable, Sendable, Identifiable {
    private let fields: [String: JSONValue]
    /// `vault.consent`에서만 값이 있다. 서명 데이터에는 들어가지 않고 screenDigest로만 결속한다.
    public let consentScreen: VaultConsentScreen?
    private static let variants = [
        "vault.unlock": "scope leaseSeconds",
        "login.use": "origin itemRef purpose",
        "password.fill": "origin itemRef targetDigest fieldKind",
        "payment.use": "origin instrumentRef last4 operation targetDigest pendingRef payee product currency amountMinor",
        "vault.consent": "origin label screenDigest",
        "manager.auth": "accountRef scope",
        "identity.verify": "challengeRef purpose",
    ]

    public init(from decoder: Decoder) throws {
        var raw = try [String: JSONValue](from: decoder)
        if raw["action"] == .string("vault.consent") {
            // 서명 밖 필드는 서명 필드 집합 검사 전에 떼어 낸다. 다른 유형에서는 추가 필드로 거절한다.
            let screen = raw.removeValue(forKey: "screen")
            fields = raw
            consentScreen = VaultConsentScreen.verify(screen, digest: raw["screenDigest"]?.stringValue ?? "")
        } else {
            fields = raw
            consentScreen = nil
        }
        _ = try signingData(decision: "deny")
    }

    // 결정 대조는 서명 대상만 비교한다. 화면은 screenDigest로 이미 결속되어 있다.
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.fields == rhs.fields }
    public func hash(into hasher: inout Hasher) { hasher.combine(fields) }

    public subscript(_ key: String) -> String { fields[key]?.stringValue ?? "" }
    // 브라우저가 직렬화한 DNS 출처만 받는다. 원문을 보정해 서명하지 않는다.
    private static func httpsOrigin(_ value: String) -> Bool {
        guard value.hasPrefix("https://"), value.utf8.count <= 1024 else { return false }
        let parts = value.dropFirst(8).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2, let host = parts.first, host.utf8.count <= 253 else { return false }
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port > 0, port != 443, String(port) == parts[1] else { return false }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, last.wholeMatch(of: /[0-9]+|0x[0-9a-f]*/) == nil else { return false }
        return labels.allSatisfy { $0.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/) != nil }
    }
    public var id: String { self["id"] }
    public var action: String { self["action"] }
    /// 표시만 담당한다. 주문 원본 대조와 실행 권한은 별도로 확인한다.
    public var paymentSummary: String? {
        guard action == "payment.use", self["operation"] == "execute" else { return nil }
        for value in [self["payee"], self["product"]] {
            guard value.wholeMatch(of: /[가-힣A-Za-z0-9 ._()&+-]{1,80}/) != nil,
                  value == value.trimmingCharacters(in: .whitespaces),
                  value.filter(\.isNumber).count < 12 else { return nil }
        }
        let currency = self["currency"]
        let scale: Int
        switch currency {
        case "KRW", "JPY": scale = 0
        case "USD", "EUR", "GBP": scale = 2
        default: return nil
        }
        // 최소 단위 정수 문자열 그대로 자릿수를 나눠 반올림을 피한다.
        let digits = self["amountMinor"]
        guard digits.count <= 18 else { return nil }
        let padded = String(repeating: "0", count: max(0, scale + 1 - digits.count)) + digits
        let whole = padded.dropLast(scale)
        var amount = ""
        for (i, digit) in whole.enumerated() {
            if i > 0 && (whole.count - i).isMultiple(of: 3) { amount.append(",") }
            amount.append(digit)
        }
        if scale > 0 { amount += "." + padded.suffix(scale) }
        return "수취인 \(self["payee"])\n상품 \(self["product"])\n금액 \(amount) \(currency)"
    }
    /// 카드 입력 허용 화면에 보일 출처와 카드 이름. 다른 유형이면 nil.
    public var consentTarget: (origin: String, label: String)? {
        action == "vault.consent" ? (self["origin"], self["label"]) : nil
    }
    public var device: String { self["device"] }
    public var profile: String { self["profile"] }
    public var head: String { self["head"] }
    public var manager: String { self["manager"] }
    public var expires: Int {
        guard case .number(let n) = fields["expires"] else { return 0 }
        return Int(exactly: n) ?? 0
    }

    public func signingData(decision: String) throws -> Data {
        let invalid = VaultClientError.invalidRequest
        guard let suffix = Self.variants[action], ["approve","deny"].contains(decision),
              profile != head, ["local","onepassword","bitwarden"].contains(manager) else { throw invalid }
        if action == "vault.unlock" {
            guard manager != "local", self["scope"] == "profile", fields["leaseSeconds"] == .number(0) else { throw invalid }
        }
        if suffix.hasPrefix("origin ") && !Self.httpsOrigin(self["origin"]) { throw invalid }
        if action == "vault.consent" {
            // 카드 입력 허용은 HEJO 자체 확인이다. 화면 해시는 찍은 JPEG의 SHA-256 또는 none만 받는다.
            // 서버 signing_data_v2와 같은 조건만 둔다. 더 엄격하면 대기 목록 전체를 읽지 못한다.
            guard manager == "local", self["screenDigest"].wholeMatch(of: /none|[0-9a-f]{64}/) != nil
            else { throw invalid }
        }
        if action == "payment.use" {
            guard ["fill","execute"].contains(self["operation"]),
                  self["last4"].wholeMatch(of: /[0-9]{4}/) != nil,
                  self["targetDigest"].wholeMatch(of: /[0-9a-f]{64}/) != nil,
                  self["instrumentRef"].contains(where: { !$0.isWhitespace }) else { throw invalid }
            if self["operation"] == "execute" {
                guard self["amountMinor"].wholeMatch(of: /[1-9][0-9]*/) != nil,
                      ["pendingRef", "payee", "product", "currency"].allSatisfy({ key in
                          self[key].contains(where: { !$0.isWhitespace })
                      }) else { throw invalid }
            }
        }
        let blank = self["operation"] == "fill" ? ["pendingRef","payee","product","currency","amountMinor"] : []
        let base = "server device session head profile requester topicRef deliveryRef generation sourceRef action manager id "
        let keys = (base + suffix).split(separator: " ").map(String.init)
        guard Set(fields.keys) == Set(keys + ["nonce","expires"]) else { throw invalid }
        var bytes = Data()
        for key in ["prefix"] + keys + ["decision","nonce","expires"] {
            let value: String
            switch key {
            case "prefix": value = "HEJO-Vault-v2"
            case "decision": value = decision
            case "generation","expires","leaseSeconds":
                guard case .number(let n) = fields[key], let i = Int(exactly: n),
                      i >= (key == "leaseSeconds" ? 0 : 1), i < (1 << 53) else { throw invalid }
                value = String(i)
            default:
                guard case .string(let s) = fields[key] else { throw invalid }
                value = s
            }
            guard value.utf8.count <= 1024, value.isEmpty == blank.contains(key),
                  value.utf8.elementsEqual(value.precomposedStringWithCanonicalMapping.utf8),
                  value.unicodeScalars.allSatisfy({ $0 == " " || !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) })
            else { throw invalid }
            var length = UInt32(value.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: value.utf8)
        }
        return bytes
    }
}

public struct VaultApprovalResult: Decodable, Hashable, Sendable, Identifiable {
    public let id, profile, action, decision, state: String
    public let at: Int
}

public struct VaultPendingV2: Decodable, Sendable {
    public let registered: Bool
    public let items: [VaultChallengeV2]
    public let results: [VaultApprovalResult]
}
