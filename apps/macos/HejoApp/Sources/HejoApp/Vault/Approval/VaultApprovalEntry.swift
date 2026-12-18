import HejoCore
import SwiftUI

struct VaultApprovalEntry: View {
    private let model: TerminalModel?
    let openVault: @MainActor () -> Void
    @Local private var showingLimits = false
    @Environment(\.palette) private var palette

    init(model: TerminalModel) {
        self.model = model
        self.openVault = model.openVault
    }

    init(openVault: @escaping @MainActor () -> Void) {
        model = nil
        self.openVault = openVault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(action: openVault) {
                    Label("HEJO Vault 열기", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("chat.vault.open")
                .accessibilityHint("직접 관리할 금고 창을 엽니다. 직원 요청을 승인하지 않습니다.")
                Button {
                    showingLimits.toggle()
                } label: {
                    Label("직원 잠금 요청", systemImage: "lock.circle")
                        .foregroundStyle(palette.cardSubtle)
                }
                .accessibilityIdentifier("chat.vault.limits")
                .accessibilityHint("승인 기기와 직원 잠금 요청을 확인합니다.")
                .popover(isPresented: $showingLimits) {
                    if let model, let client = model.pluginClient, let head = model.head?.profile {
                        VaultApprovalPanel(client: client, head: head, lockChanged: model.headVaultLockChanged).id(head)
                    } else {
                        Text("헤드 연결을 확인하세요.").padding()
                    }
                }
            }
            Text("비밀번호와 카드 정보는 채팅에 쓰지 말고 금고 창에서만 입력하세요.")
                .foregroundStyle(palette.cardSubtle)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}

private struct VaultApprovalPanel: View {
    let client: PluginClient
    let head: String
    let lockChanged: @MainActor (String) -> Void
    @Local private var state = VaultApprovalState()
    @Local private var operation: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("직원 잠금 요청 · 헤드 \(head)").font(.headline)
                HStack {
                    Button("기기와 요청 조회") {
                        operation = Task { await state.refresh(client: client, head: head) }
                    }
                    if state.canCreate {
                        Button("승인 키 만들기") {
                            operation = Task { await state.refresh(client: client, head: head, create: true) }
                        }
                    }
                }
                if state.busy {
                    ProgressView("처리 중").controlSize(.small)
                } else {
                    if let outcome = state.outcome { Text(outcome).bold() }
                    Text(state.status)
                    if let selection = state.selection {
                        card(selection.item, decision: selection.decision)
                    } else {
                        ForEach(state.items) { item in card(item, decision: nil) }
                    }
                    if let key = state.key {
                        DisclosureGroup("기기 등록 정보") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("서버 소유자가 별도 로컬 절차에서 공개키 지문을 대조한 후 등록하거나 폐기합니다.")
                                Text("지문을 이 Mac과 분리해 보관하세요. 분실하면 서버 소유자에게 즉시 폐기를 요청하세요. 기기를 교체한 뒤에는 직원이 새 잠금 요청을 보내야 합니다.")
                                Text("SHA-256 지문").bold()
                                Text(verbatim: key.fingerprint).textSelection(.enabled)
                                Text("공개키 (Base64)").bold()
                                Text(verbatim: key.publicKey).textSelection(.enabled)
                            }.font(.callout)
                        }
                    }
                }
                Divider()
                Text("잠금만 승인할 수 있습니다. 직접 관리는 금고 창에서, 결제 승인은 요청 직원의 대화에서 일반 승인 카드로 진행하세요. 채팅 답변은 승인으로 처리되지 않습니다.")
                Text("Hermes 브라우저 도구는 별도 확인 없이 로그인 목록을 조회하고 입력할 수 있습니다. 잠금을 풀면 같은 프로필의 다른 세션도 금고를 사용할 수 있습니다.")
            }
            .disabled(state.busy)
            .buttonStyle(.bordered)
            .font(.body)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .frame(width: 340, height: 400)
        .task(id: state.items.map(\.expires).min()) {
            guard let deadline = state.items.map(\.expires).min() else { return }
            while !Task.isCancelled {
                let seconds = Double(deadline) - Date().timeIntervalSince1970
                if seconds <= 0 {
                    state.discardExpired(at: Int(Date().timeIntervalSince1970))
                    return
                }
                do { try await Task.sleep(for: .seconds(min(1, seconds))) }
                catch { return }
            }
        }
        .onDisappear { operation?.cancel() }
    }

    private func card(_ item: VaultChallenge, decision: VaultApprovalState.Decision?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("직원 \(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) 잠금").bold()
            Text("서버 \(item.server) · 요청 \(item.id)")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = item.expires - Int(context.date.timeIntervalSince1970)
                if seconds <= 0 {
                    Text("만료됨 · 다시 조회하세요.")
                } else if let decision {
                    Text("\(seconds)초 후 만료 · 이 요청 한 건을 \(decision.title)합니다.")
                    HStack {
                        Button("취소") { state.cancel() }
                        Button("서명하고 \(decision.title)") {
                            operation = Task { await state.confirm(client: client, head: head, lockChanged: lockChanged) }
                        }
                    }
                } else {
                    Text("\(seconds)초 후 만료")
                    HStack {
                        Button("거절") { state.select(item, .deny) }
                        Button("승인") { state.select(item, .approve) }
                    }
                }
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}
