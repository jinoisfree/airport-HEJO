import HejoCore
import SwiftUI

struct VaultApprovalEntry: View {
    /// 채팅 안(`requestsOnly`)은 요청 알림·카드·결과만, 라이트 팝오버(`full`)는 금고 열기·승인 요청 버튼과 안내문까지 그린다.
    enum Style { case requestsOnly, full }
    private let style: Style
    private let model: TerminalModel?
    let openVault: @MainActor () -> Void
    @Local private var showingLimits = false
    @Local private var pendingEmployee: String? = nil
    private let state: VaultApprovalState
    @Environment(\.palette) private var palette

    init(model: TerminalModel, style: Style = .requestsOnly) {
        self.style = style
        self.model = model
        state = model.vaultApproval
        self.openVault = model.openVault
    }

    init(openVault: @escaping @MainActor () -> Void, style: Style = .requestsOnly) {
        self.style = style
        model = nil
        state = VaultApprovalState()
        self.openVault = openVault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(action: openVault) {
                    Label("금고 열기", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("chat.vault.open")
                .accessibilityHint("설정의 금고 탭을 엽니다. 직원 요청을 승인하지 않습니다.")
                Button {
                    showingLimits.toggle()
                } label: {
                    Label("직원 금고 · 승인 요청", systemImage: "lock.circle")
                        .foregroundStyle(palette.cardSubtle)
                }
                .accessibilityIdentifier("chat.vault.limits")
                .accessibilityHint("직원 금고를 직접 관리하거나 승인 요청을 확인합니다.")
                // 터미널과 본인 인증 창으로 전환해도 입력과 서명 작업을 유지한다.
                .sheet(isPresented: $showingLimits, onDismiss: {
                    state.registering = false
                    state.cancel()
                    // 설정은 창에 붙은 시트가 없어야 열린다. 패널이 닫힌 뒤 직원 금고로 이동한다.
                    if let profile = pendingEmployee {
                        pendingEmployee = nil
                        model?.openEmployeeVault(profile)
                    }
                }) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("직원 금고 · 승인 요청").font(.headline)
                            Spacer()
                            Button("닫기") { showingLimits = false }
                                .buttonStyle(.bordered)
                                .keyboardShortcut(.cancelAction)
                        }.padding()
                        Divider()
                        if let model, let client = model.pluginClient, let head = model.head?.profile {
                            let generation = model.avatars.generation
                            VaultApprovalPanel(client: client, head: head, lockChanged: model.headVaultLockChanged,
                                               state: state) { profile in
                                guard model.vaultApproval === state, model.avatars.generation == generation, model.head?.profile == head,
                                      model.isHeadSelected, !model.isHeadSpaceReadOnly else { return }
                                pendingEmployee = profile
                                showingLimits = false
                            }
                            .id(head)
                            .id(generation)
                            .id(ObjectIdentifier(state))
                        } else {
                            Text("헤드 연결을 확인하세요.").padding()
                        }
                    }
                    .frame(width: 500)
                }
            }
            // 카드 입력 허용은 헤드 채팅에 바로 카드로 띄운다. 다른 금고 요청은 아래 줄에서 패널로 연다.
            if !showingLimits, let model, let client = model.pluginClient, let head = model.head?.profile {
                ForEach(state.items.filter { $0.consent != nil }) { item in
                    VaultConsentCard(item: item, client: client, head: head, state: state,
                                     displayName: { StaffNames.displayName(of: $0, model: model) })
                        .id(item.id)
                }
                if let result = state.consentOutcome {
                    let requester = VaultApprovalRequest.consentRequester(
                        profile: result.profile, head: head, displayName: StaffNames.displayName(of: result.profile, model: model))
                    Label("카드 입력 허용 · \(requester) · \(result.text)",
                          systemImage: "creditcard")
                        .accessibilityIdentifier("chat.vault.consent.result")
                }
            }
            if state.items.contains(where: { $0.consent == nil }), !showingLimits {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let now = Int(context.date.timeIntervalSince1970)
                    if let item = state.items.first(where: { $0.expires > now && $0.consent == nil }) {
                        HStack {
                            Label("\(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) \(item.title) 요청",
                                  systemImage: "lock.shield").bold()
                            Text("요청 만료까지 \(VaultApprovalRequest.remainingText(item.expires - now))").monospacedDigit()
                            Spacer()
                            Button("요청 확인 (\(state.pendingCount))") { showingLimits = true }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("chat.vault.pending")
                        }
                        .padding(8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Text("비밀번호와 카드 정보는 채팅에 쓰지 말고 금고의 보호된 입력란에만 입력하세요.")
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
    @Bindable var state: VaultApprovalState
    let openEmployee: @MainActor (String) -> Void
    @Local private var operation: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let outcome = state.outcome, !state.busy, state.selection == nil {
                    Text("직전 처리 결과 · \(outcome)").bold()
                }
                if !state.busy && (state.outcome != nil || !state.items.isEmpty || !state.results.isEmpty) {
                    Text("이 화면에서는 요청자가 아직 기다리는지, 업무를 재개했는지 확인할 수 없습니다. 업무 결과는 대화에서 확인하세요.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !state.busy {
                    if let selection = state.selection {
                        card(selection.item, decision: selection.decision)
                    } else {
                        ForEach(state.items) { item in
                            if item.consent != nil {
                                VaultConsentCard(item: item, client: client, head: head, state: state).id(item.id)
                            } else {
                                card(item, decision: nil)
                            }
                        }
                    }
                }
                Text("직원 금고 직접 관리").font(.headline)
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
                Text("금고 승인 요청 · 헤드 \(head)").font(.headline)
                Text("연결 중에는 새 요청을 자동으로 확인합니다. 요청은 최대 60초(카드 입력 허용은 60분) 동안 유효합니다.")
                    .foregroundStyle(.secondary)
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
                    Text(state.status)
                    if let notice = state.loadNotice { Text(notice).foregroundStyle(.secondary) }
                    if !state.results.isEmpty {
                        DisclosureGroup("최근 금고 요청과 처리 결과") {
                            if state.results.contains(where: \.needsLockCheck) {
                                Text("해제 이력은 현재 잠금 상태를 보여 주지 않습니다. \(VaultManager.unlockDuration)")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(state.results, id: \.self) { result in
                                VStack(alignment: .leading) {
                                    Text(result.profile == head ? "헤드 본인 · \(result.summary)" : result.summary)
                                    Text(Date(timeIntervalSince1970: TimeInterval(result.at)), format: .dateTime)
                                        .font(.caption).foregroundStyle(.secondary)
                                    if result.needsLockCheck && state.employees.contains(where: { $0.profile == result.profile }) {
                                        Button("\(result.profile) 잠금 상태 확인") { manage(result.profile) }
                                            .accessibilityHint("직원의 보안 화면을 엽니다. 잠그려면 관리자를 직접 선택하세요.")
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    if !state.requestStatus.isEmpty {
                        DisclosureGroup("직원별 요청 도구 연결 상태") {
                            if let notice = state.deliveryNotice {
                                Text(notice).font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(state.employees) { employee in
                                if let status = state.requestStatus[employee.profile] {
                                    LabeledContent("\(employee.displayName) · \(employee.profile)", value: status)
                                }
                            }
                        }
                    }
                    if let key = state.key {
                        DisclosureGroup("기기 등록 정보", isExpanded: $state.registering) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("서버 소유자가 별도 로컬 절차에서 공개키 지문을 대조한 후 등록하거나 폐기합니다.")
                                Text("지문을 이 Mac과 분리해 보관하세요. 분실하면 서버 소유자에게 즉시 폐기를 요청하세요. 기기를 교체한 뒤에는 직원이 새 잠금 요청을 보내야 합니다.")
                                VaultRegistrationFields(key: key).id(key.fingerprint)
                                if let registered = state.registration {
                                    VaultRegistrationView(key: key, enrolling: !registered)
                                        .id(key.fingerprint + (registered ? "-check" : "-enroll"))
                                }
                            }.font(.callout)
                        }
                    }
                }
                Divider()
                Text("잠금, 잠금 해제, 카드 입력 허용을 승인할 수 있습니다. 로그인 입력 요청은 거절만 할 수 있습니다. 채팅 답변은 승인으로 처리되지 않습니다.")
                Text("Hermes 브라우저 도구는 별도 확인 없이 로그인 목록을 조회하고 입력할 수 있습니다. 잠금을 풀면 같은 프로필의 다른 세션도 금고를 사용할 수 있습니다.")
            }
            .disabled(state.busy)
            .buttonStyle(.bordered)
            .font(.body)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .frame(height: 480)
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
        .sheet(item: Binding(get: { state.unlockPrompt }, set: {
            if $0 == nil && state.unlockPrompt != nil { state.cancelSelection() }
        })) { item in
            VaultUnlockPrompt(profile: item.profile, manager: item.manager) { password in
                operation = Task {
                    guard state.unlockPrompt == item else { return }
                    await state.confirm(client: client, head: head, password: password, lockChanged: lockChanged)
                }
            } onCancel: { state.cancelSelection() }
        }
        .onDisappear {
            operation?.cancel()
            state.registering = false
            state.cancel()
        }
    }

    private func manage(_ profile: String) {
        operation = Task {
            await state.manage(profile, client: client, head: head, open: openEmployee)
        }
    }

    private func card(_ item: VaultApprovalRequest, decision: VaultApprovalState.Decision?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("직원 \(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) \(item.title)").bold()
            Text("서버 \(item.server) · 요청 \(item.id)")
            if item.action == "vault.unlock" {
                Text("이 직원의 다른 세션도 금고를 사용할 수 있습니다. \(VaultManager.unlockDuration)")
            } else if let notice = item.blockedNotice {
                Text(notice)
            } else if !item.canApprove {
                Text("이 버전에서 승인할 수 없는 요청입니다.")
            }
            if state.employees.contains(where: { $0.profile == item.profile }) {
                Button("이 직원 금고 직접 관리") { manage(item.profile) }
                    .accessibilityHint("서명하거나 요청을 처리하지 않고 직원의 보안 화면을 엽니다.")
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = item.expires - Int(context.date.timeIntervalSince1970)
                if seconds <= 0 {
                    Text("승인 요청이 만료되었습니다.")
                } else if let decision {
                    Text("승인 요청 만료까지 \(VaultApprovalRequest.remainingText(seconds)) · 이 요청 한 건을 \(decision.title)합니다.")
                    if decision == .approve {
                        Text("직원이 대기를 끝냈어도 승인하면 금고 \(item.title) 작업이 실행될 수 있습니다.")
                    }
                    if decision == .deny && item.canApprove {
                        Text("거절해도 금고의 잠금 상태는 바뀌지 않습니다.")
                    }
                    HStack {
                        Button("취소") { state.cancelSelection() }
                        Button("서명하고 \(decision.title)") {
                            operation = Task { await state.confirm(client: client, head: head, lockChanged: lockChanged) }
                        }
                    }
                } else {
                    Text("승인 요청 만료까지 \(VaultApprovalRequest.remainingText(seconds))")
                    HStack {
                        Button("거절") { state.select(item, .deny) }
                        if item.canApprove {
                            Button("승인") { state.select(item, .approve) }
                        }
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
