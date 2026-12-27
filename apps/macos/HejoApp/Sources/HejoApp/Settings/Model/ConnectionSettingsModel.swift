// HEJO v1 7단계 신규(갈래 S). 연결 탭(S6–S9): 서버 목록·전환·상태·로그아웃. 서버 목록은 주소뿐이고 인증 정보는 키체인에만 있다.
import Foundation
import HejoCore

/// 연결 전환·해제. `App/`가 `ConnectorProvider`·터미널 연결에 잇는 어댑터를 넘긴다.
@MainActor
protocol ConnectionSwitching: AnyObject {
    /// 사용 중 서버 주소(스킴 포함).
    var currentAddress: String { get }
    /// 기존 연결을 끝내고 새 주소로 연결한다(`/api/status`·로그인 흐름). 주소가 규칙에 맞지 않으면 던진다.
    func switchServer(to address: String) async throws
    /// 지금 연결을 끊는다(로그아웃 뒤).
    func disconnect() async
    /// 로그인 창을 연다(S8 다시 로그인).
    func presentLogin()
}

struct ServerEntry: Equatable, Identifiable, Sendable {
    /// 정규화한 기준 주소(`스킴://호스트[:포트]`).
    var address: String
    var isThisMac: Bool
    var id: String { address }
    var title: String { isThisMac ? "이 Mac" : (ConnectionAddressText.display(address)) }
}

enum ConnectionAddressText {
    static func display(_ address: String) -> String {
        (try? ConnectionTarget(parsing: address))?.displayAddress ?? address
    }
}

/// '작업을 맡길 컴퓨터' 카드의 조회 상태.
enum MachineStatusState: Equatable, Sendable {
    case checking
    case loaded(MachineList)
    case failed

    var machines: [MachineStatus] {
        guard case .loaded(let list) = self, list.supported else { return [] }
        return list.items
    }

    /// 컴퓨터 목록 대신 보일 안내. 보일 컴퓨터가 있으면 `nil`.
    var notice: String? {
        switch self {
        case .checking: return "확인 중"
        case .failed: return "상태를 확인하지 못했어요."
        case .loaded(let list) where !list.supported: return "이 서버의 Hermes에서는 확인할 수 없어요."
        case .loaded(let list) where list.items.isEmpty:
            return "등록한 컴퓨터가 없어요. 서버 터미널에서 hermes machines add로 등록해요."
        case .loaded: return nil
        }
    }

    /// 컴퓨터 한 대의 연결 여부와 사용 허용 여부.
    static func summary(_ machine: MachineStatus) -> String {
        let connection: String
        switch machine.reachable {
        case true?: connection = "연결됨"
        case false?: connection = "연결 안 됨"
        case nil: connection = "응답 없음"
        }
        return connection + " · " + (machine.allowed ? "사용 허용" : "사용 안 함")
    }
}

@MainActor
final class ConnectionSettingsModel: ObservableObject {
    private let store: SettingsStore
    private let switching: any ConnectionSwitching
    private let api: any SettingsServerAPI
    private let credentialStoreFor: @Sendable (ConnectionTarget) -> any CredentialStore
    private let now: () -> TimeInterval

    @Published private(set) var servers: [ServerEntry] = []
    @Published private(set) var activeAddress = ""
    @Published private(set) var status: ServerStatusInfo?
    @Published private(set) var latencyMilliseconds: Int?
    @Published private(set) var message: String?
    @Published private(set) var busy = false
    @Published private(set) var machineState = MachineStatusState.checking
    /// 사용 중 서버가 바뀔 때마다 오른다. 화면은 이 값이 바뀌면 컴퓨터 상태를 다시 조회한다.
    @Published private(set) var serverGeneration = 0
    /// 가장 최근 조회의 번호. 이 번호와 다른 조회의 결과는 버린다.
    private var machineQuery = 0

    init(
        store: SettingsStore, switching: any ConnectionSwitching, api: any SettingsServerAPI,
        credentialStoreFor: @escaping @Sendable (ConnectionTarget) -> any CredentialStore,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.store = store
        self.switching = switching
        self.api = api
        self.credentialStoreFor = credentialStoreFor
        self.now = now
        reload()
    }

    var activeIsThisMac: Bool { (try? ConnectionTarget(parsing: activeAddress))?.isLoopback ?? false }
    private var defaultAddress: String { ConnectionTarget.default.baseURL.absoluteString }

    /// 목록 = 이 Mac(기본) + 저장한 서버 + 사용 중 서버. 주소는 모두 `ConnectionTarget`으로 다시 검증·정규화한다.
    func reload() {
        let previousAddress = activeAddress
        activeAddress = (try? ConnectionTarget(parsing: switching.currentAddress))?.baseURL.absoluteString ?? defaultAddress
        if activeAddress != previousAddress {
            machineQuery += 1
            machineState = .checking
            serverGeneration += 1
        }
        var seen = Set<String>()
        var entries: [ServerEntry] = []
        for raw in [defaultAddress] + store.savedServers + [activeAddress] {
            guard let target = try? ConnectionTarget(parsing: raw), seen.insert(target.baseURL.absoluteString).inserted else { continue }
            entries.append(ServerEntry(address: target.baseURL.absoluteString, isThisMac: target.isLoopback))
        }
        servers = entries
    }

    // MARK: S9 추가·삭제

    /// 주소를 검증(비루프백은 https만)해 목록에 더한다. 규칙에 맞지 않으면 아무것도 바꾸지 않고 던진다.
    @discardableResult
    func addServer(_ raw: String) throws -> ServerEntry {
        let target = try ConnectionTarget(parsing: raw)
        let address = target.baseURL.absoluteString
        if !store.savedServers.contains(address), address != defaultAddress {
            store.savedServers = store.savedServers + [address]
        }
        message = nil
        reload()
        return ServerEntry(address: address, isThisMac: target.isLoopback)
    }

    /// 서버를 지운다: 사용 중이면 먼저 '이 Mac'으로 돌리고, 그 서버의 키체인 항목을 지운 뒤 목록에서 뺀다. 키체인을 못 지우면 목록에도 남긴다.
    func removeServer(_ address: String) async {
        guard let target = try? ConnectionTarget(parsing: address) else { return }
        let normalized = target.baseURL.absoluteString
        guard normalized != defaultAddress else { message = "이 Mac 항목은 지울 수 없어요."; return }
        if normalized == activeAddress {
            do { try await switching.switchServer(to: defaultAddress) } catch {
                message = "다른 서버로 옮기지 못해 지우지 못했어요."; return
            }
            reload()
        }
        do { try credentialStoreFor(target).delete() } catch {
            message = "저장된 로그인 정보를 지우지 못했어요."; return
        }
        store.savedServers = store.savedServers.filter { $0 != normalized }
        message = nil
        reload()
    }

    // MARK: S6 전환 · S7 상태

    func switchTo(_ address: String) async {
        guard address != activeAddress else { return }
        busy = true; defer { busy = false }
        do {
            try await switching.switchServer(to: address)
            message = nil
        } catch {
            message = "서버를 바꾸지 못했어요: \(HejoErrorText.describe(error))"
        }
        reload()
        await refreshStatus(keepingMessage: message != nil)
    }

    /// `/api/status`·`/health`를 다시 읽고 응답 시간을 잰다.
    func refreshStatus(keepingMessage: Bool = false) async {
        busy = true; defer { busy = false }
        let start = now()
        do {
            let info = try await api.serverStatus()
            latencyMilliseconds = max(0, Int(((now() - start) * 1000).rounded()))
            status = info
            if !keepingMessage { message = nil }
        } catch let error as SettingsAPIError {
            status = nil; latencyMilliseconds = nil
            message = error.displayText
        } catch {
            status = nil; latencyMilliseconds = nil
            message = "서버 상태를 읽지 못했어요."
        }
    }

    // MARK: 작업을 맡길 컴퓨터

    /// 컴퓨터 상태를 한 번 조회한다. SSH 확인이 느릴 수 있어 `busy`·`message`를 쓰지 않고 따로 돈다.
    func loadMachines() async {
        machineQuery += 1
        let query = machineQuery
        machineState = .checking
        let result: MachineStatusState
        do { result = .loaded(try await api.machines()) } catch { result = .failed }
        guard query == machineQuery, !Task.isCancelled else { return }
        machineState = result
    }

    // MARK: S8 로그인·로그아웃

    func presentLogin() { switching.presentLogin() }

    /// 사용 중 서버의 로그인 정보(키체인)를 지우고 연결을 끊는다.
    func logout() async {
        guard let target = try? ConnectionTarget(parsing: activeAddress) else { return }
        do { try credentialStoreFor(target).delete() } catch {
            message = "저장된 로그인 정보를 지우지 못했어요."; return
        }
        await switching.disconnect()
        status = nil; latencyMilliseconds = nil
        message = "로그아웃했어요."
    }
}

/// `HejoError`를 화면 문구로. 알 수 없는 오류는 일반 문구(오류 본문에 주소가 섞일 수 있어 그대로 보이지 않는다).
enum HejoErrorText {
    static func describe(_ error: Error) -> String {
        if case HejoError.invalidAddress(let text) = error { return text }
        return "연결할 수 없어요."
    }
}
