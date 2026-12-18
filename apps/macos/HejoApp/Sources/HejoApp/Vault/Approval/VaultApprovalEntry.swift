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
                    Label("직원 금고 · 잠금 요청", systemImage: "lock.circle")
                        .foregroundStyle(palette.cardSubtle)
                }
                .accessibilityIdentifier("chat.vault.limits")
                .accessibilityHint("직원 금고를 직접 관리하거나 잠금 요청을 확인합니다.")
                .popover(isPresented: $showingLimits) {
                    if let model, let client = model.pluginClient, let head = model.head?.profile {
                        let generation = model.avatars.generation
                        VaultApprovalPanel(client: client, head: head, lockChanged: model.headVaultLockChanged) { profile in
                            guard model.avatars.generation == generation, model.head?.profile == head,
                                  model.isHeadSelected, !model.isHeadSpaceReadOnly else { return }
                            showingLimits = false
                            model.openEmployeeVault(profile)
                        }
                        .id(head)
                        .id(generation)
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
    let lockChanged: @MainActor (String, Bool) -> Void
    let openEmployee: @MainActor (String) -> Void
    @Local private var state = VaultApprovalState()
    @Local private var operation: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("직원 금고 직접 관리").font(.headline)
                Text("직원 게이트웨이가 HEJO와 별도로 실행되면 잠금 요청이 여기에 도착하지 않습니다.")
                Text("직접 잠그려면 직원을 선택하고 보안 화면에서 해당 관리자의 ‘잠그기’를 확인하세요. 화면을 열어도 잠금이나 결제가 실행되지 않습니다.")
                    .foregroundStyle(.secondary)
                if !state.employees.isEmpty {
                    Menu("직원 선택 후 보안 화면 열기") {
                        ForEach(state.employees) { employee in
                            Button("\(employee.displayName) · \(employee.profile)") { manage(employee.profile) }
                        }
                    }
                    .accessibilityIdentifier("chat.vault.employee")
                }
                if let notice = state.scopeNotice {
                    Text(notice)
                    Button("직원 다시 조회") {
                        operation = Task { await state.refreshEmployees(client: client, head: head) }
                    }
                }
                Divider()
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
                                VaultRegistrationFields(key: key).id(key.fingerprint)
                                if let registered = state.registration {
                                    VaultRegistrationCheck(key: key, enrolling: !registered)
                                        .id(key.fingerprint + (registered ? "-check" : "-enroll"))
                                }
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
        .task { await state.refreshEmployees(client: client, head: head) }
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

    private func manage(_ profile: String) {
        operation = Task {
            await state.manage(profile, client: client, head: head, open: openEmployee)
        }
    }

    private func card(_ item: VaultChallenge, decision: VaultApprovalState.Decision?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("직원 \(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) 잠금").bold()
            Text("서버 \(item.server) · 요청 \(item.id)")
            if state.employees.contains(where: { $0.profile == item.profile }) {
                Button("이 직원 금고 직접 관리") { manage(item.profile) }
                    .accessibilityHint("서명하거나 요청을 처리하지 않고 직원의 보안 화면을 엽니다.")
            }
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

private struct VaultRegistrationFields: View {
    let key: VaultDeviceKey
    @Local private var feedback: (field: VaultDeviceCopy, success: Bool, id: UUID)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(.publicKey)
            field(.fingerprint)
            if feedback?.success == false {
                Text("복사하지 못했습니다. 값을 선택해 ⌘C를 누르세요.")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: feedback?.id) {
            guard let result = feedback else { return }
            do { try await Task.sleep(for: .seconds(result.success ? 2 : 5)) }
            catch { return }
            if feedback?.id == result.id { feedback = nil }
        }
    }

    private func field(_ field: VaultDeviceCopy) -> some View {
        let isKey = field == .publicKey
        let title = isKey ? "공개키 복사" : "지문 복사"
        let copied = feedback?.field == field && feedback?.success == true
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(isKey ? "공개키 (Base64)" : "SHA-256 지문").bold()
                Spacer()
                Button {
                    feedback = (field, field.copy(key), UUID())
                } label: {
                    Label(copied ? "복사됨" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
                .accessibilityIdentifier("vault.registration.\(field.rawValue).copy")
                .accessibilityLabel(copied ? "\(title) 완료" : title)
            }
            Text(verbatim: isKey ? key.publicKey : key.fingerprint)
                .font(.system(.caption, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

/// 서버 소유자가 터미널에서 시작한 등록과 확인만 처리한다.
private struct VaultRegistrationCheck: View {
    let key: VaultDeviceKey
    let enrolling: Bool
    @Local private var replacement = false
    @Local private var challenge = ""
    @Local private var proof: String? = nil
    @Local private var failed = false
    @Local private var signing: Task<Void, Never>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(enrolling ? "등록 전 기기 소유 확인" : "등록 확인").bold()
            Picker("확인할 내용", selection: $replacement) {
                Text(enrolling ? "새로 등록" : "현재 기기").tag(false)
                Text(enrolling ? "분실 기기 교체" : "교체 후 확인").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(signing != nil)
            .onChange(of: replacement) { _, _ in reset() }
            Text("서버 소유자 터미널에서 다음 명령을 실행하세요.")
            let command = enrolling ? (replacement ? "replace" : "register")
                                    : (replacement ? "verify-replacement" : "verify")
            Text(verbatim: "python3 -I scripts/vault/device \(command)")
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if enrolling {
                Text("서버 소유자가 이 Mac의 공개키와 지문을 직접 대조한 뒤 아래에서 서명하세요. 폐기된 키는 다시 등록할 수 없습니다.")
                if replacement {
                    Text("교체하면 이전 기기의 승인이 폐기됩니다. 분실 기기 지문을 먼저 확인하세요.")
                }
                Text("터미널에서 성공을 확인한 뒤 기기와 요청을 다시 조회하세요.")
            } else {
                Text(replacement
                     ? "보관한 이전 지문과 이 Mac의 지문을 차례로 대조하세요. 이전 키가 폐기됐는지와 새 서명이 유효한지는 터미널에서 확인합니다."
                     : "이 Mac의 지문과 터미널에서 확인할 기기가 일치하는지 대조하세요.")
                Text("확인만 수행합니다. 기기를 변경하거나 잠금을 승인하거나 금고 자료를 복원하지 않습니다.")
                    .foregroundStyle(.secondary)
            }
            if let proof {
                Text("이 응답을 같은 터미널에 입력해 확인하세요. 대화에 붙여넣지 마세요.")
                Text(verbatim: proof).textSelection(.enabled).privacySensitive()
                Button("응답 지우기") { reset() }
            } else {
                TextField("터미널 확인 코드", text: $challenge)
                    .disabled(signing != nil).privacySensitive()
                Button("이 Mac에서 확인 코드 서명") {
                    let code = challenge
                    failed = false
                    signing = Task { @MainActor in
                        do {
                            let signer = VaultDeviceSigner()
                            let response: String
                            if enrolling {
                                response = try await signer.signEnrollment(nonce: code, fingerprint: key.fingerprint)
                            } else {
                                response = try await signer.signRegistration(nonce: code, fingerprint: key.fingerprint)
                            }
                            guard !Task.isCancelled else { return }
                            proof = response
                        } catch {
                            guard !Task.isCancelled else { return }
                            failed = true
                        }
                        challenge = ""
                        signing = nil
                    }
                }.disabled(challenge.isEmpty || signing != nil)
                if failed { Text("서명하지 못했습니다. 확인 코드와 기기 키를 확인하세요.") }
            }
        }
        .task(id: proof) {
            guard proof != nil else { return }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            reset()
        }
        .onDisappear { reset() }
    }

    private func reset() {
        signing?.cancel()
        signing = nil
        challenge = ""
        proof = nil
        failed = false
    }
}
