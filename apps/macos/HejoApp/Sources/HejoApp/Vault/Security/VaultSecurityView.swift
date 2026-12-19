import SwiftUI
import HejoCore

enum VaultManager: String, CaseIterable {
    case onepassword, bitwarden

    var title: String { self == .onepassword ? "1Password" : "Bitwarden" }

    func source(in sources: [VaultSource]) -> VaultSource? {
        let matches = sources.filter { $0.name == rawValue }
        return matches.count == 1 ? matches.first : nil
    }

    enum Status: String {
        case unknown = "확인 불가"
        case missing = "미설치"
        case disabled = "사용 안 함"
        case locked = "잠김"
        case unlocked = "잠금 해제됨"
    }

    func status(in sources: [VaultSource]) -> Status {
        guard let source = source(in: sources) else { return .unknown }
        guard source.installed else { return .missing }
        guard source.enabled else { return .disabled }
        return source.unlocked ? .unlocked : .locked
    }

    func diagnostics(in sources: [VaultSource]) -> String {
        guard let source = source(in: sources) else { return Status.unknown.rawValue }
        let installation = source.installed ? "CLI 설치됨" : "CLI 미설치"
        let setting = source.enabled ? "사용 중" : "사용 안 함"
        let session = source.unlocked ? "잠금 해제됨" : "잠김"
        return "\(installation) · \(setting) · \(session)"
    }

    func guidance(for status: Status) -> String {
        switch status {
        case .unknown: "서버 연결과 금고 지원 여부를 확인한 뒤 출처를 다시 확인하세요."
        case .missing: "서버에서 \(title) CLI(\(self == .onepassword ? "op" : "bw")) 설치와 실행 경로를 확인하세요."
        case .disabled: "이 직원의 목록에 포함하려면 ‘사용 켜기’를 선택하세요."
        case .locked: "이 직원의 \(title) 공식 로그인과 추가 인증을 확인한 뒤 잠금을 해제하세요. 잠김만으로 계정 인증 만료 여부는 알 수 없습니다."
        case .unlocked: "목록 조회에 동의하면 이 관리자의 항목을 읽기 전용으로 요청합니다."
        }
    }

    var accountGuidance: String {
        let command = self == .onepassword ? "op whoami" : "bw status"
        let field = self == .onepassword ? "user_uuid" : "userId"
        return "계정 인증 미확인 · 소유자가 \(title) 공식 화면에서 직접 인증한 뒤 아래 대조 명령을 실행하세요. 서버의 로컬 터미널에서만 이 직원의 사용자 ID(\(field))를 숨김 입력하면 \(command) 결과와 대조합니다. 비밀번호나 토큰은 입력하지 마세요."
    }

    func ownerCheck(profile: String) -> (environment: String, command: String, verify: String)? {
        guard profile.utf8.allSatisfy({ $0 < 128 }),
              profile.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,63}/) != nil else { return nil }
        let variable = self == .onepassword ? "OP_CONFIG_DIR" : "BITWARDENCLI_APPDATA_DIR"
        let command = "python3 -I scripts/vault/managers/check_manager.py \(profile) \(rawValue)"
        return ("HERMES_HOME 끝 경로는 profiles/\(profile), \(variable)은 $HERMES_HOME/\(rawValue)여야 합니다.",
                command, command + " --verify-owner")
    }

    static let unlockDuration = "해제 기간은 관리자의 만료 정책을 따릅니다. 업무가 끝나거나 연결이 끊겨도 HEJO가 자동으로 다시 잠그지 않습니다."

    func unlockWarning(profile: String) -> String {
        "\(profile) 프로필의 다른 세션도 \(title)을 이용할 수 있습니다. Hermes의 browser_vault 도구는 HEJO 승인 없이 로그인 목록을 조회하고 입력할 수 있습니다. \(Self.unlockDuration)"
    }
}

enum VaultSecurityChange: Identifiable {
    case configure(VaultManager, Bool)
    case unlock(VaultManager)
    case lock(VaultManager)

    var manager: VaultManager {
        switch self {
        case .configure(let manager, _), .unlock(let manager), .lock(let manager): manager
        }
    }

    var title: String {
        switch self {
        case .configure(_, let enabled): enabled ? "사용 켜기" : "사용 끄기"
        case .unlock: "잠금 해제"
        case .lock: "잠그기"
        }
    }

    var id: String { manager.rawValue }

    var needsPassword: Bool {
        if case .unlock = self { return true }
        return false
    }

    func confirmed(by sources: [VaultSource]) -> Bool {
        guard let source = manager.source(in: sources) else { return false }
        switch self {
        case .configure(_, let enabled): return source.enabled == enabled
        case .unlock: return manager.status(in: sources) == .unlocked
        case .lock: return source.installed && !source.unlocked
        }
    }

    func mismatch(in sources: [VaultSource]) -> String {
        let action: String
        switch self {
        case .lock:
            action = "잠금이 확인될 때까지 서버에서 해당 직원의 세션을 점검하세요."
        case .configure:
            action = "서버에서 해당 직원의 설정 저장 권한을 점검하세요."
        case .unlock:
            action = manager.guidance(for: manager.status(in: sources))
        }
        return "\(manager.title) ‘\(title)’ 결과가 확인되지 않았습니다. \(action) 출처를 다시 확인하세요."
    }
}

@MainActor @Observable
final class VaultSecurityState {
    private(set) var sources: [VaultSource] = []
    private(set) var busy = false
    private(set) var errorMessage: String?
    private var sourceProfile: String?
    private var checkedManager: VaultManager?
    private var newlyLocked: Set<VaultManager> = []
    private var checkedRoster: Int?
    private var checkedSecurity: Int?
    private var previous: (manager: VaultManager, status: VaultManager.Status)?
    private var generation = 0

    func previousStatus(for manager: VaultManager) -> VaultManager.Status? {
        previous?.manager == manager ? previous?.status : nil
    }

    private func current(_ model: VaultCoordinator, profile: String) -> Bool {
        sourceProfile == profile && model.profile == profile &&
            checkedRoster == model.rosterRevision && checkedSecurity == model.securityRevision
    }

    func recheckSummary(for manager: VaultManager, model: VaultCoordinator, profile: String) -> String? {
        guard current(model, profile: profile), checkedManager == manager,
              model.errors[profile] == nil else { return nil }
        let result = newlyLocked.contains(manager) ? "잠금 해제됨 → 잠김" : manager.status(in: sources).rawValue
        return "\(profile) · \(manager.title) · Hermes 재확인 결과 \(result) · 계정 인증 미확인"
    }

    func employeeListSummary(model: VaultCoordinator, profile: String) -> String? {
        guard current(model, profile: profile) else { return nil }
        if model.loading.contains(profile) { return "\(profile) · 목록 조회 중" }
        if let error = model.errors[profile] { return "\(profile) · 목록 조회 실패 · \(error)" }
        guard let items = model.items[profile] else { return "\(profile) · 목록 미조회" }
        return items.isEmpty ? "\(profile) · 빈 목록 응답 (0건)" : "\(profile) · 목록 수신 \(items.count)건"
    }

    func listSummary(for manager: VaultManager, model: VaultCoordinator, profile: String) -> String? {
        guard current(model, profile: profile), manager.status(in: sources) == .unlocked else { return nil }
        if model.errors[profile] != nil {
            return "직원 목록 조회 실패 · 이 관리자의 조회 결과를 확인할 수 없습니다."
        }
        guard let count = model.returnedCount(for: manager, profile: profile) else { return nil }
        if count == 0 {
            return "최근 조회 0건 · 목록이 비었거나 조회에 실패했을 수 있습니다."
        }
        return "최근 조회 \(count)건"
    }

    func discard() {
        generation += 1
        busy = false
        sources = []
        sourceProfile = nil
        checkedManager = nil
        newlyLocked = []
        checkedRoster = nil
        checkedSecurity = nil
        previous = nil
        errorMessage = nil
    }

    func run(_ model: VaultCoordinator, profile: String, change: VaultSecurityChange? = nil,
             password: String = "", recheck: VaultManager? = nil) async {
        guard !busy, model.profile == profile, !Task.isCancelled else { return }
        let priorSources = self.current(model, profile: profile) ? sources : []
        let revision = model.securityRevision
        let roster = model.rosterRevision
        discard()
        let current = generation
        guard change == nil ? !model.isChangingSecurity(profile) : model.beginSecurityChange(profile) else {
            errorMessage = "출처 변경이 끝난 뒤 다시 확인하세요."
            return
        }
        busy = true
        // 다시 확인하기 전의 목록 응답이 잠금 확인 뒤 표시되지 않게 한다.
        if recheck != nil {
            // 외부 인증으로 계정이 바뀌어도 sources 응답에는 계정 식별자가 없다.
            model.invalidate(profile)
        } else if change == nil { model.cancel(profile) }
        defer {
            if change != nil { model.endSecurityChange(profile) }
            if generation == current { busy = false }
        }
        func active() -> Bool {
            generation == current && model.profile == profile && model.securityRevision == revision &&
                model.rosterRevision == roster && !Task.isCancelled
        }
        var changeFailure: String?
        if let change {
            do {
                let name = change.manager.rawValue
                switch change {
                case .configure(_, let enabled):
                    try await model.client.vaultSetSource(profile: profile, name: name, enabled: enabled)
                case .unlock:
                    try await model.client.vaultUnlock(profile: profile, name: name, password: password)
                case .lock:
                    try await model.client.vaultLock(profile: profile, name: name)
                }
            } catch {
                if model.handleAccessDenied(error) { return }
                guard active() else { return }
                // 응답이 불확실해도 변경이나 보호 입력을 다시 보내지 않고 출처만 조회한다.
                let message = "\(change.manager.title) ‘\(change.title)’ · \(VaultCoordinator.message(error))"
                switch (change, error as? VaultClientError) {
                case (.unlock(let manager), .failed):
                    let command = manager == .onepassword ? "op" : "bw"
                    changeFailure = "\(manager.title) 잠금 해제 결과를 확인할 수 없습니다. 서버에서 \(command) 실행 경로와 계정 로그인 상태를 점검하세요."
                case (_, .failed), (_, .unavailable), (_, .timedOut):
                    changeFailure = message
                default:
                    errorMessage = message
                    return
                }
            }
        }
        do {
            guard active() else { return }
            let result = try await model.client.vaultSources(profile: profile)
            guard active() else { return }
            if let changeFailure {
                errorMessage = changeFailure
            } else if let change, !change.confirmed(by: result) {
                errorMessage = change.mismatch(in: result)
            }
            if change == nil {
                newlyLocked = Set(VaultManager.allCases.filter {
                    $0.status(in: priorSources) == .unlocked && $0.status(in: result) == .locked
                })
                let incomplete = VaultManager.allCases.contains { $0.status(in: result) == .unknown }
                let staleItems = model.items[profile]?.contains { item in
                    item.backend != "local" && VaultManager(rawValue: item.backend)?.status(in: result) != .unlocked
                } == true
                if incomplete || staleItems || !newlyLocked.isEmpty { model.invalidate(profile) }
            }
            sources = result
            sourceProfile = profile
            checkedManager = recheck
            checkedRoster = roster
            checkedSecurity = revision
        } catch {
            if model.handleAccessDenied(error) { return }
            guard active() else { return }
            if let change {
                // 변경 결과가 불명확할 때 다른 관리자의 이전 값은 설명에만 쓴다.
                for manager in VaultManager.allCases where manager != change.manager {
                    let status = manager.status(in: priorSources)
                    if status != .unknown { previous = (manager, status) }
                }
                let context = changeFailure ?? "\(change.manager.title) ‘\(change.title)’ 응답 후"
                errorMessage = "\(context) 상태 조회에 실패했습니다. \(VaultCoordinator.message(error)) 변경을 반복하기 전에 ‘출처 다시 확인’을 선택하세요."
            } else {
                model.invalidate(profile)
                errorMessage = VaultCoordinator.message(error)
            }
        }
    }
}

struct VaultSecurityView: View {
    let model: VaultCoordinator
    let profile: String

    var body: some View {
        SecurityPanel(model: model, profile: profile).id(profile)
    }
}

private struct SecurityPanel: View {
    let model: VaultCoordinator
    let profile: String
    @Local private var state = VaultSecurityState()
    @Local private var confirmation: VaultSecurityChange? = nil
    @Local private var request: Task<Void, Never>? = nil
    private let accent = Color(red: 0.03, green: 0.40, blue: 0.38)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("출처").font(.title2.bold())
                    Text(profile).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    VaultLockAllButton(model: model) { submit() }.disabled(state.busy)
                    if state.busy {
                        ProgressView().controlSize(.small).accessibilityLabel("출처 확인 중")
                    }
                    Button("출처 다시 확인", systemImage: "arrow.clockwise") { submit() }
                        .disabled(state.busy || model.isChangingSecurity(profile))
                }
                if let message = state.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                if let summary = state.employeeListSummary(model: model, profile: profile) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(summary).privacySensitive()
                            Spacer()
                            if model.loading.contains(profile) {
                                ProgressView().controlSize(.small)
                                Button("조회 취소") { model.cancel(profile) }
                            } else {
                                VaultListConsentButton(model: model, profile: profile)
                            }
                        }
                        Text("로컬과 활성 관리자 항목을 함께 조회합니다. 목록 응답만으로는 관리자별 계정 인증을 확인할 수 없습니다.")
                            .foregroundStyle(.secondary)
                    }
                }
                GroupBox {
                    VStack(spacing: 14) {
                        managerRow(.onepassword)
                        Divider()
                        managerRow(.bitwarden)
                    }.padding(10)
                }
                Text("외부 항목은 읽기 전용입니다. 잠금을 해제하면 같은 직원 프로필의 다른 세션도 사용할 수 있습니다.")
                    .foregroundStyle(.secondary)
                Label("보안 및 복구", systemImage: "lock.shield").font(.headline)
                VStack(alignment: .leading, spacing: 8) {
                    Text("서버에서 키체인 잠금과 원래 키를 확인하세요. 키를 찾지 못하면 초기화하지 말고 기존 백업이나 관리자의 복구 절차를 확인하세요.")
                    Text("승인 기기 교체는 헤드 대화에서 확인하세요. 기기를 교체해도 금고 자료는 복원되지 않습니다.")
                    Text("Hermes 금고 전용 복원은 지원하지 않습니다. ‘출처 다시 확인’은 관리자 상태만 조회합니다.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
        .tint(accent)
        .task { await state.run(model, profile: profile) }
        .onDisappear {
            request?.cancel()
            model.cancel(profile)
            confirmation = nil
            state.discard()
        }
        .sheet(item: $confirmation) { change in
            if change.needsPassword {
                VaultUnlockPrompt(profile: profile, manager: change.manager.rawValue) { password in
                    confirmation = nil
                    submit(change, password: password)
                } onCancel: {
                    confirmation = nil
                }
            } else {
                SecurityConfirmation(change: change, profile: profile) { submit(change) }
            }
        }
    }

    private func submit(_ change: VaultSecurityChange? = nil, password: String = "") {
        request = Task { await state.run(model, profile: profile, change: change, password: password) }
    }

    private func managerRow(_ manager: VaultManager) -> some View {
        let status = manager.status(in: state.sources)
        let source = manager.source(in: state.sources)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(manager.title).font(.headline).frame(width: 110, alignment: .leading)
                Spacer()
                if let source {
                    Button(source.enabled ? "사용 끄기" : "사용 켜기") {
                        confirmation = .configure(manager, !source.enabled)
                    }
                    .accessibilityLabel("\(manager.title) \(source.enabled ? "사용 끄기" : "사용 켜기")")
                    .disabled(!source.enabled && !source.installed)
                    if source.unlocked || status == .locked {
                        let action = source.unlocked ? VaultSecurityChange.lock(manager) : .unlock(manager)
                        Button(action.title) { confirmation = action }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("\(manager.title) \(action.title)")
                    }
                }
            }
            Text(state.busy ? "확인 중" : manager.diagnostics(in: state.sources))
                .foregroundStyle(.secondary)
            if !state.busy {
                if model.profile == profile {
                    DisclosureGroup("서버 소유자 진단 · \(manager.title) · 계정 인증 미확인") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let check = manager.ownerCheck(profile: profile) {
                                Text("직원 동의를 받은 뒤 서버의 직원 전용 환경에서 설정을 대조하세요. \(check.environment)")
                                Text("HEJO 저장소 최상위 폴더에서 실행하세요. 앱은 이 명령을 실행하지 않습니다.")
                                Text(verbatim: check.command).font(.body.monospaced()).textSelection(.enabled)
                                Text(manager.accountGuidance)
                                Text(verbatim: check.verify).font(.body.monospaced()).textSelection(.enabled)
                                Text("owner_match는 CLI 사용자 ID가 일치한다는 뜻입니다. 다른 결과가 나오면 목록을 조회하기 전에 직원 설정과 계정을 확인하세요.")
                                Text("마지막 결과만 확인하세요. 종료 코드 0도 로그인 성공을 보장하지 않습니다. 계정 정보와 진단 출력을 HEJO에 입력하지 마세요.")
                            } else {
                                Text("직원 이름을 진단 도구에서 사용할 수 없습니다. 서버의 등록 이름을 확인하세요.")
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .privacySensitive()
                    }
                }
                if source?.installed == true {
                    Text("계정 인증이 만료됐다면 이 직원의 \(manager.title) 공식 화면에서 다시 인증하세요. 재연결 후 잠금 상태를 확인하면 이전 목록을 지웁니다. 목록은 별도 동의 후 조회하세요.")
                        .foregroundStyle(.secondary)
                    Button("\(manager.title) 인증 후 잠금 상태 확인") {
                        request = Task { await state.run(model, profile: profile, recheck: manager) }
                    }
                    .disabled(model.isChangingSecurity(profile))
                }
                if let result = state.recheckSummary(for: manager, model: model, profile: profile) {
                    Text(result).privacySensitive()
                }
                if let summary = state.listSummary(for: manager, model: model, profile: profile) {
                    Text(summary).privacySensitive()
                }
                if source?.unlocked == true && status != .unlocked {
                    Label("잠금이 해제된 세션이 있습니다. 사용을 마쳤다면 잠그세요.", systemImage: "lock.open")
                }
                if let previous = state.previousStatus(for: manager) {
                    Text("마지막 확인 당시 상태는 ‘\(previous.rawValue)’입니다. 현재 상태는 ‘출처 다시 확인’으로 조회하세요.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(manager.guidance(for: status)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(state.busy)
    }
}

private struct SecurityConfirmation: View {
    let change: VaultSecurityChange
    let profile: String
    let submit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(change.manager.title) · \(change.title)").font(.title2.bold())
            if case .configure = change {
                Text("\(profile) 직원의 Hermes 설정에 저장됩니다. 변경하거나 삭제할 때까지 유지되며 HEJO를 제거해도 남습니다. 사용을 꺼도 잠금은 별도로 확인하세요.")
            } else if case .lock = change {
                Text("\(profile) 프로필의 다른 세션에도 잠금이 적용됩니다.")
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(change.title) {
                    submit()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(change.needsPassword)
            }
        }
        .padding(24).frame(width: 420)
    }
}
