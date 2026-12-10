// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 서버 주소 저장소. 주소는 자격이 아니므로 UserDefaults에 둔다(계약 1.8절). 비밀번호·쿠키는 여기에 쓰지 않는다.
protocol ConnectionAddressStore: Sendable {
    func load() -> String?
    func save(_ address: String)
}

struct UserDefaultsAddressStore: ConnectionAddressStore, @unchecked Sendable {
    static let key = "hejo.connection.address"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> String? { defaults.string(forKey: Self.key) }
    func save(_ address: String) { defaults.set(address, forKey: Self.key) }
}

/// 지금 연결할 주소와 그 주소의 커넥터를 들고 있다. 주소를 바꾸면 검증(비루프백은 https만)·저장 뒤 새 커넥터를 준다.
/// 인증 정보 저장소는 **주소마다** 따로 만든다: 다른 서버로 옮겨도 이전 서버의 세션 쿠키가 새 서버로 전송되지 않게 한다.
final class ConnectorProvider: @unchecked Sendable {
    private let lock = NSLock()
    private var target: ConnectionTarget
    private let addressStore: any ConnectionAddressStore
    private let transport: any HTTPTransport
    private let credentialStoreFor: @Sendable (ConnectionTarget) -> any CredentialStore

    init(
        addressStore: any ConnectionAddressStore,
        transport: any HTTPTransport = URLSessionTransport(),
        credentialStoreFor: @escaping @Sendable (ConnectionTarget) -> any CredentialStore
    ) {
        self.addressStore = addressStore
        self.transport = transport
        self.credentialStoreFor = credentialStoreFor
        // 저장된 값이 없거나 규칙에 맞지 않으면(직접 고친 설정 등) 기본 주소로 시작한다.
        self.target = addressStore.load().flatMap { try? ConnectionTarget(parsing: $0) } ?? .default
    }

    /// 지금 주소(스킴 포함). 화면의 입력칸 초기값.
    var currentAddress: String {
        lock.lock(); defer { lock.unlock() }
        return target.baseURL.absoluteString
    }

    func connector() -> HejoConnector {
        lock.lock(); defer { lock.unlock() }
        return makeConnector(target)
    }

    /// 새 주소를 검증·저장하고 그 주소의 커넥터를 돌려준다. 규칙에 맞지 않으면 아무것도 바꾸지 않고 던진다.
    func change(to raw: String) throws -> HejoConnector {
        let newTarget = try ConnectionTarget(parsing: raw)
        lock.lock(); defer { lock.unlock() }
        target = newTarget
        addressStore.save(newTarget.baseURL.absoluteString)
        return makeConnector(newTarget)
    }

    private func makeConnector(_ target: ConnectionTarget) -> HejoConnector {
        HejoConnector(target: target, transport: transport, credentialStore: credentialStoreFor(target))
    }

    /// 주소별 키체인 항목 이름. 서비스 이름은 개인 식별자가 없는 상수(`KeychainCredentialStore`)다.
    static func keychainAccount(for target: ConnectionTarget) -> String {
        "hermes-connection@\(target.displayAddress)"
    }
}
