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
    var title: String { Self.title(action) }

    /// 카드 입력 허용 요청이면 그 항목. 서버는 이제 결제 요청 대신 이 항목을 낸다.
    var consent: VaultChallengeV2? {
        guard case .request(let item) = self, item.action == "vault.consent" else { return nil }
        return item
    }

    /// 서명된 해시와 맞는 결제 화면만 돌려준다. 없거나 맞지 않으면 nil이라 화면을 보이지 않는다.
    var consentScreen: Data? {
        guard case .valid(let data)? = consent?.consentScreen else { return nil }
        return data
    }

    static func consentRequester(profile: String, head: String, displayName: String) -> String {
        profile == head ? "헤드 본인 (\(profile))" : "직원 \(displayName)"
    }

    var consentGuide: String {
        if consent?.head == profile {
            return "이 사이트에 카드 정보 입력을 한 번만 허용합니다. 결제 실행은 별도입니다. 결과는 헤드가 직접 확인합니다."
        }
        return "허용하면 이 사이트에 카드 정보가 한 번 입력됩니다. 결제 버튼은 직원이 누릅니다."
    }
    static let consentUnverified = "화면을 확인할 수 없음"
    static let consentStaleWarning = "화면이 오래되었습니다. 결제 세션이 끝났을 수 있습니다."
    /// 이 시간(초)이 지난 화면은 오래되었다고 알린다.
    static let consentStaleAfter = 600

    /// "화면 찍은 시각: 방금"(1분 미만) 또는 "화면 찍은 시각: N분 전". 찍은 시각이 없으면 nil.
    static func consentCapturedText(capturedAt: Int?, now: Int) -> String? {
        guard let capturedAt else { return nil }
        let minutes = max(0, now - capturedAt) / 60
        return "화면 찍은 시각: " + (minutes == 0 ? "방금" : "\(minutes)분 전")
    }

    /// 찍은 지 10분이 지났으면 경고 문구. 찍은 시각이 없거나 10분 전이면 nil.
    static func consentStaleText(capturedAt: Int?, now: Int) -> String? {
        guard let capturedAt, now - capturedAt >= consentStaleAfter else { return nil }
        return consentStaleWarning
    }

    /// 남은 시간 문구. 1분 미만은 "N초", 10분 미만은 "N분 S초"(S가 0이면 "N분"), 그 이상은 올림한 "N분".
    static func remainingText(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        if seconds < 60 { return "\(seconds)초" }
        if seconds >= 600 { return "\((seconds + 59) / 60)분" }
        let rest = seconds % 60
        return rest == 0 ? "\(seconds / 60)분" : "\(seconds / 60)분 \(rest)초"
    }

    /// 화면을 보일 수 없을 때의 안내. 화면이 맞으면 nil.
    var consentScreenNotice: String? {
        switch consent?.consentScreen {
        case nil, .valid?: nil
        case .none?: "결제 화면을 찍지 못했습니다. 사이트와 카드 이름을 확인한 뒤 허용하세요."
        case .unverifiable?: "\(Self.consentUnverified) · 받은 화면이 요청과 맞지 않아 보이지 않습니다. 허용 전에 요청한 브라우저를 직접 확인하세요."
        }
    }

    static let unsupported = "이 기기에서 지원하지 않는 요청입니다. 승인할 수 없고 거절만 가능합니다."

    // 보호 입력과 결제 실행(payment.use)은 이 기기에서 승인하지 않는다. 표시와 거절만 한다.
    // 서버는 결제 대신 카드 입력 허용(vault.consent)을 낸다.
    var blockedNotice: String? {
        ["login.use", "password.fill", "payment.use"].contains(action) ? Self.unsupported : nil
    }

    var canApprove: Bool {
        switch self {
        case .lock: true
        case .request(let item): item.action == "vault.unlock" || item.action == "vault.consent"
        }
    }
    static func title(_ action: String) -> String {
        switch action {
        case "lock": "잠금"
        case "vault.unlock": "잠금 해제"
        case "login.use": "로그인 사용"
        case "password.fill": "비밀번호 입력"
        case "payment.use": "결제 정보 사용"
        case "vault.consent": "카드 입력 허용"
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

    // 승인은 결정이고 실행 성공은 실행 결과다. 두 단계를 같은 말로 합치지 않는다.
    var stage: String {
        switch decision {
        case "denied": return "거절됨"
        case "expired": return "만료됨"
        case "pending": return "결정 대기"
        case "approved": break
        default: return "결정 미확인"
        }
        let execution = switch state {
        case "not_started": "실행 대기"
        case "running": "실행 중"
        case "succeeded": "실행 성공"
        case "failed": "실행 실패"
        default: "확인 불가"
        }
        return "승인됨 · " + execution
    }

    /// 카드 입력 허용의 결과 문구. 허용은 Hermes 확인에 한 번 전달하는 것까지만 뜻한다.
    var consentStage: String {
        switch decision {
        case "denied": return "거절됨"
        case "expired": return "만료됨"
        case "pending": return "결정 대기"
        case "approved": break
        default: return "확인 불가"
        }
        return switch state {
        case "succeeded": "카드 입력 허용됨"
        case "failed": "전달 실패"
        case "not_started", "running": "허용 전달 중"
        default: "확인 불가"
        }
    }

    var summary: String {
        if action == "vault.consent" {
            return "\(profile) · \(VaultApprovalRequest.title(action)) · \(consentStage)"
        }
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
    // 결정을 보낸 요청은 재조회에 다시 보여도 카드로 열지 않는다. 연타와 결과 불명 뒤 재승인을 막는다.
    @ObservationIgnored private var decided: Set<String> = []
    // 카드 입력 허용 결정 뒤 같은 요청의 처리 결과를 따라가 직전 결과를 단계별로 갱신한다.
    @ObservationIgnored private var followed: (id: String, profile: String)?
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
    private(set) var outcome: String? {
        didSet { if outcome == nil { consentOutcome = nil } }
    }
    /// 헤드 채팅의 카드 입력 허용 결과(요청 프로필과 결과 문구). 다음 카드 결정이나 세션 정리 때 바뀐다.
    private(set) var consentOutcome: (profile: String, text: String)?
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
            followed = nil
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
        let all = locks + requests
        decided.formIntersection(all.map(\.id))
        items = all.filter { !collisions.contains($0.id) && !decided.contains($0.id) }.sorted { $0.expires < $1.expires }
        if let followed, let result = results.first(where: {
            $0.id == followed.id && $0.profile == followed.profile && $0.action == "vault.consent"
        }) {
            outcome = result.summary
            consentOutcome = (result.profile, result.consentStage)
            if ["denied", "expired"].contains(result.decision) || ["succeeded", "failed"].contains(result.state) {
                self.followed = nil
            }
        }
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
            reportUnsent(selection.item, "요청이 만료되었습니다. 필요하면 새 요청을 받으세요.")
        }
        if loadNotice != nil {
            status = "등록된 기기 · 확인 가능한 승인 요청 \(items.count)건"
        } else {
            status = items.isEmpty ? "등록된 기기 · 승인 요청 없음" : "등록된 기기 · 승인 요청 \(items.count)건"
        }
    }

    func select(_ item: VaultApprovalRequest, _ decision: Decision) {
        guard !busy, selection == nil, items.contains(item), !decided.contains(item.id),
              item.expires > Int(Date().timeIntervalSince1970),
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

    /// 카드 입력 허용 카드의 [허용]·[거절]. Mac 인증 창이 곧 확인 단계라 선택과 전송을 한 번에 한다.
    /// 이미 처리 중이거나 다른 결정을 고르는 중이면 아무것도 보내지 않는다(중복 누름 방지).
    func decideConsent(_ item: VaultApprovalRequest, _ decision: Decision, client: PluginClient, head: String) async {
        guard item.consent != nil, !busy, selection == nil else { return }
        select(item, decision)
        guard let chosen = selection, chosen.item == item, chosen.decision == decision else { return }
        await confirm(client: client, head: head)
    }

    private func reportUnsent(_ item: VaultApprovalRequest, _ message: String) {
        if item.action == "vault.consent" {
            outcome = "\(item.profile) · \(item.title) · 결정 미전송 · \(message)"
            consentOutcome = (item.profile, "결정 미전송 · \(message)")
            return
        }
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
        guard !decided.contains(item.id), decision == .deny || item.canApprove else { return }
        let id = UUID()
        confirmationID = id
        defer { confirmationID = nil }
        requestStatus = [:]
        followed = nil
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
                    // 카드 입력 허용은 비밀 없이 서명만으로 결정한다. 잠금 해제만 비밀번호 단계를 거친다.
                    if decision == .approve, challenge.action == "vault.consent" {
                        guard challenge.expires > Int(Date().timeIntervalSince1970) else {
                            status = "요청이 만료되었습니다."
                            reportUnsent(item, "요청이 만료되었습니다. 새 요청을 확인하세요.")
                            return
                        }
                    } else if decision == .approve {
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
        // 보낸 결정은 응답이 없어도 다시 보내지 않는다. 결과는 처리 이력으로만 확인한다.
        decided.insert(item.id)
        // 카드 입력 허용은 금고 잠금 상태를 바꾸지 않고, 처리 결과를 따라간다.
        let consent = item.action == "vault.consent"
        if consent { followed = (item.id, item.profile) }
        // 전송 전과 결과가 불명확한 경우에도 해당 직원의 이전 조회를 폐기한다.
        var unlockUnconfirmed = true
        let touchesLock = decision == .approve && !consent
        if touchesLock { lockChanged(item.profile, true) }
        do {
            defer { if touchesLock { lockChanged(item.profile, false) } }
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
                if item.consent != nil {
                    // 서버가 다른 요청의 결과를 돌려주면 이 카드의 결과로 표시하지 않는다.
                    consentOutcome = (item.profile, result.id == item.id ? result.consentStage : "확인 불가")
                }
                unlockUnconfirmed = !["succeeded", "failed"].contains(result.state)
            }
        } catch VaultClientError.invalidRequest where consent {
            // 이미 결정됨·재사용·만료는 카드를 닫고 서버 이력으로 현재 단계를 다시 확인한다.
            guard confirmationID == id, !Task.isCancelled else { return }
            outcome = "\(item.profile) · \(item.title) · 이미 결정되었거나 만료된 요청입니다. 처리 결과를 다시 조회합니다."
            if item.consent != nil { consentOutcome = (item.profile, "확인 불가 · 이미 결정되었거나 만료된 요청") }
        } catch {
            if confirmationID != id || Task.isCancelled || clearExpiredSession(error) { return }
            outcome = "\(item.profile) · \(item.title) 결과 미확인. 재시도 전에 처리 이력을 확인하세요."
            if item.consent != nil { consentOutcome = (item.profile, "확인 불가") }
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
