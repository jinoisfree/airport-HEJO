import SwiftUI
import HejoCore

enum VaultManager: String {
    case onepassword, bitwarden

    var title: String { self == .onepassword ? "1Password" : "Bitwarden" }

    func unlockWarning(profile: String) -> String {
        "\(profile) 프로필의 다른 세션도 \(title)을 이용할 수 있습니다. Hermes의 browser_vault 도구는 HEJO 승인 없이 로그인 목록을 조회하고 입력할 수 있습니다."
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
}

@MainActor @Observable
final class VaultSecurityState {
    private(set) var sources: [VaultSource] = []
    private(set) var busy = false
    private(set) var errorMessage: String?

    func run(_ model: VaultCoordinator, profile: String, change: VaultSecurityChange? = nil,
             password: String = "") async {
        guard !busy, model.profile == profile, !Task.isCancelled else { return }
        busy = true
        defer { busy = false }
        errorMessage = nil
        do {
            if let change {
                // 응답을 잃거나 화면에서 이탈해도 이전 목록이 남지 않게 한다.
                model.invalidate(profile)
                let name = change.manager.rawValue
                switch change {
                case .configure(_, let enabled):
                    try await model.client.vaultSetSource(profile: profile, name: name, enabled: enabled)
                case .unlock:
                    try await model.client.vaultUnlock(profile: profile, name: name, password: password)
                case .lock:
                    try await model.client.vaultLock(profile: profile, name: name)
                }
                model.invalidate(profile)
            }
            guard model.profile == profile, !Task.isCancelled else { return }
            let result = try await model.client.vaultSources(profile: profile)
            guard model.profile == profile, !Task.isCancelled else { return }
            if model.items[profile]?.contains(where: { item in
                item.backend != "local" && !result.contains {
                    $0.name == item.backend && $0.enabled && $0.installed && $0.unlocked
                }
            }) == true {
                model.invalidate(profile)
            }
            sources = result
        } catch {
            guard model.profile == profile, !Task.isCancelled else { return }
            sources = []
            errorMessage = VaultCoordinator.message(error)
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
                    if state.busy {
                        ProgressView().controlSize(.small).accessibilityLabel("출처 확인 중")
                    }
                    Button("다시 확인", systemImage: "arrow.clockwise") { submit() }
                        .disabled(state.busy)
                }
                if let message = state.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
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
                    Text("1. 서버 연결과 로그인 상태를 확인하세요. 서버가 금고 기능을 지원하는지도 확인하세요.")
                    Text("2. 서버의 키체인 잠금을 풀고 해당 직원의 비밀번호 관리자 설치와 로그인을 확인하세요.")
                    Text("3. 원래 키가 없으면 초기화하지 말고 기존 백업이나 관리자의 복구 절차를 확인하세요.")
                    Text("키체인 잠금과 키 유실 여부는 여기서 확인할 수 없습니다. 조치 후 ‘다시 확인’으로 출처 상태를 조회하세요.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
        .tint(accent)
        .task { await state.run(model, profile: profile) }
        .onDisappear { request?.cancel(); confirmation = nil }
        .sheet(item: $confirmation) { change in
            SecurityConfirmation(change: change, profile: profile) { password in
                submit(change, password: password)
            }
        }
    }

    private func submit(_ change: VaultSecurityChange? = nil, password: String = "") {
        request = Task { await state.run(model, profile: profile, change: change, password: password) }
    }

    private func managerRow(_ manager: VaultManager) -> some View {
        HStack(spacing: 12) {
            Text(manager.title).font(.headline).frame(width: 110, alignment: .leading)
            if let source = state.sources.first(where: { $0.name == manager.rawValue }) {
                Text(source.installed ? "설치됨" : "미설치").foregroundStyle(.secondary)
                Text(source.enabled ? "사용 중" : "사용 안 함")
                Label(source.unlocked ? "해제됨" : "잠김",
                      systemImage: source.unlocked ? "lock.open" : "lock")
                Spacer()
                Button(source.enabled ? "사용 끄기" : "사용 켜기") {
                    confirmation = .configure(manager, !source.enabled)
                }
                .accessibilityLabel("\(manager.title) \(source.enabled ? "사용 끄기" : "사용 켜기")")
                let action = source.unlocked ? VaultSecurityChange.lock(manager) : .unlock(manager)
                Button(action.title) { confirmation = action }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("\(manager.title) \(action.title)")
                    .disabled(!source.unlocked && (!source.enabled || !source.installed))
            } else {
                Text(state.busy ? "확인 중" : "확인 불가").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .disabled(state.busy)
    }
}

private struct SecurityConfirmation: View {
    let change: VaultSecurityChange
    let profile: String
    let submit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Local private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("\(change.manager.title) · \(change.title)").font(.title2.bold())
            switch change {
            case .configure:
                Text("\(profile) 직원의 Hermes 설정에 저장됩니다. 변경하거나 삭제할 때까지 유지되며 HEJO를 제거해도 남습니다. 사용을 꺼도 잠금은 별도로 확인하세요.")
            case .unlock:
                Text(change.manager.unlockWarning(profile: profile))
                SecureField("마스터 비밀번호", text: $password)
                    .textFieldStyle(.roundedBorder).privacySensitive()
            case .lock:
                Text("\(profile) 프로필의 다른 세션에도 잠금이 적용됩니다.")
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(change.title) {
                    submit(password)
                    password = ""
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(change.needsPassword && password.isEmpty)
            }
        }
        .padding(24).frame(width: 420)
        .onDisappear { password = "" }
    }
}
