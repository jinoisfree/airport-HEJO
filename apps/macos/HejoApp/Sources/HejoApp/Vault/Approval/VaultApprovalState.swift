import Foundation
import HejoCore
import Observation

@MainActor @Observable
final class VaultApprovalState {
    enum Decision: String {
        case approve, deny
        var title: String { self == .approve ? "승인" : "거절" }
    }

    private let signer: any VaultSigner
    private(set) var key: VaultDeviceKey?
    private(set) var items: [VaultChallenge] = []
    private(set) var selection: (item: VaultChallenge, decision: Decision)?
    private(set) var busy = false {
        didSet { if busy { backgroundRead?.cancel() } }
    }
    @ObservationIgnored private var backgroundRead: Task<Void, Never>?
    @ObservationIgnored private var pollID: UUID?
    private(set) var canCreate = false
    private(set) var registration: Bool?
    var registered: Bool { registration == true }
    private(set) var status = "기기와 요청을 조회하면 이 Mac의 승인 키를 확인합니다."
    private(set) var outcome: String?
    private(set) var employees: [HeadScopeAgent] = []
    private(set) var scopeNotice: String?
    private(set) var requestStatus: [String: String] = [:]

    init(signer: any VaultSigner = VaultDeviceSigner()) {
        self.signer = signer
    }

    // 화면의 .task가 수명을 소유한다. 읽기 중에도 사용자가 즉시 수동 작업을 시작할 수 있다.
    func pollPending(client: PluginClient, head: String, interval: Duration = .seconds(5)) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        pollID = id
        while !Task.isCancelled, pollID == id {
            if !busy, selection == nil, backgroundRead == nil {
                let read = Task { await self.readPending(client: client, head: head) }
                backgroundRead = read
                await withTaskCancellationHandler {
                    await read.value
                } onCancel: {
                    read.cancel()
                }
                backgroundRead = nil
            }
            do { try await Task.sleep(for: interval) }
            catch { return }
        }
    }

    private func readPending(client: PluginClient, head: String) async {
        guard !Task.isCancelled else { return }
        if key == nil {
            guard !canCreate else { return }
            do {
                let existing = try await signer.currentKey()
                guard !Task.isCancelled else { return }
                key = existing
                guard existing != nil else {
                    missingKey()
                    return
                }
            } catch {
                guard !Task.isCancelled else { return }
                status = "승인 키를 사용할 수 없습니다. Secure Enclave와 키체인을 확인하세요."
                return
            }
        }
        guard let key else { return }
        do {
            try await load(client, head, key)
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            requestStatus = [:]
            registration = nil
            status = "대기 요청을 다시 조회하지 못했습니다."
        }
    }

    private func missingKey() {
        canCreate = true
        status = "승인 키가 없습니다. 키를 만들면 이 Mac의 Secure Enclave와 키체인에 보관합니다."
    }

    // 직접 관리는 승인 키를 읽지 않는다. 메뉴와 카드 모두 열기 직전에 관리 범위를 다시 확인한다.
    func refreshEmployees(client: PluginClient, head: String) async {
        guard !busy, !Task.isCancelled else { return }
        busy = true
        defer { busy = false }
        employees = []
        requestStatus = [:]
        scopeNotice = nil
        do {
            let scope = try await client.headScope()
            guard !Task.isCancelled else { return }
            guard let managed = VaultCoordinator.managedEmployees(scope, head: head) else {
                scopeNotice = "헤드와 직원 목록을 다시 확인하세요."
                return
            }
            employees = managed
            if employees.isEmpty { scopeNotice = "헤드가 관리하는 직원이 없습니다." }
        } catch {
            scopeNotice = "직원 목록을 불러오지 못했습니다."
        }
    }

    func manage(_ profile: String, client: PluginClient, head: String,
                open: @MainActor (String) -> Void) async {
        guard !busy, !Task.isCancelled, employees.contains(where: { $0.profile == profile }) else { return }
        selection = nil
        await refreshEmployees(client: client, head: head)
        guard !Task.isCancelled else { return }
        guard employees.contains(where: { $0.profile == profile }) else {
            if scopeNotice == nil { scopeNotice = "선택한 직원의 관리 권한이 변경되었습니다." }
            return
        }
        open(profile)
    }

    func refresh(client: PluginClient, head: String, create: Bool = false) async {
        guard !busy, !Task.isCancelled, !create || canCreate else { return }
        busy = true
        defer { busy = false }
        selection = nil
        outcome = nil
        items = []
        requestStatus = [:]
        key = nil
        canCreate = false
        registration = nil
        do {
            key = create ? try await signer.createKey() : try await signer.currentKey()
            try Task.checkCancellation()
            guard let key else {
                missingKey()
                return
            }
            try await load(client, head, key)
        } catch {
            status = key == nil ? "승인 키를 사용할 수 없습니다. Secure Enclave와 키체인을 확인하세요."
                : "등록 상태와 요청을 확인하지 못했습니다. 연결과 서버 지원 여부를 확인하세요."
        }
    }

    private func load(_ client: PluginClient, _ head: String, _ key: VaultDeviceKey) async throws {
        let pending = try await client.vaultPending(head: head, device: key.fingerprint)
        try Task.checkCancellation()
        registration = pending.registered
        requestStatus = [:]
        guard pending.registered else {
            items = []
            status = "미등록 또는 폐기된 기기입니다."
            return
        }
        items = pending.items
        for employee in employees {
            requestStatus[employee.profile] = switch pending.staff?[employee.profile] {
            case "installed": "요청 도구 설치됨 · 전달 미확인"
            case "observed": "이번 실행에서 요청 전달 확인"
            case "blocked": "연결 제한"
            default: "미확인"
            }
        }
        discardExpired(at: Int(Date().timeIntervalSince1970))
    }

    func discardExpired(at now: Int) {
        items.removeAll { $0.expires <= now }
        if let selection, selection.item.expires <= now { self.selection = nil }
        status = items.isEmpty ? "등록된 기기 · 대기 요청 없음" : "등록된 기기 · 대기 \(items.count)건"
    }

    func select(_ item: VaultChallenge, _ decision: Decision) {
        guard !busy, items.contains(item) else { return }
        backgroundRead?.cancel()
        selection = (item, decision)
    }

    func cancel() {
        if !busy { selection = nil }
    }

    func confirm(client: PluginClient, head: String,
                 lockChanged: @MainActor (String, Bool) -> Void = { _, _ in }) async {
        guard !busy, !Task.isCancelled, let selection, let key else { return }
        let (item, decision) = selection
        self.selection = nil
        requestStatus = [:]
        guard item.head == head, item.device == key.fingerprint,
              item.expires > Int(Date().timeIntervalSince1970) else {
            items = []
            status = "요청이 만료되었거나 대상이 변경되었습니다. 다시 조회하세요."
            return
        }
        busy = true
        defer { busy = false }
        items = []
        // 카드 표시 후 기기 폐기, 로그인 교체, 다른 기기의 처리가 있을 수 있다.
        // 사용자 확인을 요청하기 전에 원래 서명 대상 전체를 대조한다.
        registration = nil
        do {
            let current = try await client.vaultPending(head: head, device: key.fingerprint)
            try Task.checkCancellation()
            registration = current.registered
            guard registered, let refreshed = current.items.first(where: { $0.id == item.id }),
                  try refreshed.signingData(decision: decision.rawValue) == item.signingData(decision: decision.rawValue),
                  item.expires > Int(Date().timeIntervalSince1970) else {
                status = registered ? "요청이 변경되었거나 만료되어 서명하지 않았습니다. 다시 조회하세요."
                    : "미등록 또는 폐기된 기기입니다."
                return
            }
        } catch {
            status = "기기와 요청을 재확인할 수 없어 서명하지 않았습니다. 다시 조회하세요."
            return
        }
        let signature: String
        do {
            signature = try await signer.sign(item, decision: decision.rawValue)
            try Task.checkCancellation()
        } catch {
            status = "서명을 완료하지 못해 결정을 보내지 않았습니다. 다시 조회하세요."
            return
        }
        // 전송 전과 결과가 불명확한 경우에도 해당 직원의 이전 조회를 폐기한다.
        if decision == .approve { lockChanged(item.profile, true) }
        do {
            try await client.vaultDecide(item, decision: decision.rawValue, signature: signature)
            outcome = decision == .approve ? "잠금을 완료했습니다." : "요청을 거절했습니다."
        } catch {
            outcome = "결과를 확인할 수 없습니다. 금고 창에서 잠금 상태를 확인하세요."
        }
        if decision == .approve { lockChanged(item.profile, false) }
        guard !Task.isCancelled else { return }
        registration = nil
        do {
            try await load(client, head, key)
        } catch {
            status = "대기 요청을 다시 조회하지 못했습니다."
        }
    }
}
