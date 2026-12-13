import CryptoKit
import Foundation
import Security

struct StudioAccount: Hashable {
    let serverID, profile, service: String

    var slot: String {
        let identity = "\(serverID.utf8.count):\(serverID)\(profile.utf8.count):\(profile)\(service)"
        return Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }
}

enum StudioAuthError: Error { case denied, storage }

@MainActor
protocol StudioKeyStore {
    func contains(_ account: StudioAccount) throws -> Bool
    func insert(_ data: Data, for account: StudioAccount) throws
    func delete(_ account: StudioAccount) throws
}

struct StudioServiceKeychain: StudioKeyStore {
    func contains(_ account: StudioAccount) throws -> Bool {
        let status = SecItemCopyMatching(query(account) as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StudioAuthError.storage }
        return status == errSecSuccess
    }
    private func query(_ account: StudioAccount) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "hejo.studio.service-keys",
         kSecAttrAccount as String: account.slot,
         kSecAttrSynchronizable as String: false]
    }

    func insert(_ data: Data, for account: StudioAccount) throws {
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard !data.isEmpty, SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw StudioAuthError.storage
        }
    }

    func delete(_ account: StudioAccount) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw StudioAuthError.storage }
    }
}

/// 전용 비영속 세션을 만들고 모든 자동화 경로를 잠근 뒤에만 로그인 창을 열 수 있다.
@MainActor
protocol StudioLoginSession: AnyObject {
    func lockEphemeralSession() throws
    func presentToUser(_ account: StudioAccount) throws
    var returnedByUser: Bool { get }
    var windowClosed: Bool { get }
    func verified(_ account: StudioAccount, scopes: Set<String>) -> Bool
    func closeAndDiscard()
}

@MainActor
final class StudioAuthorization {
    private struct Login {
        let id: UUID
        let account: StudioAccount
        let scopes: Set<String>
        let deadline: ContinuousClock.Instant
        let session: any StudioLoginSession
    }
    private var login: Login?
    private var timeout: Task<Void, Never>?
    private let store: any StudioKeyStore
    private let now: () -> ContinuousClock.Instant
    private let makeSession: (() -> any StudioLoginSession)?

    // 실제 EGO 격리 및 서비스 검증이 확인되기 전에는 권한 등록 경로를 닫는다.
    init(store: any StudioKeyStore = StudioServiceKeychain(),
         now: @escaping () -> ContinuousClock.Instant = { .now },
         makeSession: (() -> any StudioLoginSession)? = nil) {
        self.store = store
        self.now = now
        self.makeSession = makeSession
    }

    var supportsEGO: Bool { makeSession != nil }
    func hasKey(_ account: StudioAccount) throws -> Bool { try store.contains(account) }

    func begin(_ account: StudioAccount, scopes: Set<String>) throws -> UUID {
        guard login == nil, let makeSession, !scopes.isEmpty else { throw StudioAuthError.denied }
        let session = makeSession()
        let id = UUID()
        login = Login(id: id, account: account, scopes: scopes, deadline: now() + .seconds(180), session: session)
        do {
            try session.lockEphemeralSession()
            try session.presentToUser(account)
        } catch {
            cancel()
            throw StudioAuthError.denied
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            if self?.login?.id == id { self?.cancel() }
        }
        return id
    }

    func finish(_ id: UUID, account: StudioAccount, scopes: Set<String>) throws {
        guard let login, login.id == id else { throw StudioAuthError.denied }
        defer { cancel() }
        guard login.account == account, login.scopes == scopes, now() < login.deadline,
              login.session.returnedByUser, login.session.windowClosed,
              login.session.verified(account, scopes: scopes) else { throw StudioAuthError.denied }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        login?.session.closeAndDiscard()
        login = nil
    }

    func save(_ key: String, account: StudioAccount) throws {
        guard login == nil, !key.isEmpty else { throw StudioAuthError.denied }
        try store.insert(Data(key.utf8), for: account)
    }

    func revoke(_ account: StudioAccount) throws {
        if login?.account == account { cancel() }
        try store.delete(account)
    }
}
