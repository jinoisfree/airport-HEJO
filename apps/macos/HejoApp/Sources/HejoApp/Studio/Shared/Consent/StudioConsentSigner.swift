import CryptoKit
import Foundation
import HejoCore

/// 승인에 쓰는 기기 하나. id(지문)는 공개키 x963 65바이트의 SHA-256, publicKey는 그 바이트의 표준 base64다.
struct StudioDevice: Equatable, Sendable {
    let id, publicKey: String

    static func isFingerprint(_ text: String) -> Bool { text.wholeMatch(of: /[a-f0-9]{64}/) != nil }

    private static func fingerprint(_ key: Data) -> String {
        SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
    }

    /// 서버 등록부가 받는 모양이고 지문이 그 공개키에서 나온 값이다.
    var isValid: Bool {
        guard let key = Data(base64Encoded: publicKey), key.base64EncodedString() == publicKey, key.count == 65,
              (try? P256.Signing.PublicKey(x963Representation: key)) != nil else { return false }
        return id == Self.fingerprint(key)
    }
}

extension StudioDevice {
    init(_ key: P256.Signing.PublicKey) {
        let bytes = key.x963Representation
        self.init(id: Self.fingerprint(bytes), publicKey: bytes.base64EncodedString())
    }
}

/// 이 맥의 서명을 서버가 받는지.
enum StudioEnrollment: Equatable, Sendable {
    case ready, notRegistered
    /// 서버는 한도를 넘으면 목록에 있는 기기의 서명도 모두 거절한다.
    case tooManyDevices

    init(device: StudioDevice?, ticket: StudioConsentTicket) {
        if ticket.devices.count > StudioDeviceRegistry.limit {
            self = .tooManyDevices
        } else {
            self = ticket.devices.contains { $0.id == device?.id } ? .ready : .notRegistered
        }
    }

    /// 승인할 수 없는 까닭. ready면 nil이다.
    var reason: String? {
        switch self {
        case .ready: nil
        case .notRegistered: "이 Mac이 승인 기기로 등록되지 않았어요. 처음 한 번 등록하면 여기서 승인할 수 있어요."
        case .tooManyDevices:
            "등록된 기기가 \(StudioDeviceRegistry.limit)대를 넘어 서버가 어느 기기의 승인도 받지 않아요. 쓰지 않는 기기를 해제해 주세요."
        }
    }
}

enum StudioConsentError: Error, Equatable {
    /// 승인 열쇠를 다루지 않는 앱 구성이다.
    case unavailable
    /// 이 맥의 서명을 서버가 받지 않는다. 변경은 보내지 않았다.
    case notEnrolled(StudioEnrollment)
    /// 확인하는 사이 대상이나 서버가 바뀌었다.
    case changed
}

/// 이 맥의 승인 열쇠로 서명한다. `proof`는 부여·연결·푸시의 최종 버튼과 말로 지시한 푸시(`ApprovalSigning`)에서만 부른다.
actor StudioConsentSigner {
    private let keys: any StudioConsentKeyStore

    init(keys: any StudioConsentKeyStore) { self.keys = keys }

    func device() throws -> StudioDevice? { try keys.publicKey().map(StudioDevice.init) }
    func createKey() throws { try keys.create() }
    func removeKey() throws { try keys.remove() }

    /// 화면에 보인 값(body)의 서명. 서버가 이 맥의 서명을 받지 않으면 서명하지 않는다.
    func proof(_ operation: StudioConsent.Operation, profile: String, body: StudioConsent.Body,
               server: PluginClient) async throws -> StudioConsentProof {
        let digest = StudioConsent.digest(profile: profile, operation: operation, body: body)
        let ticket = try await server.studioConsent()
        let device = try device(), enrollment = StudioEnrollment(device: device, ticket: ticket)
        guard enrollment == .ready, let device else { throw StudioConsentError.notEnrolled(enrollment) }
        let text = StudioConsent.text(device: device.id, digest: digest, nonce: ticket.nonce, expires: ticket.expires)
        let signature = try keys.signature(for: Data(text.utf8)).derRepresentation.base64EncodedString()
        return StudioConsentProof(device: device.id, nonce: ticket.nonce, expires: ticket.expires, signature: signature)
    }
}
