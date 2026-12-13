import Foundation
import Security

/// 인증 정보 저장소. 실제 구현은 macOS 키체인(`KeychainCredentialStore`)뿐이다.
/// 사용자 기본값 저장소·파일·로그에는 인증 정보를 쓰지 않는다(ARCHITECTURE 4절).
public protocol CredentialStore: Sendable {
    func load() throws -> HermesCredential?
    func save(_ credential: HermesCredential) throws
    func delete() throws
}

/// 시험·미리보기용 메모리 저장소. 디스크에 아무것도 쓰지 않는다.
public final class InMemoryCredentialStore: CredentialStore {
    private let box: LockedBox<HermesCredential?>

    public init(_ initial: HermesCredential? = nil) {
        box = LockedBox(initial)
    }

    public func load() throws -> HermesCredential? { box.withLock { $0 } }
    public func save(_ credential: HermesCredential) throws { box.withLock { $0 = credential } }
    public func delete() throws { box.withLock { $0 = nil } }
}

/// macOS 키체인(일반 암호 항목) 저장소. 서비스·계정 이름은 개인 식별자 없는 상수다.
/// 시험에서는 호출하지 않는다(프로토콜 대역으로 다른 코드를 시험한다).
public struct KeychainCredentialStore: CredentialStore {
    public static let defaultService = "hejo.app.credentials"
    public static let defaultAccount = "hermes-connection"

    private let service: String
    private let account: String

    public init(service: String = KeychainCredentialStore.defaultService, account: String = KeychainCredentialStore.defaultAccount) {
        self.service = service
        self.account = account
    }

    /// 항목을 찾는 기본 질의(비밀 값은 들어 있지 않다).
    func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    public func load() throws -> HermesCredential? {
        var query = baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw HejoError.credentialStore("키체인 읽기 실패(\(status))")
        }
        do {
            return try JSONDecoder().decode(HermesCredential.self, from: data)
        } catch {
            // 옛 루프백 모드의 세션 토큰 항목(계약 1.2절에서 없어진 방식)은 쓸 수 없는 인증 정보다: 없는 것으로 보고 다시 로그인하게 한다.
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["sessionToken"] != nil {
                return nil
            }
            throw HejoError.credentialStore("키체인 항목을 해석하지 못했다")
        }
    }

    public func save(_ credential: HermesCredential) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(credential)
        } catch {
            throw HejoError.credentialStore("인증 정보를 직렬화하지 못했다")
        }
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery() as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery()
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw HejoError.credentialStore("키체인 저장 실패(\(status))")
        }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw HejoError.credentialStore("키체인 삭제 실패(\(status))")
        }
    }
}
