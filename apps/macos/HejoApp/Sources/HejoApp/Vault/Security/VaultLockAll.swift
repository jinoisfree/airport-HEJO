import HejoCore
import SwiftUI

@MainActor @Observable
final class VaultLockAll {
    let profiles: [String]
    private(set) var results: [String: String] = [:]
    private(set) var started = false
    private(set) var running = false

    init(profiles: [String]) {
        self.profiles = profiles
    }

    func run(_ model: VaultCoordinator) async {
        guard !started else { return }
        started = true
        running = true
        defer { running = false }
        for profile in profiles {
            guard !Task.isCancelled else { return }
            guard model.beginSecurityChange(profile, forLockAll: true) else {
                results[profile] = "잠금 미실행 · 직원 목록과 진행 중인 변경을 확인하세요."
                continue
            }
            defer { model.endSecurityChange(profile) }
            var acknowledged: Set<VaultManager> = []
            for manager in VaultManager.allCases {
                guard !Task.isCancelled else { return }
                do {
                    try await model.client.vaultLock(profile: profile, name: manager.rawValue)
                    acknowledged.insert(manager)
                } catch {
                    if model.handleAccessDenied(error) { return }
                    // 하나가 실패해도 다른 관리자 잠금을 시도하고 아래에서 실패 대상을 표시한다.
                }
            }
            guard !Task.isCancelled else { return }
            do {
                let sources = try await model.client.vaultSources(profile: profile)
                guard !Task.isCancelled else { return }
                results[profile] = VaultManager.allCases.map { manager in
                    let confirmed = acknowledged.contains(manager) && VaultSecurityChange.lock(manager).confirmed(by: sources)
                    return "\(manager.title) · \(confirmed ? "잠김 확인" : "잠금 확인 실패")"
                }.joined(separator: "   ")
            } catch {
                if model.handleAccessDenied(error) || Task.isCancelled { return }
                results[profile] = "잠금 확인 실패 · \(VaultCoordinator.message(error))"
            }
        }
    }
}

struct VaultLockAllButton: View {
    let model: VaultCoordinator
    var onFinish: () -> Void = {}
    @Local private var action: VaultLockAll? = nil
    @Local private var request: Task<Void, Never>? = nil

    var body: some View {
        let profiles = model.agents.map(\.profile)
        Button("전체 잠금", systemImage: "lock") {
            action = VaultLockAll(profiles: profiles)
        }
        .disabled(model.loadingAgents || profiles.isEmpty || Set(profiles).count != profiles.count)
        .sheet(isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            if let batch = action {
                VStack(alignment: .leading, spacing: 14) {
                    Text("직원 \(batch.profiles.count)명 · 외부 관리자 전체 잠금").font(.title2.bold())
                    Text("아래 직원의 1Password와 Bitwarden을 잠급니다. 다른 세션의 작업이 중단될 수 있습니다. 로컬 금고는 대상에서 제외됩니다.")
                    List(batch.profiles, id: \.self) { profile in
                        VStack(alignment: .leading) {
                            Text(profile).bold()
                            if batch.started {
                                Text(batch.results[profile] ?? "확인 중").font(.callout)
                            }
                        }
                    }.frame(height: 220)
                    if batch.started {
                        Text("잠금이 확인되지 않은 직원은 ‘보안과 복구’에서 출처를 다시 확인하세요.")
                    }
                    HStack {
                        if batch.running { ProgressView().controlSize(.small) }
                        Spacer()
                        Button(batch.started ? "닫기" : "취소") { action = nil }
                            .disabled(batch.running).keyboardShortcut(.cancelAction)
                        if !batch.started {
                            Button("전체 잠그기", role: .destructive) {
                                request = Task { await batch.run(model) }
                            }
                        }
                    }
                }
                .padding(24).frame(width: 510).privacySensitive()
                .interactiveDismissDisabled(batch.running)
                .onDisappear {
                    request?.cancel()
                    if batch.started { onFinish() }
                }
            }
        }
    }
}
