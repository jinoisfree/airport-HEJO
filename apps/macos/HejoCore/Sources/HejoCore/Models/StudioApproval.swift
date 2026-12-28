import CryptoKit
import Foundation

/// 푸시 승인 기록(계약 6절 **푸시 검토**). 앱은 화면에 보인 이 값으로 지문을 계산해 서명한다.
/// 모르는 키를 버리거나 형식을 고쳐 읽으면 서버의 지문과 달라지므로, 정해진 14개 키와 형식이 아니면 해독하지 않는다.
public struct StudioApproval: Codable, Sendable, Hashable {
    /// kind는 동작 이름이다. 푸시로 서명하기 전에 부르는 쪽이 `push`인지 확인한다.
    public let approvalID, kind, jobID, developer: String
    public let flight, topicID: String?
    public let title, target, remote, branch, commit: String
    public let base: String?
    public let checksSHA256: String
    /// 보여 준 때(유닉스 초).
    public let shownAt: Int

    /// 이때부터 서버가 받지 않는다(보여 준 때부터 24시간).
    public var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(shownAt) + 24 * 60 * 60) }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case approvalID = "approval_id", kind, jobID = "job_id", developer, flight, topicID = "topic_id", title
        case target, remote, branch, commit, base, checksSHA256 = "checks_sha256", shownAt = "shown_at"
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
        guard Set(keys) == Set(CodingKeys.allCases.map(\.rawValue)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "승인 기록의 키가 다름"))
        }
        let v = try decoder.container(keyedBy: CodingKeys.self)
        approvalID = try v.decode(String.self, forKey: .approvalID); kind = try v.decode(String.self, forKey: .kind)
        jobID = try v.decode(String.self, forKey: .jobID); developer = try v.decode(String.self, forKey: .developer)
        flight = try v.decode(String?.self, forKey: .flight); topicID = try v.decode(String?.self, forKey: .topicID)
        title = try v.decode(String.self, forKey: .title); target = try v.decode(String.self, forKey: .target)
        remote = try v.decode(String.self, forKey: .remote); branch = try v.decode(String.self, forKey: .branch)
        commit = try v.decode(String.self, forKey: .commit); base = try v.decode(String?.self, forKey: .base)
        checksSHA256 = try v.decode(String.self, forKey: .checksSHA256); shownAt = try v.decode(Int.self, forKey: .shownAt)
    }

    /// 값이 없는 칸도 null로 싣는다. 14개 키가 늘 모두 있다.
    public func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(approvalID, forKey: .approvalID); try v.encode(kind, forKey: .kind)
        try v.encode(jobID, forKey: .jobID); try v.encode(developer, forKey: .developer)
        try v.encode(flight, forKey: .flight); try v.encode(topicID, forKey: .topicID)
        try v.encode(title, forKey: .title); try v.encode(target, forKey: .target)
        try v.encode(remote, forKey: .remote); try v.encode(branch, forKey: .branch)
        try v.encode(commit, forKey: .commit); try v.encode(base, forKey: .base)
        try v.encode(checksSHA256, forKey: .checksSHA256); try v.encode(shownAt, forKey: .shownAt)
    }
}

/// 이 글로 지시한 푸시가 서명을 기다린다(계약 6절 **말로 한 푸시**). 그 글을 보낸 기기만 다룬다.
/// 서명할 기록은 서버가 다시 보낸 것이 아니라 글을 보낼 때 둔 `Topic.offers`의 사본에서 찾는다.
public struct StudioSignRequest: Codable, Sendable, Hashable {
    public let messageID, approvalID: String
    enum CodingKeys: String, CodingKey { case messageID = "message_id", approvalID = "approval_id" }
    public init(messageID: String, approvalID: String) { self.messageID = messageID; self.approvalID = approvalID }
}

// MARK: - 기기 서명(계약 6절 **기기 서명**)

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// 아이폰의 웹앱이 만든 **등록 값** 한 줄(계약 6절 **기기 등록부**).
/// 관리자 명령에 들어갈 글이라 형식이 하나라도 다르면 만들지 않는다. 주소의 규칙은 서버가 등록부를 읽을 때와 같다.
public struct StudioPasskey: Sendable, Hashable {
    /// 등록 값에서 틀린 자리. line은 네 칸짜리 한 줄이 아니라는 뜻이다.
    public enum Problem: Error, Sendable { case line, publicKey, credentialID, origin }

    /// 등록부 파일의 내용.
    public let line: String
    /// P-256 공개키(x963, 65바이트).
    public let publicKey: Data
    public let credentialID, origin: String
    /// 등록부 파일의 이름.
    public var fingerprint: String { sha256Hex(publicKey) }

    /// 붙여 넣은 글의 앞뒤 공백과 줄바꿈만 떼고 본다. 틀리면 `Problem`을 던진다.
    public init(_ pasted: String) throws {
        line = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard line.utf8.allSatisfy({ (0x20...0x7E).contains($0) }), parts.count == 4, parts[0] == "HEJO-passkey-v1"
        else { throw Problem.line }

        guard let key = Data(base64Encoded: parts[1]), key.base64EncodedString() == parts[1],
              key.count == 65, key.first == 0x04, (try? P256.Signing.PublicKey(x963Representation: key)) != nil
        else { throw Problem.publicKey }
        publicKey = key

        let standard = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - standard.count % 4) % 4)
        // 다시 적어 같아야 한다: 끝의 `=`, 표준 base64 글자, 버려지는 비트가 여기서 걸린다.
        guard let credential = Data(base64Encoded: standard + padding), (1...1024).contains(credential.count),
              credential.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == parts[2]
        else { throw Problem.credentialID }
        credentialID = parts[2]

        // 마지막 칸이 글자로 시작해야 이름이다. 브라우저는 마지막 칸이 숫자인 주소를 IP로 읽는다.
        let name = #/https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?(?::([1-9][0-9]{0,4}))?/#
        guard let match = parts[3].wholeMatch(of: name) else { throw Problem.origin }
        // 브라우저는 기본 포트를 주소에 쓰지 않는다.
        if let port = match.1 { guard let number = UInt16(port), number != 443 else { throw Problem.origin } }
        origin = parts[3]
    }
}

/// `POST /studio/consent`의 응답: 60초 동안 한 번 쓰는 번호와 서버에 등록된 기기.
public struct StudioConsentTicket: Codable, Sendable, Hashable {
    /// id는 공개키의 지문, kind는 `mac` 또는 `passkey`(아이폰)다. 모르는 kind의 기기도 목록에 남는다.
    public struct Device: Codable, Sendable, Hashable, Identifiable {
        public let id, kind: String
        /// passkey에만 있다.
        public let credentialID, origin: String?
        enum CodingKeys: String, CodingKey { case id, kind, credentialID = "credential_id", origin }
    }
    public let nonce: String
    /// 번호의 만료(유닉스 초).
    public let expires: Int
    public let devices: [Device]
    /// 등록 명령에 쓰는 플러그인 프로세스의 사용자·그룹 번호.
    public let uid, gid: Int
}

/// 요청의 `consent` 필드. signature는 DER 서명의 표준 base64다.
public struct StudioConsentProof: Codable, Sendable, Hashable {
    public let device, nonce: String
    public let expires: Int
    public let signature: String
    public init(device: String, nonce: String, expires: Int, signature: String) {
        self.device = device; self.nonce = nonce; self.expires = expires; self.signature = signature
    }
}

/// 서명할 지문과 글. 서버(Python)와 바이트까지 같아야 하므로 이스케이프와 키 순서를 인코더에 맡기지 않고 직접 쓴다.
public enum StudioConsent {
    public enum Operation: String, Sendable { case grants, connections, disconnect, push }

    /// 서명하는 내용. 숫자는 정수뿐이다(소수와 불리언은 언어마다 표기가 달라질 수 있어 두지 않는다).
    public enum Body: Sendable, Hashable {
        case null
        case integer(Int)
        case string(String)
        case list([Body])
        case object([String: Body])
    }

    /// 지문을 낼 정규 JSON: 키는 코드 포인트 순, 공백 없음, 비ASCII와 `/`는 그대로, 유니코드 정규화 없음.
    public static func canonicalJSON(profile: String, operation: Operation, body: Body) -> String {
        var text = ""
        Body.object(["profile": .string(profile), "operation": .string(operation.rawValue), "body": body]).append(to: &text)
        return text
    }

    /// 정규 JSON의 UTF-8 바이트를 SHA-256으로 낸 소문자 64자.
    public static func digest(profile: String, operation: Operation, body: Body) -> String {
        sha256Hex(Data(canonicalJSON(profile: profile, operation: operation, body: body).utf8))
    }

    /// 서명할 글. 이 글의 UTF-8 바이트에 서명한다. 끝에 줄바꿈이 없다.
    public static func text(device: String, digest: String, nonce: String, expires: Int) -> String {
        "HEJO-Studio-consent-v1\n\(device)\n\(digest)\n\(nonce)\n\(expires)"
    }
}

extension StudioConsent.Body {
    /// 동작 `grants`의 내용: `changeStudioGrant`가 보내는 본문에서 `consent`를 뺀 것.
    public static func grant(_ package: StudioPackage, action: String, revision: Int) -> Self {
        .object(["kind": .string(package.kind), "name": .string(package.name), "version": .string(package.version),
                 "action": .string(action), "revision": .integer(revision)])
    }

    /// 동작 `connections`의 내용. scopes의 순서도 지문에 들어가므로 보내는 것과 같은 배열을 쓴다.
    public static func connection(service: String, scopes: [String], revision: Int) -> Self {
        .object(["service": .string(service), "scopes": .list(scopes.map(Self.string)), "revision": .integer(revision)])
    }

    /// 동작 `disconnect`의 내용.
    public static func disconnection(service: String, revision: Int) -> Self {
        .object(["service": .string(service), "revision": .integer(revision)])
    }

    /// 동작 `push`의 내용. 지문의 profile은 기록의 developer다. 버튼으로 한 승인의 messageID는 nil이다.
    public static func push(_ approval: StudioApproval, messageID: String?) -> Self {
        .object(["message_id": optional(messageID), "approval": .object([
            "approval_id": .string(approval.approvalID), "kind": .string(approval.kind),
            "job_id": .string(approval.jobID), "developer": .string(approval.developer),
            "flight": optional(approval.flight), "topic_id": optional(approval.topicID),
            "title": .string(approval.title), "target": .string(approval.target),
            "remote": .string(approval.remote), "branch": .string(approval.branch),
            "commit": .string(approval.commit), "base": optional(approval.base),
            "checks_sha256": .string(approval.checksSHA256), "shown_at": .integer(approval.shownAt)
        ])])
    }

    private static func optional(_ text: String?) -> Self { text.map(Self.string) ?? .null }

    fileprivate func append(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .integer(let number): out += String(number)
        case .string(let text): Self.quote(text, to: &out)
        case .list(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.append(to: &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            // String의 `<`는 정규화한 순서라 쓰지 않는다.
            let sorted = fields.sorted { $0.key.unicodeScalars.lexicographicallyPrecedes($1.key.unicodeScalars) }
            for (index, field) in sorted.enumerated() {
                if index > 0 { out += "," }
                Self.quote(field.key, to: &out)
                out += ":"
                field.value.append(to: &out)
            }
            out += "}"
        }
    }

    private static func quote(_ text: String, to out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case ..<" ": out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}
