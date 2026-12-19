import Foundation
import HejoCore
import Observation

extension ApprovalPending {
    // 플러그인이 일반 허락에서 제거한 결제 원문을 다시 표시하지 않는다.
    var restrictedVaultNotice: String? {
        guard toolName == "browser_vault" || patternKey == "vault-payment" else { return nil }
        return "카드 입력 대상이나 거래 내용을 검증할 수 없어 여기서는 거절만 가능합니다."
    }

    var availableChoices: [ApprovalChoice] {
        restrictedVaultNotice == nil ? choices : choices.filter { $0 == .deny }
    }
}

enum VaultApprovalRequest: Hashable, Identifiable {
    case lock(VaultChallenge)
    case request(VaultChallengeV2)

    var id: String { switch self { case .lock(let c): c.id; case .request(let c): c.id } }
    var profile: String { switch self { case .lock(let c): c.profile; case .request(let c): c.profile } }
    var server: String { switch self { case .lock(let c): c.server; case .request(let c): c["server"] } }
    var manager: String { switch self { case .lock(let c): c.manager; case .request(let c): c.manager } }
    var expires: Int { switch self { case .lock(let c): c.expires; case .request(let c): c.expires } }
    var action: String { switch self { case .lock: "lock"; case .request(let c): c.action } }
    var title: String {
        guard case .request(let item) = self, action == "payment.use" else { return Self.title(action) }
        return item["operation"] == "fill" ? "카드 정보 입력" : "결제 실행"
    }

    var paymentNotice: String? {
        guard case .request(let item) = self, action == "payment.use" else { return nil }
        let target = "\(item["origin"]) · 카드 •••• \(item["last4"])"
        if item["operation"] == "fill" {
            return "\(target)\n카드 입력 대상과 필드를 다시 확인할 수 없어 입력을 승인할 수 없습니다. 결제는 별도 승인입니다."
        }
        let details = item.paymentSummary.map { "요청에 표시된 주문 조건\n\($0)" } ?? "주문 조건을 표시할 수 없습니다."
        return "\(target)\n\(details)\n주문 원본과 최종 결제 조건을 대조할 수 없어 결제를 승인할 수 없습니다."
    }
    var canApprove: Bool { action == "lock" || action == "vault.unlock" }
    static func title(_ action: String) -> String {
        switch action {
        case "lock": "잠금"
        case "vault.unlock": "잠금 해제"
        case "login.use": "로그인 사용"
        case "password.fill": "비밀번호 입력"
        case "payment.use": "결제 정보 사용"
        case "manager.auth": "관리자 인증"
        case "identity.verify": "추가 인증"
        default: "알 수 없는 요청"
        }
    }
}

extension VaultApprovalResult {
    var needsLockCheck: Bool {
        action == "vault.unlock" && decision == "approved" && ["succeeded", "unknown"].contains(state)
    }

    var summary: String {
        let choice = switch decision {
        case "approved": "승인"
        case "denied": "거절"
        case "expired": "만료"
        case "pending": "결정 대기"
        default: "결정 미확인"
        }
        let execution = switch state {
        case "not_started": "미시작"
        case "running": "진행 중"
        case "succeeded": "성공"
        case "failed": "실패"
        default: "확인 불가"
        }
        return "\(profile) · \(VaultApprovalRequest.title(action)) · \(choice) · 금고 작업 \(execution)"
    }
}

@MainActor @Observable
final class VaultApprovalState {
    enum Decision: String {
        case approve, deny
        var title: String { self == .approve ? "승인" : "거절" }
    }

    private let signer: any VaultSigner
    private(set) var key: VaultDeviceKey?
    private(set) var items: [VaultApprovalRequest] = []
    private(set) var selection: (item: VaultApprovalRequest, decision: Decision)?
    private(set) var results: [VaultApprovalResult] = []
    private(set) var loadNotice: String?
    private var signedUnlock: (item: VaultChallengeV2, signature: String)?
    @ObservationIgnored private var confirmationID: UUID?
    var unlockPrompt: VaultChallengeV2? { signedUnlock?.item }
    // 만료순 목록에서 같은 시각을 기준으로 건수와 가장 가까운 만료를 함께 계산한다.
    func pendingSummary(at now: Int) -> (count: Int, seconds: Int)? {
        let active = items.drop { $0.expires <= now }
        guard let first = active.first else { return nil }
        return (active.count, first.expires - now)
    }
    var pendingCount: Int { pendingSummary(at: Int(Date().timeIntervalSince1970))?.count ?? 0 }
    var registering = false {
        didSet { if registering { backgroundRead?.cancel() } }
    }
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
    private static let installed = "요청 도구 설치됨 · 전달 미확인"
    var deliveryNotice: String? {
        guard requestStatus.values.contains(Self.installed) else { return nil }
        return "전달 미확인 직원은 새 요청이 도착하면 상태가 바뀝니다. 새 요청도 도착하지 않으면 관리자에게 게이트웨이 서비스 재시작이 필요한지 확인해 주세요."
    }

    init(signer: any VaultSigner = VaultDeviceSigner()) {
        self.signer = signer
    }

    // 인증 세션이 수명을 소유한다. 화면 이동으로 조회기를 추가하지 않는다.
    func pollPending(client: PluginClient, head: String, interval: Duration = .seconds(5)) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        pollID = id
        while !Task.isCancelled, pollID == id {
            if !busy, !registering, selection == nil, backgroundRead == nil {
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
            if clearExpiredSession(error) { return }
            items = []
            results = []
            requestStatus = [:]
            registration = nil
            status = "대기 요청을 다시 조회하지 못했습니다."
        }
    }

    // 한 API에서 세션이 거부되면 다른 버전의 응답이나 이전 선택을 사용하지 않는다.
    private func clearExpiredSession(_ error: Error) -> Bool {
        switch error {
        case VaultClientError.unauthorized, HejoError.unauthorized, HejoError.forbidden:
            cancel()
            registration = nil
            items = []
            results = []
            outcome = nil
            loadNotice = nil
            employees = []
            requestStatus = [:]
            scopeNotice = "로그인 후 직원 목록을 다시 조회하세요."
            status = "HEJO 로그인 상태와 접근 권한을 확인한 뒤 다시 로그인하세요."
            return true
        default: return false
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
            if Task.isCancelled || clearExpiredSession(error) { return }
            scopeNotice = "직원 목록을 불러오지 못했습니다."
        }
    }

    func manage(_ profile: String, client: PluginClient, head: String,
                open: @MainActor (String) -> Void) async {
        guard !busy, !Task.isCancelled, employees.contains(where: { $0.profile == profile }) else { return }
        cancel()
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
        cancel()
        busy = true
        defer { busy = false }
        outcome = nil
        items = []
        results = []
        loadNotice = nil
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
            if Task.isCancelled || clearExpiredSession(error) { return }
            status = key == nil ? "승인 키를 사용할 수 없습니다. Secure Enclave와 키체인을 확인하세요."
                : "등록 상태와 요청을 확인하지 못했습니다. 연결과 서버 지원 여부를 확인하세요."
        }
    }

    private func load(_ client: PluginClient, _ head: String, _ key: VaultDeviceKey) async throws {
        let pending: VaultPending?
        do { pending = try await client.vaultPending(head: head, device: key.fingerprint) }
        catch VaultClientError.unauthorized { throw VaultClientError.unauthorized }
        catch { pending = nil }
        try Task.checkCancellation()
        let extended: VaultPendingV2?
        do { extended = try await client.vaultPendingV2(head: head, device: key.fingerprint) }
        catch VaultClientError.unauthorized { throw VaultClientError.unauthorized }
        catch { extended = nil }
        try Task.checkCancellation()
        guard pending != nil || extended != nil else { throw VaultClientError.failed }
        registration = pending?.registered != false && extended?.registered != false
        requestStatus = [:]
        loadNotice = pending == nil ? "잠금 요청을 조회하지 못했습니다."
            : extended == nil ? "잠금 해제 요청과 이력을 조회하지 못했습니다." : nil
        guard registered else {
            items = []
            results = []
            outcome = nil
            status = "미등록 또는 폐기된 기기입니다."
            return
        }
        results = extended?.results ?? []
        let locks = (pending?.items ?? []).map(VaultApprovalRequest.lock)
        let requests = (extended?.items ?? []).map(VaultApprovalRequest.request)
        let collisions = Set(locks.map(\.id)).intersection(requests.map(\.id))
        if !collisions.isEmpty { loadNotice = "번호가 충돌한 요청은 처리할 수 없습니다." }
        items = (locks + requests).filter { !collisions.contains($0.id) }.sorted { $0.expires < $1.expires }
        for employee in employees {
            requestStatus[employee.profile] = switch pending?.staff?[employee.profile] {
            case "installed": Self.installed
            case "observed": "이번 실행에서 요청 전달 확인"
            case "blocked": "연결 제한"
            default: "미확인"
            }
        }
        discardExpired(at: Int(Date().timeIntervalSince1970))
    }

    func discardExpired(at now: Int) {
        items.removeAll { $0.expires <= now }
        if let selection, selection.item.expires <= now {
            cancel()
            reportUnsent(selection.item, "요청이 만료되었습니다. 필요하면 직원에게 새 요청을 받으세요.")
        }
        if loadNotice != nil {
            status = "등록된 기기 · 확인 가능한 승인 요청 \(items.count)건"
        } else {
            status = items.isEmpty ? "등록된 기기 · 승인 요청 없음" : "등록된 기기 · 승인 요청 \(items.count)건"
        }
    }

    func select(_ item: VaultApprovalRequest, _ decision: Decision) {
        guard !busy, selection == nil, items.contains(item), item.expires > Int(Date().timeIntervalSince1970),
              decision == .deny || item.canApprove else { return }
        backgroundRead?.cancel()
        selection = (item, decision)
    }

    func cancel() {
        confirmationID = nil
        selection = nil
        signedUnlock = nil
    }

    func cancelSelection() {
        guard let selection else { return }
        cancel()
        reportUnsent(selection.item, "취소했습니다. 대기 중인 요청을 다시 선택하면 Mac에서 새로 인증합니다.")
    }

    private func reportUnsent(_ item: VaultApprovalRequest, _ message: String) {
        guard item.action == "vault.unlock", let manager = VaultManager(rawValue: item.manager) else { return }
        outcome = "\(item.profile) · \(manager.title) · 결정 미전송 · \(message)"
    }

    func confirm(client: PluginClient, head: String, password: String? = nil,
                 lockChanged: @MainActor (String, Bool) -> Void = { _, _ in }) async {
        guard !busy, !Task.isCancelled, let selection, let key else { return }
        let (item, decision) = selection
        let prepared = signedUnlock
        guard (prepared == nil) == (password == nil), password?.isEmpty != true else { return }
        cancel()
        let id = UUID()
        confirmationID = id
        defer { confirmationID = nil }
        requestStatus = [:]
        guard item.expires > Int(Date().timeIntervalSince1970) else {
            discardExpired(at: Int(Date().timeIntervalSince1970))
            status = "요청이 만료되었거나 대상이 변경되었습니다. 다시 조회하세요."
            reportUnsent(item, status)
            return
        }
        busy = true
        defer { busy = false }
        items.removeAll { $0.id == item.id }
        outcome = nil
        // 카드 표시 후 기기 폐기, 로그인 교체, 다른 기기의 처리가 있을 수 있다.
        // 사용자 확인을 요청하기 전에 원래 서명 대상 전체를 대조한다.
        registration = nil
        do {
            let matches: Bool
            switch item {
            case .lock(let challenge):
                let current = try await client.vaultPending(head: head, device: key.fingerprint)
                registration = current.registered
                matches = try current.items.first(where: { $0.id == challenge.id })?.signingData(decision: decision.rawValue)
                    == challenge.signingData(decision: decision.rawValue)
            case .request(let challenge):
                let current = try await client.vaultPendingV2(head: head, device: key.fingerprint)
                registration = current.registered
                matches = current.items.contains(challenge)
            }
            try Task.checkCancellation()
            guard confirmationID == id else { return }
            guard registered, matches, item.expires > Int(Date().timeIntervalSince1970) else {
                if !registered { items = []; results = []; outcome = nil }
                status = registered ? "요청이 변경되었거나 만료되어 결정을 보내지 않았습니다. 다시 조회하세요."
                    : "미등록 또는 폐기된 기기입니다."
                if registered { reportUnsent(item, "변경 또는 만료된 요청입니다. 새 요청을 확인하세요.") }
                return
            }
        } catch {
            if Task.isCancelled || clearExpiredSession(error) { return }
            status = "기기와 요청을 재확인할 수 없어 결정을 보내지 않았습니다. 다시 조회하세요."
            return
        }
        let signature: String
        do {
            switch item {
            case .lock(let challenge):
                signature = try await signer.sign(challenge, decision: decision.rawValue)
            case .request(let challenge):
                if let prepared {
                    guard prepared.item == challenge, decision == .approve else { return }
                    signature = prepared.signature
                } else {
                    signature = try await signer.signV2(challenge, decision: decision.rawValue)
                    try Task.checkCancellation()
                    guard confirmationID == id else { return }
                    if decision == .approve {
                        guard challenge.action == "vault.unlock", challenge.expires > Int(Date().timeIntervalSince1970)
                        else {
                            status = "요청이 만료되었습니다."
                            reportUnsent(item, "요청이 만료되었습니다. 새 요청을 확인하세요.")
                            return
                        }
                        items.append(item)
                        items.sort { $0.expires < $1.expires }
                        self.selection = selection
                        signedUnlock = (challenge, signature)
                        return
                    }
                }
            }
            try Task.checkCancellation()
        } catch {
            guard confirmationID == id, !Task.isCancelled else { return }
            status = "서명을 완료하지 못해 결정을 보내지 않았습니다. 다시 조회하세요."
            reportUnsent(item, "Mac 인증을 완료하지 못했습니다. 대기 목록에서 다시 선택하세요.")
            return
        }
        guard confirmationID == id else { return }
        // 전송 전과 결과가 불명확한 경우에도 해당 직원의 이전 조회를 폐기한다.
        var unlockUnconfirmed = true
        if decision == .approve { lockChanged(item.profile, true) }
        do {
            defer { if decision == .approve { lockChanged(item.profile, false) } }
            switch item {
            case .lock(let challenge):
                try await client.vaultDecide(challenge, decision: decision.rawValue, signature: signature)
                guard confirmationID == id, !Task.isCancelled else { return }
                if decision == .approve {
                    let message = try await lockReceipt(client, challenge)
                    guard confirmationID == id, !Task.isCancelled else { return }
                    outcome = message
                } else {
                    outcome = "\(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) · 잠금 거절 · 금고 작업 미시작"
                }
            case .request(let challenge):
                let result = try await client.vaultDecideV2(challenge, decision: decision.rawValue,
                                                            signature: signature, password: password)
                guard confirmationID == id, !Task.isCancelled else { return }
                outcome = result.summary
                unlockUnconfirmed = !["succeeded", "failed"].contains(result.state)
            }
        } catch {
            if confirmationID != id || Task.isCancelled || clearExpiredSession(error) { return }
            outcome = "\(item.profile) · \(item.title) 결과 미확인. 재시도 전에 처리 이력을 확인하세요."
        }
        if decision == .approve, item.action == "vault.unlock",
           let manager = VaultManager(rawValue: item.manager), let receipt = outcome {
            do {
                let sources = try await currentSources(client, head, item.profile)
                guard confirmationID == id, !Task.isCancelled else { return }
                let current = manager.status(in: sources)
                let advice = switch current {
                case .unlocked: "업무가 끝나면 다른 세션의 사용 여부를 확인하고 직접 잠그세요."
                case .locked where unlockUnconfirmed: "처리 이력과 공식 로그인 상태를 확인하세요. 결과 확인 전에는 다시 승인하지 마세요."
                case .locked: "공식 로그인과 추가 인증을 확인하세요. 다시 해제하려면 새 요청을 승인하세요."
                case .disabled: "이 직원의 금고 설정에서 관리자 사용 여부를 확인하세요."
                default: manager.guidance(for: current)
                }
                outcome = receipt + "\n\(manager.title) · 현재 \(current.rawValue) · \(advice)"
            } catch {
                if confirmationID == id { _ = clearExpiredSession(error) }
                return
            }
        }
        guard confirmationID == id, !Task.isCancelled else { return }
        registration = nil
        do {
            try await load(client, head, key)
        } catch {
            if Task.isCancelled || clearExpiredSession(error) { return }
            status = "대기 요청을 다시 조회하지 못했습니다."
        }
    }

    // v1 결정은 한 번만 보낸다. 현재 잠금 상태는 별도 읽기 티켓으로 확인한다.
    private func lockReceipt(_ client: PluginClient, _ item: VaultChallenge) async throws -> String {
        guard let manager = VaultManager(rawValue: item.manager) else { throw VaultClientError.invalidRequest }
        let prefix = "\(item.profile) · \(manager.title) · 잠금 승인 · "
        let unknown = prefix + "잠금 응답 수신 · 현재 상태 미확인"
        let sources = try await currentSources(client, item.head, item.profile)
        guard let source = manager.source(in: sources),
              source.installed else { return unknown }
        return prefix + (source.unlocked ? "재조회 시 잠금 해제됨" : "잠김 확인")
    }

    private func currentSources(_ client: PluginClient, _ head: String, _ profile: String) async throws -> [VaultSource] {
        do {
            let scope = try await client.headScope()
            guard !Task.isCancelled, VaultCoordinator.managedEmployees(scope, head: head)?.contains(where: {
                $0.profile == profile
            }) == true else { return [] }
            return try await client.vaultSources(profile: profile)
        } catch {
            switch error {
            case VaultClientError.unauthorized, HejoError.unauthorized, HejoError.forbidden: throw error
            default: return []
            }
        }
    }
}
