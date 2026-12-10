// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// 시험용 메모리 주소 저장소(디스크 없음). 저장 횟수도 센다.
private final class MemoryAddressStore: ConnectionAddressStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    private var saves = 0
    init(_ initial: String? = nil) { value = initial }
    func load() -> String? { lock.withLock { value } }
    func save(_ address: String) { lock.withLock { value = address; saves += 1 } }
    var saveCount: Int { lock.withLock { saves } }
}

/// 받은 주소마다 서로 다른 메모리 인증 정보 저장소를 만들어 주는 대역(`host[:port]` 기준).
private final class PerAddressStores: @unchecked Sendable {
    private let lock = NSLock()
    private var stores: [String: InMemoryCredentialStore] = [:]
    private(set) var requested: [String] = []

    func store(for target: ConnectionTarget) -> InMemoryCredentialStore {
        lock.withLock {
            requested.append(target.displayAddress)
            if let existing = stores[target.displayAddress] { return existing }
            let created = InMemoryCredentialStore()
            stores[target.displayAddress] = created
            return created
        }
    }
    func existing(_ address: String) -> InMemoryCredentialStore? { lock.withLock { stores[address] } }
}

/// 세는 상자(@Sendable 클로저에서 호출 횟수를 센다).
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

private let defaultAddress = "http://127.0.0.1:9119"
private let addressA = "https://a.example.test:8443"
private let addressB = "https://b.example.test:8443"

private func makeProvider(
    stored: String? = nil, stores: PerAddressStores = PerAddressStores()
) -> (ConnectorProvider, MemoryAddressStore, PerAddressStores) {
    let addressStore = MemoryAddressStore(stored)
    let provider = ConnectorProvider(addressStore: addressStore, credentialStoreFor: { stores.store(for: $0) })
    return (provider, addressStore, stores)
}

@Suite struct ConnectionAddressTests {
    // 규칙: 서버 주소는 UserDefaults(자격이 아닌 설정)에 정해진 키로 저장·읽힌다. 키 이름은 패키징 검증이 쓰므로 바뀌면 안 된다.
    @Test func userDefaultsStoreRoundTrips() throws {
        let suite = "hejo.test.address.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsAddressStore(defaults: defaults)

        #expect(UserDefaultsAddressStore.key == "hejo.connection.address")
        #expect(store.load() == nil)
        store.save(addressA)
        #expect(store.load() == addressA)
        #expect(defaults.string(forKey: "hejo.connection.address") == addressA)
    }

    // 규칙: 저장된 올바른 주소로 시작한다.
    @Test func startsWithValidStoredAddress() {
        let (provider, _, _) = makeProvider(stored: addressA)
        #expect(provider.currentAddress == addressA)
        #expect(provider.connector().baseURL.absoluteString == addressA)
    }

    // 규칙: 저장값이 없거나 규칙에 맞지 않으면(직접 고친 설정) 기본 주소 `http://127.0.0.1:9119`로 시작한다.
    @Test func fallsBackToDefaultWhenMissingOrInvalid() {
        #expect(makeProvider(stored: nil).0.currentAddress == defaultAddress)
        #expect(makeProvider(stored: "http://example.test:9119").0.currentAddress == defaultAddress) // 비루프백 http
        #expect(makeProvider(stored: "").0.currentAddress == defaultAddress)
        #expect(makeProvider(stored: "https://example.test/path").0.currentAddress == defaultAddress)
    }

    // 규칙: 비루프백 `http://`는 거부하고(invalidAddress) 지금 주소도 저장값도 바꾸지 않는다.
    @Test func changeRejectsNonLoopbackHTTPWithoutSideEffects() {
        let (provider, addressStore, _) = makeProvider(stored: addressA)
        #expect(throws: HejoError.self) { try provider.change(to: "http://example.test:9119") }
        do {
            _ = try provider.change(to: "http://example.test:9119")
            Issue.record("거부되어야 한다")
        } catch HejoError.invalidAddress {
            // 기대한 오류
        } catch {
            Issue.record("invalidAddress가 아닌 오류: \(error)")
        }
        #expect(provider.currentAddress == addressA)
        #expect(addressStore.load() == addressA)
        #expect(addressStore.saveCount == 0)
    }

    // 규칙: 올바른 주소는 정규화한 `baseURL.absoluteString`으로 저장하고 현재 주소와 새 커넥터에 반영한다.
    @Test func changeStoresNormalizedAddress() throws {
        let (provider, addressStore, _) = makeProvider()
        let connector = try provider.change(to: "  HTTPS://B.Example.Test:8443/  ")
        #expect(addressStore.load() == addressB)
        #expect(provider.currentAddress == addressB)
        #expect(connector.baseURL.absoluteString == addressB)
        // 스킴을 생략한 루프백은 http로 본다.
        _ = try provider.change(to: "localhost:9119")
        #expect(addressStore.load() == "http://localhost:9119")
    }

    // 규칙: 인증 정보 저장소는 주소마다 따로 만든다 — 주소 A의 세션 쿠키가 주소 B에서 보이거나 전송되면 안 된다.
    @Test func credentialStoresAreSeparatePerAddress() throws {
        let (provider, _, stores) = makeProvider(stored: addressA)
        _ = provider.connector()
        let storeA = try #require(stores.existing("a.example.test:8443"))
        try storeA.save(.sessionCookie("hejo_session=fake-for-test"))

        _ = try provider.change(to: addressB)
        let storeB = try #require(stores.existing("b.example.test:8443"))
        #expect(storeB !== storeA)
        #expect(try storeB.load() == nil)
        #expect(try storeA.load() == .sessionCookie("hejo_session=fake-for-test"))
        #expect(stores.requested.contains("a.example.test:8443") && stores.requested.contains("b.example.test:8443"))
    }

    // 규칙: 키체인 계정 이름은 `hermes-connection@호스트[:포트]`이고 호스트·포트가 다르면 다르다(서버 간 자격 섞임 방지).
    @Test func keychainAccountIsPerHostAndPort() throws {
        func account(_ raw: String) throws -> String { ConnectorProvider.keychainAccount(for: try ConnectionTarget(parsing: raw)) }
        #expect(try account("https://a.example.test:8443") == "hermes-connection@a.example.test:8443")
        #expect(try account("https://a.example.test") == "hermes-connection@a.example.test")
        #expect(try account("http://127.0.0.1:9119") == "hermes-connection@127.0.0.1:9119")
        let all = try [
            account("https://a.example.test:8443"), account("https://b.example.test:8443"),
            account("https://a.example.test:9443"), account("https://a.example.test"),
        ]
        #expect(Set(all).count == all.count)
    }

    // 규칙: 규칙에 맞지 않는 주소는 연결을 시도하지 않고 오류 문구를 돌려주며, 연결 상태(phase)를 바꾸지 않는다.
    @MainActor @Test func modelRejectsInvalidAddressWithoutConnecting() async {
        let connects = Counter()
        let changes = Counter()
        let model = TerminalModel(dependencies: TerminalDependencies(
            connect: { connects.bump(); fatalError("시험에서 연결하지 않는다") },
            login: { _, _, _ in fatalError("시험에서 로그인하지 않는다") },
            currentAddress: { defaultAddress },
            changeAddress: { raw in
                changes.bump()
                _ = try ConnectionTarget(parsing: raw)   // 실제 규칙으로 검증한다.
                fatalError("시험에서 연결하지 않는다")
            }))
        let before = model.phase

        let message = await model.changeAddress("http://example.test:9119")
        #expect(message?.isEmpty == false)
        #expect(model.phase == before)
        #expect(connects.value == 0)
        #expect(changes.value == 1)
        #expect(model.currentAddress == defaultAddress)
    }

    // 규칙: AppDelegate가 쓸 실제 구성(UserDefaults 주소 + 주소별 키체인 항목)이 컴파일된다. 만들기만 하고 키체인·네트워크는 건드리지 않는다.
    @MainActor @Test func productionWiringCompiles() {
        let dependencies = TerminalDependencies(connections: ConnectorProvider(
            addressStore: UserDefaultsAddressStore(),
            credentialStoreFor: { KeychainCredentialStore(account: ConnectorProvider.keychainAccount(for: $0)) }))
        _ = TerminalModel(dependencies: dependencies)
    }
}
