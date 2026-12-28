import CryptoKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 소프트웨어 P-256 승인 열쇠. 실제 보안 칩과 키체인을 쓰지 않고, 서명한 횟수를 센다.
final class SoftwareConsentKeys: StudioConsentKeyStore, @unchecked Sendable {
    enum Failure: Error { case noKey }
    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey?
    private var created = 0, signed = 0

    init(registered: Bool = false) { if registered { key = P256.Signing.PrivateKey() } }

    var creations: Int { lock.withLock { created } }
    var signatures: Int { lock.withLock { signed } }

    func publicKey() throws -> P256.Signing.PublicKey? { lock.withLock { key?.publicKey } }
    func create() throws {
        lock.withLock {
            guard key == nil else { return }
            key = P256.Signing.PrivateKey()
            created += 1
        }
    }
    func signature(for message: Data) throws -> P256.Signing.ECDSASignature {
        try lock.withLock {
            guard let key else { throw Failure.noKey }
            signed += 1
            return try key.signature(for: message)
        }
    }
    func remove() throws { lock.withLock { key = nil } }
}

enum ConsentFixtures {
    static let nonce = String(repeating: "e", count: 64)
    static let expires = 1_767_225_660

    static func others(_ count: Int) -> [String] { (0..<count).map { String(format: "%064x", $0 + 1) } }

    /// 아이폰의 등록 값. 열쇠는 P-256의 기준점(SEC 2)이다.
    static func phoneValue(key: String = "BGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfU=",
                           id: String = "Y3JlZF9leGFtcGxlXzE", origin: String = "https://hejo.example.com") -> String {
        "HEJO-passkey-v1 \(key) \(id) \(origin)"
    }

    /// `devices`는 맥, `phones`는 아이폰의 지문이다.
    static func ticketJSON(devices: [String], phones: [String] = [], uid: Int = 501, gid: Int = 20) -> String {
        let items = devices.map { #"{"id":"\#($0)","kind":"mac"}"# } + phones.map {
            #"{"id":"\#($0)","kind":"passkey","credential_id":"Y3JlZF9leGFtcGxlXzE","origin":"https://hejo.example.com"}"#
        }
        return #"{"nonce":"\#(nonce)","expires":\#(expires),"devices":[\#(items.joined(separator: ","))],"uid":\#(uid),"gid":\#(gid)}"#
    }

    static func ticket(devices: [String] = [], phones: [String] = [], uid: Int = 501, gid: Int = 20) throws -> StudioConsentTicket {
        let text = ticketJSON(devices: devices, phones: phones, uid: uid, gid: gid)
        return try JSONDecoder().decode(StudioConsentTicket.self, from: Data(text.utf8))
    }

    static var repository: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { root.deleteLastPathComponent() }
        return root
    }

    /// 계약 예시(`docs/api-examples/plugin`)의 응답.
    static func example(_ name: String) throws -> (status: Int, response: [String: Any]) {
        let file = repository.appendingPathComponent("docs/api-examples/plugin/\(name).json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return (try #require(object["status"] as? Int), try #require(object["response"] as? [String: Any]))
    }

    static func text(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// 서명이 이 공개키로 지문과 번호에 서명한 것인지 확인한다(서버와 같은 글).
    static func verifies(_ consent: [String: Any], digest: String, key: P256.Signing.PublicKey) throws -> Bool {
        #expect(Set(consent.keys) == ["device", "nonce", "expires", "signature"])
        let device = try #require(consent["device"] as? String), encoded = try #require(consent["signature"] as? String)
        #expect(device == SHA256.hash(data: key.x963Representation).map { String(format: "%02x", $0) }.joined())
        #expect(consent["nonce"] as? String == nonce && consent["expires"] as? Int == expires)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try #require(Data(base64Encoded: encoded)))
        return key.isValidSignature(signature, for: Data(StudioConsent.text(device: device, digest: digest, nonce: nonce,
                                                                            expires: expires).utf8))
    }
}

extension PetScriptedServer {
    /// `/studio/consent`에 이 기기들을 등록된 것으로 답한다. 나중에 부른 것이 이긴다.
    func registerDevices(_ devices: [String], phones: [String] = [], uid: Int = 501, gid: Int = 20) {
        let body = ConsentFixtures.ticketJSON(devices: devices, phones: phones, uid: uid, gid: gid)
        override { $0.method == "POST" && $0.path.hasSuffix("/studio/consent") ? (200, body) : nil }
    }

    /// 번호 받기를 뺀 요청. 부여·연결·푸시 승인이 나갔는지 본다.
    var changes: [PetRecordedRequest] { requests.filter { !$0.path.hasSuffix("/studio/consent") } }
}
