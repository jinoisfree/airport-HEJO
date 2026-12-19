import CryptoKit
import Foundation
import HejoCore
import LocalAuthentication
import Security

struct VaultDeviceKey: Equatable, Sendable {
    let fingerprint: String
    let publicKey: String
}

protocol VaultSigner: Sendable {
    func signV2(_ challenge: VaultChallengeV2, decision: String) async throws -> String
    func currentKey() async throws -> VaultDeviceKey?
    func createKey() async throws -> VaultDeviceKey
    func sign(_ challenge: VaultChallenge, decision: String) async throws -> String
}

extension VaultSigner {
    func signV2(_ challenge: VaultChallengeV2, decision: String) async throws -> String {
        throw VaultSigningError.invalidChallenge
    }
}

enum VaultSigningError: Error, Equatable {
    case unavailable, invalidChallenge, confirmationFailed
}

protocol VaultSigningStorage: Sendable {
    func read() throws -> Data?
    mutating func insertNewKey() throws -> Data
    func publicKey(for reference: Data) throws -> P256.Signing.PublicKey
    func confirmAndSign(_ message: Data, using reference: Data, reason: String) throws -> P256.Signing.ECDSASignature
}

protocol VaultRegistrationSigner: Sendable {
    func signRegistration(nonce: String, fingerprint: String) async throws -> String
    func signEnrollment(nonce: String, fingerprint: String) async throws -> String
}

actor VaultDeviceSigner: VaultSigner, VaultRegistrationSigner {
    private var storage: any VaultSigningStorage
    private let now: @Sendable () -> Int

    init(storage: any VaultSigningStorage = VaultEnclaveStorage(),
         now: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }) {
        self.storage = storage
        self.now = now
    }

    private func describe(_ reference: Data) throws -> VaultDeviceKey {
        let data = try storage.publicKey(for: reference).x963Representation
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return VaultDeviceKey(fingerprint: digest, publicKey: data.base64EncodedString())
    }

    func currentKey() throws -> VaultDeviceKey? {
        try storage.read().map(describe)
    }

    func createKey() throws -> VaultDeviceKey {
        if let existing = try currentKey() { return existing }
        let reference = try storage.insertNewKey()
        return try describe(reference)
    }

    func signRegistration(nonce: String, fingerprint: String) throws -> String {
        try signDeviceCode(nonce: nonce, fingerprint: fingerprint, enrolling: false)
    }

    func signEnrollment(nonce: String, fingerprint: String) throws -> String {
        try signDeviceCode(nonce: nonce, fingerprint: fingerprint, enrolling: true)
    }

    static func validDeviceCode(_ nonce: String) -> Bool {
        nonce.utf8.count == 64 && nonce.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func signDeviceCode(nonce: String, fingerprint: String, enrolling: Bool) throws -> String {
        try Task.checkCancellation()
        guard Self.validDeviceCode(nonce),
              let reference = try storage.read(), try describe(reference).fingerprint == fingerprint else {
            throw VaultSigningError.invalidChallenge
        }
        let domain = enrolling ? "HEJO-Vault-device-enroll-v1" : "HEJO-Vault-device-check-v1"
        let message = Data("\(domain)\n\(fingerprint)\n\(nonce)".utf8)
        let reason = enrolling
            ? "HEJO 서버에 이 Mac을 금고 승인 기기로 등록하기 위해 서명합니다."
            : "HEJO 서버에서 이 Mac의 금고 승인 기기 등록 상태를 확인합니다."
        let signature = try storage.confirmAndSign(message, using: reference, reason: reason)
        try Task.checkCancellation()
        return signature.derRepresentation.base64EncodedString()
    }

    /// 승인 서명은 잠금 해제, 카드 입력 허용, 표시 가능한 결제 실행에만 만든다. 입력(fill) 요청은 이 기기에서 승인하지 않는다.
    static func approvable(_ challenge: VaultChallengeV2) -> Bool {
        challenge.action == "vault.unlock" || challenge.action == "vault.consent"
            || (challenge.action == "payment.use" && challenge["operation"] == "execute"
                && challenge.paymentSummary != nil)
    }

    static func consentReason(origin: String, label: String) -> String {
        "\(origin)에 '\(label)' 카드 입력 허용"
    }

    func signV2(_ challenge: VaultChallengeV2, decision: String) async throws -> String {
        try Task.checkCancellation()
        let message = try challenge.signingData(decision: decision)
        let start = now()
        guard challenge.expires > start, challenge.expires <= start + 60,
              Self.approvable(challenge) || decision == "deny",
              let reference = try storage.read(), try describe(reference).fingerprint == challenge.device else {
            throw VaultSigningError.invalidChallenge
        }
        let reason: String
        if let target = challenge.consentTarget {
            // 인증 창에 사이트와 카드 이름만 보인다. 카드 번호 등 비밀은 이 요청에 없다.
            reason = decision == "approve"
                ? Self.consentReason(origin: target.origin, label: target.label)
                : "\(target.origin)에 '\(target.label)' 카드 입력 거절"
        } else if decision == "approve", challenge.action == "payment.use", let summary = challenge.paymentSummary {
            // 인증 창에 사용자가 승인하는 거래 조건을 그대로 보인다.
            reason = "HEJO · " + challenge.profile + " · 결제 승인\n" + summary
        } else {
            let verb = decision == "approve" ? "잠금 해제 승인" : "요청 거절"
            reason = "HEJO · " + challenge.profile + " · " + challenge.manager + " · " + verb
        }
        let signature = try storage.confirmAndSign(message, using: reference, reason: reason)
        try Task.checkCancellation()
        guard now() < challenge.expires else { throw VaultSigningError.invalidChallenge }
        return signature.derRepresentation.base64EncodedString()
    }

    func sign(_ challenge: VaultChallenge, decision: String) throws -> String {
        try Task.checkCancellation()
        let message = try challenge.signingData(decision: decision)
        let start = now()
        guard challenge.expires > start, challenge.expires <= start + 60,
              let reference = try storage.read(),
              try describe(reference).fingerprint == challenge.device else {
            throw VaultSigningError.invalidChallenge
        }
        let action = decision == "approve" ? "승인" : "거절"
        let reason = "HEJO에서 \(challenge.profile) 직원의 \(challenge.manager) 잠금 요청을 \(action)합니다."
        let signature = try storage.confirmAndSign(message, using: reference, reason: reason)
        try Task.checkCancellation()
        guard now() < challenge.expires else { throw VaultSigningError.invalidChallenge }
        return signature.derRepresentation.base64EncodedString()
    }
}

private struct VaultEnclaveStorage: VaultSigningStorage {
    private typealias Key = SecureEnclave.P256.Signing.PrivateKey

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hejo.vault.device",
         kSecAttrAccount as String: "signing",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Data? {
        guard SecureEnclave.isAvailable else { throw VaultSigningError.unavailable }
        var item = query
        item[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw VaultSigningError.unavailable }
        return data
    }

    func insertNewKey() throws -> Data {
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil
        ), let key = try? Key(accessControl: access) else { throw VaultSigningError.unavailable }
        // Secure Enclave가 감싼 참조만 저장한다. 동시 생성으로 충돌해도 기존 값을 바꾸지 않는다.
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = key.dataRepresentation
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw VaultSigningError.unavailable }
        return key.dataRepresentation
    }

    func publicKey(for reference: Data) throws -> P256.Signing.PublicKey {
        guard let key = try? Key(dataRepresentation: reference) else { throw VaultSigningError.unavailable }
        return key.publicKey
    }

    func confirmAndSign(_ message: Data, using reference: Data, reason: String) throws -> P256.Signing.ECDSASignature {
        let context = LAContext()
        defer { context.invalidate() }
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedReason = reason
        do {
            let key = try Key(dataRepresentation: reference, authenticationContext: context)
            return try key.signature(for: message)
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            throw CancellationError()
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == Int(errSecUserCanceled) {
            throw CancellationError()
        } catch {
            throw VaultSigningError.confirmationFailed
        }
    }
}
