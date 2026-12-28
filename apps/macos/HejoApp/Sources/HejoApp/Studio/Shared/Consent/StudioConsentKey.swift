import CryptoKit
import Foundation
import Security

/// 승인 열쇠를 두는 곳. 시험은 소프트웨어 P-256 열쇠를 넣는다.
protocol StudioConsentKeyStore: Sendable {
    /// 만든 열쇠가 없으면 nil이다.
    func publicKey() throws -> P256.Signing.PublicKey?
    /// 이미 있으면 그대로 둔다.
    func create() throws
    func signature(for message: Data) throws -> P256.Signing.ECDSASignature
    func remove() throws
}

/// 이 맥의 보안 칩에 만든 승인 열쇠. 키체인에는 이 칩만 풀 수 있는 표현을 둔다.
/// 앱의 최종 버튼이나 입력칸에서 보낸 지시가 곧 확인이므로 금고 열쇠와 달리 서명할 때 사용자 인증을 다시 묻지 않는다.
struct StudioEnclaveKeyStore: StudioConsentKeyStore {
    private typealias Key = SecureEnclave.P256.Signing.PrivateKey
    private enum Failure: Error { case unavailable }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hejo.studio.consent",
         kSecAttrAccount as String: "signing",
         kSecAttrSynchronizable as String: false]
    }

    /// 이 칩이 풀지 못하는 표현은 없는 열쇠와 같다. 다시 등록하면 새 열쇠로 바뀐다.
    private func key() throws -> Key? {
        var query = item
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw Failure.unavailable }
        return try? Key(dataRepresentation: data)
    }

    func publicKey() throws -> P256.Signing.PublicKey? { try key()?.publicKey }

    func create() throws {
        guard try key() == nil else { return }
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil) else { throw Failure.unavailable }
        let key = try Key(accessControl: access)
        try remove()
        var added = item
        added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        added[kSecValueData as String] = key.dataRepresentation
        guard SecItemAdd(added as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
    }

    func signature(for message: Data) throws -> P256.Signing.ECDSASignature {
        guard let key = try key() else { throw Failure.unavailable }
        return try key.signature(for: message)
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}
