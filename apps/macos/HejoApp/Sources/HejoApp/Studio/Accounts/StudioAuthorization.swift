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

/// EGO handOff는 제어권 위임만 나타낸다. 격리는 전용 중계가 별도로 확인해야 한다.
enum StudioLoginProtection: CaseIterable {
    case ephemeralSession, userControl, navigationBlocked, captureBlocked, domBlocked
    case cdpBlocked, inputBlocked, recordingBlocked, otherTasksBlocked
}

@MainActor
protocol StudioLoginSession: AnyObject {
    /// 잠금 이후 계속 유지된 보호만 보고한다. 확인할 수 없는 항목은 제외한다.
    var sustainedProtections: Set<StudioLoginProtection> { get }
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

        @MainActor func protected(at instant: ContinuousClock.Instant) -> Bool {
            instant < deadline && session.sustainedProtections.isSuperset(of: StudioLoginProtection.allCases)
        }
    }
    private var login: Login?
    private var verifying = false
    private var closing = false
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
    private var idle: Bool { login == nil && !verifying && !closing }
    func hasKey(_ account: StudioAccount) throws -> Bool {
        guard idle else { throw StudioAuthError.denied }
        return try store.contains(account)
    }

    func begin(_ account: StudioAccount, scopes: Set<String>) throws -> UUID {
        guard idle, let makeSession, !scopes.isEmpty else { throw StudioAuthError.denied }
        let session = makeSession()
        let id = UUID()
        let attempt = Login(id: id, account: account, scopes: scopes, deadline: now() + .seconds(180), session: session)
        login = attempt
        do {
            try session.lockEphemeralSession()
            guard attempt.protected(at: now()), login?.id == id else { throw StudioAuthError.denied }
            try session.presentToUser(account)
            guard attempt.protected(at: now()), login?.id == id else { throw StudioAuthError.denied }
        } catch {
            cancel(id)
            throw StudioAuthError.denied
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(until: attempt.deadline, clock: .continuous) } catch { return }
            if self?.login?.id == id { self?.cancel() }
        }
        return id
    }

    /// 중계의 보호 상태와 반환 신호만 확인한다. 브라우저 화면이나 입력은 요청하지 않는다.
    func checkpoint(_ id: UUID) throws -> Bool {
        guard let attempt = login, attempt.id == id else { throw StudioAuthError.denied }
        guard attempt.protected(at: now()), login?.id == id else {
            cancel(id)
            throw StudioAuthError.denied
        }
        let ready = attempt.session.returnedByUser && attempt.session.windowClosed
        guard attempt.protected(at: now()), login?.id == id else {
            cancel(id)
            throw StudioAuthError.denied
        }
        return ready
    }

    func finish(_ id: UUID, account: StudioAccount, scopes: Set<String>) throws {
        guard !verifying, let login, login.id == id else { throw StudioAuthError.denied }
        verifying = true
        defer { cancel(id); verifying = false }
        guard login.account == account, login.scopes == scopes, try checkpoint(id),
              login.session.verified(account, scopes: scopes),
              try checkpoint(id) else { throw StudioAuthError.denied }
    }

    func cancel(_ id: UUID? = nil) {
        guard let current = login, id == nil || current.id == id else { return }
        closing = true
        defer { closing = false }
        timeout?.cancel()
        timeout = nil
        login = nil
        current.session.closeAndDiscard()
    }

    func save(_ key: String, account: StudioAccount) throws {
        guard idle, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StudioAuthError.denied }
        try store.insert(Data(key.utf8), for: account)
    }

    func revoke(_ account: StudioAccount) throws {
        if login?.account == account { cancel() }
        guard idle else { throw StudioAuthError.denied }
        try store.delete(account)
    }
}
