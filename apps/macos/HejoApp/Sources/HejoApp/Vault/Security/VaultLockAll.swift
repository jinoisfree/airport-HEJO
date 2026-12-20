import HejoCore
import SwiftUI

@MainActor @Observable
final class VaultLockAll {
    let profiles: [String]
    enum Outcome: Equatable {
        case skipped(String)
        case requestFailed(String)
        case pending
        case unconfirmed(String)
        case confirmed

        var summary: String {
            switch self {
            case .skipped: "잠금 미실행"
            case .pending: "확인 중"
            case .requestFailed, .unconfirmed: "잠금 확인 실패"
            case .confirmed: "잠김 확인"
            }
        }

        var reason: String? {
            switch self {
            case let .skipped(message): message
            case let .requestFailed(message): "잠금 응답 미확인 · \(message)"
            case let .unconfirmed(message): "출처 미확인 · \(message)"
            case .pending, .confirmed: nil
            }
        }
    }

    private(set) var outcomes: [String: [VaultManager: Outcome]] = [:]
    enum LockObservation: Equatable {
        case locked, unlocked, failed(String)

        var summary: String {
            switch self {
            case .locked: "조회 당시 잠김 · 실행 여부 미확인"
            case .unlocked: "조회 당시 잠금 해제됨 · 실행 여부 미확인"
            case let .failed(reason): "상태 조회 실패 · \(reason)"
            }
        }
    }

    private(set) var observations: [String: [VaultManager: LockObservation]] = [:]
    private(set) var started = false
    private(set) var running = false
    private var revisions: [String: Int] = [:]
    private var rosterRevision: Int?
    private weak var owner: VaultCoordinator?

    var results: [String: String] {
        outcomes.mapValues { row in
            VaultManager.allCases.compactMap { manager in
                row[manager].map { "\(manager.title) · \($0.summary)" }
            }.joined(separator: "   ")
        }
    }

    init(profiles: [String]) {
        self.profiles = profiles
    }

    private func current(_ model: VaultCoordinator) -> Bool {
        owner === model && rosterRevision == model.rosterRevision && !model.loadingAgents &&
            model.rosterError == nil && profiles == model.agents.map(\.profile)
    }

    func changed(_ model: VaultCoordinator, profile: String) -> Bool {
        guard let revision = revisions[profile] else { return false }
        return revision != model.headLockRevision(for: profile)
    }

    func canRecheck(_ model: VaultCoordinator, profile: String) -> Bool {
        !running && current(model) && revisions[profile] == model.headLockRevision(for: profile) &&
            !model.isChangingSecurity(profile) && !unconfirmed(profile).isEmpty
    }

    private func unconfirmed(_ profile: String) -> [VaultManager] {
        VaultManager.allCases.filter {
            switch outcomes[profile]?[$0] {
            case .pending, .unconfirmed: true
            case .requestFailed: observations[profile]?[$0] != .locked
            default: false
            }
        }
    }

    func run(_ model: VaultCoordinator) async {
        guard !started else { return }
        started = true
        running = true
        owner = model
        rosterRevision = model.rosterRevision
        defer {
            for profile in profiles {
                for manager in VaultManager.allCases where outcomes[profile]?[manager] == nil {
                    outcomes[profile, default: [:]][manager] = .skipped(
                        Task.isCancelled ? "작업 취소" : "직원 목록 또는 접근 권한 변경")
                }
                for manager in VaultManager.allCases where outcomes[profile]?[manager] == .pending {
                    outcomes[profile]?[manager] = .unconfirmed(
                        Task.isCancelled ? "확인 취소" : "직원 목록 또는 접근 권한 변경")
                }
            }
            running = false
        }
        guard Set(profiles).count == profiles.count else { return }
        // 직원별 잠금만으로는 두 번째 작업이 대기 중인 다음 직원을 먼저 잠글 수 있다.
        guard current(model), !Task.isCancelled else { return }
        guard model.beginLockAll() else {
            for profile in profiles {
                for manager in VaultManager.allCases {
                    outcomes[profile, default: [:]][manager] = .skipped("전체 잠금 진행 중")
                }
            }
            return
        }
        defer { model.endLockAll() }
        for profile in profiles { revisions[profile] = model.headLockRevision(for: profile) }
        for profile in profiles {
            guard current(model), !Task.isCancelled else { return }
            guard model.beginSecurityChange(profile, forLockAll: true) else {
                for manager in VaultManager.allCases {
                    outcomes[profile, default: [:]][manager] = .skipped("진행 중인 보안 변경을 확인하세요.")
                }
                continue
            }
            defer { model.endSecurityChange(profile) }
            for manager in VaultManager.allCases {
                guard !Task.isCancelled, current(model) else { return }
                guard revisions[profile] == model.headLockRevision(for: profile) else {
                    outcomes[profile, default: [:]][manager] = .skipped("헤드 잠금 상태 변경")
                    continue
                }
                do {
                    try await model.client.vaultLock(profile: profile, name: manager.rawValue)
                    outcomes[profile, default: [:]][manager] = .pending
                } catch {
                    let denied = model.handleAccessDenied(error)
                    let message = Task.isCancelled ? "작업 취소" : VaultCoordinator.message(error)
                    outcomes[profile, default: [:]][manager] = .requestFailed(message)
                    if denied { return }
                }
            }
            await verify(model, profile: profile)
        }
    }

    func recheck(_ model: VaultCoordinator, profile: String) async {
        guard canRecheck(model, profile: profile), !Task.isCancelled,
              model.beginSecurityChange(profile, forLockAll: true) else { return }
        running = true
        defer {
            model.endSecurityChange(profile)
            running = false
        }
        await verify(model, profile: profile)
    }

    // 상태 조회는 잠금 실행을 입증하지 않는다. 응답 오류는 그대로 남긴다.
    private func verify(_ model: VaultCoordinator, profile: String) async {
        let targets = unconfirmed(profile)
        guard !targets.isEmpty else { return }
        func valid() -> Bool {
            current(model) && revisions[profile] == model.headLockRevision(for: profile)
        }
        let acknowledged = targets.filter { manager in
            if case .requestFailed = outcomes[profile]?[manager] { return false }
            return true
        }
        func failedCheck(_ manager: VaultManager, _ reason: String) {
            if acknowledged.contains(manager) {
                outcomes[profile]?[manager] = .unconfirmed(reason)
            } else {
                observations[profile, default: [:]][manager] = .failed(reason)
            }
        }
        func fail(_ reason: String) {
            for manager in targets { failedCheck(manager, reason) }
        }
        guard !Task.isCancelled else { return fail("확인 취소") }
        guard valid() else { return fail("직원 목록 또는 보안 상태 변경") }
        for manager in acknowledged { outcomes[profile]?[manager] = .pending }
        do {
            let sources = try await model.client.vaultSources(profile: profile)
            guard !Task.isCancelled else { return fail("확인 취소") }
            guard valid() else { return fail("직원 목록 또는 보안 상태 변경") }
            for manager in targets {
                guard let source = manager.source(in: sources) else {
                    failedCheck(manager, "출처 누락 또는 중복")
                    continue
                }
                if !source.installed {
                    failedCheck(manager, "CLI 미설치")
                } else if !acknowledged.contains(manager) {
                    observations[profile, default: [:]][manager] = source.unlocked ? .unlocked : .locked
                } else if VaultSecurityChange.lock(manager).confirmed(by: sources) {
                    outcomes[profile]?[manager] = .confirmed
                } else {
                    outcomes[profile]?[manager] = .unconfirmed("잠금 해제됨")
                }
            }
        } catch {
            if model.handleAccessDenied(error) { return fail("접근 권한 만료") }
            fail(Task.isCancelled ? "확인 취소" : VaultCoordinator.message(error))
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
        .disabled(model.lockingAll || model.loadingAgents || model.rosterError != nil ||
                  profiles.isEmpty || Set(profiles).count != profiles.count)
        .sheet(isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            if let batch = action {
                VStack(alignment: .leading, spacing: 14) {
                    Text("직원 \(batch.profiles.count)명 · 외부 관리자 전체 잠금").font(.title2.bold())
                    Text("아래 직원의 1Password와 Bitwarden을 잠급니다. 다른 세션의 작업이 중단될 수 있습니다. 로컬 금고는 대상에서 제외됩니다.")
                    let summaries = batch.results
                    List(batch.profiles, id: \.self) { profile in
                        VStack(alignment: .leading) {
                            Text(profile).bold()
                            if batch.started {
                                if batch.changed(model, profile: profile) {
                                    Text("헤드에서 보안 상태가 변경되었습니다. 아래 결과는 이전 기록입니다.")
                                        .foregroundStyle(.secondary)
                                }
                                Text(summaries[profile] ?? "대기 중").font(.callout)
                                ForEach(VaultManager.allCases, id: \.self) { manager in
                                    if let reason = batch.outcomes[profile]?[manager]?.reason {
                                        Text("\(manager.title) · \(reason)").font(.callout).foregroundStyle(.secondary)
                                    }
                                    if let observed = batch.observations[profile]?[manager] {
                                        Text("\(manager.title) · \(observed.summary)").font(.callout)
                                    }
                                }
                                if batch.canRecheck(model, profile: profile) {
                                    Button("미확인 출처 다시 확인") {
                                        request = Task { await batch.recheck(model, profile: profile) }
                                    }
                                    .accessibilityLabel("\(profile) 미확인 출처 다시 확인")
                                }
                            }
                        }
                    }.frame(height: 220)
                    if batch.started {
                        Text("다시 확인은 상태만 조회합니다. 잠금 응답이 없으면 조회 당시 잠겨 있어도 실행 성공으로 표시하지 않습니다.")
                    }
                    HStack {
                        if batch.running {
                            ProgressView().controlSize(.small)
                            Button("중단") { request?.cancel() }
                        }
                        Spacer()
                        Button(batch.started ? "닫기" : "취소") { action = nil }
                            .disabled(batch.running).keyboardShortcut(.cancelAction)
                        if !batch.started {
                            Button("전체 잠그기", role: .destructive) {
                                request = Task { await batch.run(model) }
                            }
                            .disabled(model.lockingAll || profiles != batch.profiles || model.loadingAgents || model.rosterError != nil)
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
