import CryptoKit
import Foundation
import Security

struct AgentPhotoScope {
    let serverID: String
    let profile: String

    var context: Data {
        Data("hejo.photo.v1:\(serverID.utf8.count):\(serverID)\(profile)".utf8)
    }

    var account: String { Data(SHA256.hash(data: context)).base64EncodedString() }
}

protocol AgentPhotoKeys: Sendable {
    func read(account: String) async throws -> Data?
    func insert(_ key: Data, account: String) async throws
}

struct AgentPhotoKeychain: AgentPhotoKeys {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hejo.agent-photo",
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func read(account: String) async throws -> Data? {
        var item = query(account)
        item[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw PhotoFailure.keychain }
        return data
    }

    func insert(_ key: Data, account: String) async throws {
        var item = query(account)
        item[kSecValueData as String] = key
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw PhotoFailure.keychain }
    }
}

struct AgentPhotoCrypto {
    let access: Data
    private let encryption: SymmetricKey
    private let context: Data

    init(root: Data, scope: AgentPhotoScope) throws {
        guard root.count == 32 else { throw PhotoFailure.keychain }
        func derive(_ purpose: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: root),
                                   salt: scope.context, info: Data(purpose.utf8), outputByteCount: 32)
        }
        access = derive("access").withUnsafeBytes { Data($0) }
        encryption = derive("encryption")
        context = scope.context
    }

    static func resolve(scope: AgentPhotoScope, keys: any AgentPhotoKeys, create: Bool) async throws -> Self? {
        do {
            if let root = try await keys.read(account: scope.account) {
                return try Self(root: root, scope: scope)
            }
            guard create else { return nil }
            let root = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try await keys.insert(root, account: scope.account)
            return try Self(root: root, scope: scope)
        } catch {
            throw PhotoFailure.keychain
        }
    }

    func seal(_ data: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: encryption, authenticating: context).combined,
              combined.count <= 512 * 1024 else { throw PhotoFailure.image }
        return combined
    }

    func open(_ combined: Data) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: combined),
                                    using: encryption, authenticating: context)
        } catch {
            throw PhotoFailure.integrity
        }
    }
}
