import Foundation
import HejoCore
import Observation

/// 창을 닫거나 서버를 바꾸면 표시 정보와 진행 중인 요청을 함께 버린다.
@MainActor @Observable
final class VaultCoordinator {
    let client: PluginClient
    let head: String?
    private(set) var agents: [AgentSummary] = []
    private(set) var items: [String: [VaultItem]] = [:]
    private(set) var loading: Set<String> = []
    private var securityChanges: Set<String> = []
    private var headLocks: Set<String> = []
    private var headLockRevisions: [String: Int] = [:]
    private(set) var errors: [String: String] = [:]
    private(set) var rosterError: String?
    private(set) var loadingAgents = false
    private(set) var rosterRevision = 0
    private var requestedEmployee: String?
    var openingEmployee: Bool { requestedEmployee != nil }
    var profile: String? {
        didSet {
            guard profile != oldValue else { return }
            pendingConsent = nil
            // 보안 화면의 이전 직원 진단은 폐기한다. 보관함의 전체 보기는 유지한다.
            if security, let oldValue { invalidate(oldValue) }
        }
    }
    var security = false {
        didSet { if security != oldValue { pendingConsent = nil } }
    }
    struct ListConsent: Equatable {
        let profile: String
        fileprivate let id = UUID()
    }
    private(set) var pendingConsent: ListConsent?
    private(set) var securityRevision = 0
    var favorites: Set<String> = []
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var closed = false
    @ObservationIgnored var onAccessDenied: (() -> Void)?

    init(client: PluginClient, head: String?) {
        self.client = client
        self.head = head
    }

    static func managedEmployees(_ scope: [HeadScopeAgent], head: String) -> [HeadScopeAgent]? {
        let profiles = scope.map(\.profile)
        guard profiles.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              Set(profiles).count == profiles.count,
              scope.filter(\.head).map(\.profile) == [head] else { return nil }
        return scope.filter { $0.managed && !$0.head && $0.profile != head }
    }

    func requestSecurity(for employee: String) {
        guard !closed, !employee.isEmpty, employee != head else { return }
        rosterRevision += 1
        requestedEmployee = employee
        profile = nil
        security = true
        loadingAgents = false
        rosterError = nil
    }

    func loadAgents() async {
        guard !closed, !loadingAgents else { return }
        pendingConsent = nil
        let revision = rosterRevision
        loadingAgents = true
        defer {
            if revision == rosterRevision {
                loadingAgents = false
                requestedEmployee = nil
            }
        }
        do {
            let list = try await client.agents()
            guard !closed, revision == rosterRevision, !Task.isCancelled else { return }
            let active = Set(list.map(\.profile))
            for key in Set(items.keys).union(loading).subtracting(active) { invalidate(key) }
            agents = list
            if let profile, !active.contains(profile) { self.profile = nil }
            rosterError = nil
            if let requestedEmployee {
                guard list.filter({ $0.profile == requestedEmployee }).count == 1 else {
                    rosterError = "선택한 직원을 확인할 수 없습니다. 직원 목록을 다시 확인하세요."
                    return
                }
                let scope = try await client.headScope()
                guard !closed, revision == rosterRevision, !Task.isCancelled else { return }
                guard let head, let employees = Self.managedEmployees(scope, head: head),
                      employees.contains(where: { $0.profile == requestedEmployee }) else {
                    rosterError = "헤드 또는 직원의 관리 범위가 변경되었습니다. 헤드 대화에서 다시 확인하세요."
                    return
                }
                profile = requestedEmployee
            }
        } catch {
            guard !closed, revision == rosterRevision, !Task.isCancelled else { return }
            if handleAccessDenied(error) { return }
            for key in Set(items.keys).union(loading).union(errors.keys) { invalidate(key) }
            agents = []
            profile = nil
            rosterError = "직원 목록을 가져오지 못했습니다."
        }
    }

    private(set) var lockingAll = false

    func beginLockAll() -> Bool {
        guard !closed, !lockingAll else { return false }
        lockingAll = true
        return true
    }

    func endLockAll() { lockingAll = false }

    func isChangingSecurity(_ profile: String) -> Bool {
        securityChanges.contains(profile) || headLocks.contains(profile)
    }

    func headLockRevision(for profile: String) -> Int { headLockRevisions[profile, default: 0] }

    func headLockChanged(_ profile: String, pending: Bool = false) {
        guard !closed else { return }
        headLockRevisions[profile, default: 0] += 1
        if pending { headLocks.insert(profile) } else { headLocks.remove(profile) }
        invalidate(profile)
        if self.profile == profile { securityRevision += 1 }
    }

    func beginSecurityChange(_ profile: String, forLockAll: Bool = false) -> Bool {
        let eligible = forLockAll ? (!loadingAgents && agents.filter { $0.profile == profile }.count == 1) : self.profile == profile
        guard !closed, eligible, !headLocks.contains(profile),
              securityChanges.insert(profile).inserted else { return false }
        invalidate(profile)
        return true
    }

    func endSecurityChange(_ profile: String) {
        guard securityChanges.remove(profile) != nil else { return }
        invalidate(profile)
    }

    // 사용자 동의로 받은 마지막 목록에 한정한다. 0건은 연결이나 인증 상태를 뜻하지 않는다.
    func returnedCount(for manager: VaultManager, profile: String) -> Int? {
        items[profile]?.count { $0.backend == manager.rawValue }
    }

    func requestList(for owner: String) -> ListConsent? {
        guard !closed, owner == profile, !loadingAgents, !loading.contains(owner),
              !isChangingSecurity(owner), agents.filter({ $0.profile == owner }).count == 1 else { return nil }
        let consent = ListConsent(profile: owner)
        pendingConsent = consent
        return consent
    }

    func dismissList(_ consent: ListConsent) {
        if pendingConsent == consent { pendingConsent = nil }
    }

    func confirmList(_ consent: ListConsent) -> Bool {
        guard pendingConsent == consent, profile == consent.profile else { return false }
        pendingConsent = nil
        loadConfirmed(consent.profile)
        return true
    }

    func loadConfirmed(_ profile: String) {
        guard !closed, !isChangingSecurity(profile), agents.contains(where: { $0.profile == profile }) else { return }
        cancel(profile)
        items[profile] = nil
        errors[profile] = nil
        loading.insert(profile)
        requests[profile] = Task { [weak self, client] in
            guard !Task.isCancelled else { return }
            do {
                let list = try await client.vaultItems(profile: profile, confirmed: true)
                guard !Task.isCancelled else { return }
                self?.items[profile] = list
            } catch {
                guard !Task.isCancelled else { return }
                if self?.handleAccessDenied(error) == true { return }
                self?.errors[profile] = Self.message(error)
            }
            self?.loading.remove(profile)
            self?.requests[profile] = nil
        }
    }

    func handleAccessDenied(_ error: Error) -> Bool {
        switch error {
        case VaultClientError.unauthorized, HejoError.unauthorized, HejoError.forbidden:
            guard !closed else { return true }
            close()
            onAccessDenied?()
            return true
        default:
            return false
        }
    }

    static func message(_ error: Error) -> String {
        switch error as? VaultClientError {
        case .revisionConflict: "다른 곳에서 항목을 변경해 저장하지 않았습니다. 목록을 다시 조회한 뒤 수정해 주세요."
        case .unsafeConnection: "HTTPS 또는 직접 연결한 로컬 서버에서만 금고를 사용할 수 있습니다."
        case .unauthorized: "다시 로그인해 주세요."
        case .timedOut: "응답 시간이 지났습니다. 서버 작업은 계속될 수 있습니다."
        case .unknownProfile: "직원 목록을 다시 확인해 주세요."
        case .unavailable: "서버 연결과 금고 지원 여부를 확인해 주세요."
        default: "처리 결과를 확인할 수 없습니다. 다시 시도하기 전에 상태를 확인해 주세요."
        }
    }

    func cancel(_ profile: String) {
        if pendingConsent?.profile == profile { pendingConsent = nil }
        requests.removeValue(forKey: profile)?.cancel()
        loading.remove(profile)
    }

    func invalidate(_ profile: String) {
        cancel(profile)
        items[profile] = nil
        errors[profile] = nil
        let retained = items.keys.map(VaultRow.prefix)
        favorites = favorites.filter { id in retained.contains { id.hasPrefix($0) } }
    }

    func close() {
        closed = true
        pendingConsent = nil
        requestedEmployee = nil
        profile = nil
        for task in requests.values { task.cancel() }
        requests.removeAll()
        securityChanges = []
        headLocks = []
        headLockRevisions = [:]
        agents = []
        items = [:]
        loading = []
        errors = [:]
        favorites = []
    }
}
