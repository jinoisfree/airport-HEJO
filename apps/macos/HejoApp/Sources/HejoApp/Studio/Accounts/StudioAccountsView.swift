import SwiftUI
import HejoCore

struct StudioAccountConfirmation: Identifiable {
    enum Action {
        case connect(UUID)
        case disconnect
        case localKey(stored: Bool)
    }

    let id = UUID()
    let selection: UUID
    let account: StudioAccount
    let revision: Int
    let scopes: [String]
    let action: Action

    @MainActor
    func authorizedScopes(using auth: StudioAuthorization) throws -> [String]? {
        switch action {
        case .connect(let login):
            try auth.finish(login, account: account, scopes: Set(scopes))
            return scopes
        case .disconnect: return nil
        case .localKey: throw StudioAuthError.denied
        }
    }

}

struct StudioAccountFlow {
    var pending: StudioAccountConfirmation?
    var operation: UUID?

    mutating func begin(_ request: StudioAccountConfirmation) -> Bool {
        guard operation == nil, pending?.id == request.id else { return false }
        operation = request.id
        return true
    }

    func isCurrent(_ request: StudioAccountConfirmation, selection: UUID, profile: String?,
                   serverID: String?, revision: Int?) -> Bool {
        operation == request.id && pending?.id == request.id && request.selection == selection
            && request.account.profile == profile && request.account.serverID == serverID
            && request.revision == revision
    }
}

struct StudioAccountsView: View {
    @ObservedObject var model: AgentSettingsModel

    var body: some View {
        StudioAccountSelection(model: model, selection: model.selection).id(model.selection)
    }
}

private struct StudioAccountSelection: View {
    @ObservedObject var model: AgentSettingsModel
    let selection: UUID
    @SettingsLocal private var auth = StudioAuthorization()
    @SettingsLocal private var serverID: String? = nil
    @SettingsLocal private var connections: StudioList<StudioConnection>? = nil
    @SettingsLocal private var packages: [StudioPackage] = []
    @SettingsLocal private var message: String? = nil
    @SettingsLocal private var blocked: StudioEnrollment? = nil
    @SettingsLocal private var flow = StudioAccountFlow()
    @SettingsLocal private var key = ""
    private var busy: Bool { flow.operation != nil }

    var body: some View {
        if let profile = model.profile {
            SettingsCard("서비스 연결") {
                if let connections, let serverID {
                    ForEach(connections.items, id: \.service) { entry in
                        HStack {
                            details(entry.service, entry.scopes)
                            Spacer()
                            Button("연결 해제", role: .destructive) {
                                let account = StudioAccount(serverID: serverID, profile: profile, service: entry.service)
                                flow.pending = StudioAccountConfirmation(selection: selection, account: account,
                                    revision: connections.revision, scopes: entry.scopes, action: .disconnect)
                            }
                        }
                    }
                    ForEach(packages.filter { package in
                        !package.service.isEmpty && !package.scopes.isEmpty && !connections.items.contains { $0.service == package.service }
                    }, id: \.sha256) { package in
                        details(package.service, package.scopes)
                        HStack {
                            Button("EGO로 연결") {
                                let account = StudioAccount(serverID: serverID, profile: profile, service: package.service)
                                let scopes = Set(package.scopes)
                                do {
                                    let login = try auth.begin(account, scopes: scopes)
                                    flow.pending = StudioAccountConfirmation(selection: selection, account: account,
                                        revision: connections.revision, scopes: scopes.sorted(), action: .connect(login))
                                } catch { message = "안전한 로그인 창을 열 수 없어요." }
                            }.disabled(!auth.supportsEGO)
                            Button("보안 입력") {
                                let account = StudioAccount(serverID: serverID, profile: profile, service: package.service)
                                do {
                                    let stored = try auth.hasKey(account)
                                    flow.pending = StudioAccountConfirmation(selection: selection, account: account,
                                        revision: connections.revision, scopes: [], action: .localKey(stored: stored))
                                } catch { message = "키체인 상태를 확인할 수 없어요." }
                            }
                        }
                    }
                    if connections.items.isEmpty { Text("연결된 서비스가 없어요.") }
                    if !auth.supportsEGO {
                        Text("EGO에서 사용자에게 제어권을 넘겨도 세션 폐기와 자동화 차단을 확인할 수 없어 로그인을 제한해요. 보안 입력으로 저장한 키는 이 기기의 키체인에만 보관해요.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                if let blocked { StudioEnrollmentNotice(enrollment: blocked, open: model.openStudioDevices) }
                if busy { ProgressView().controlSize(.small) }
                Button("새로고침") { Task { await load(profile) } }
            }
            .disabled(busy || flow.pending != nil)
            .task { await load(profile) }
            .onDisappear { reset() }
            .sheet(item: Binding(get: { flow.pending }, set: { if $0 == nil && flow.pending != nil { reset() } })) { request in
                StudioAccountSheet(request: request, auth: auth, busy: busy,
                    key: Binding(get: { flow.pending?.id == request.id ? key : "" },
                                 set: { if flow.pending?.id == request.id { key = $0 } }),
                    cancel: { if flow.pending?.id == request.id { reset() } },
                    interrupted: {
                        guard flow.pending?.id == request.id, !busy else { return }
                        reset()
                        message = "보호 상태를 확인할 수 없거나 인증 시간이 끝났어요. 다시 연결해 주세요."
                    },
                    submit: { submit(request) })
                    .id(request.id)
            }
            SettingsCard("연결 범위") {
                Text("사용할 에이전트 · \(profile)")
                Text("비밀번호와 API 키는 채팅에 입력하지 마세요. 키는 이 기기의 키체인에만 보관해요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else { Text("에이전트를 선택해 주세요.") }
    }

    private func details(_ service: String, _ scopes: [String]) -> some View {
        VStack(alignment: .leading) {
            Text(service).font(.headline)
            Text(scopes.joined(separator: ", ")).font(.caption)
        }
    }

    private func reset() {
        key = ""
        auth.cancel()
        flow = StudioAccountFlow()
    }

    private func submit(_ request: StudioAccountConfirmation) {
        guard flow.begin(request) else { return }
        Task { await change(request) }
    }

    private func load(_ profile: String) async {
        guard !busy, flow.pending == nil, model.selection == selection, !Task.isCancelled else { return }
        let id = UUID()
        flow.operation = id
        defer { if flow.operation == id { flow.operation = nil } }
        func current() -> Bool { !Task.isCancelled && model.selection == selection && flow.operation == id }
        message = nil
        blocked = nil
        connections = nil
        packages = []
        do {
            guard let client = await model.studioClient() else { throw StudioAuthError.denied }
            guard current() else { return }
            let list = try await client.studioConnections(profile: profile)
            guard current() else { return }
            serverID = client.studioServerID
            connections = list
            let catalog = try await client.studioPackages()
            guard current() else { return }
            packages = catalog
        } catch { if current() { message = "서비스 목록을 불러올 수 없어요." } }
    }

    private func change(_ request: StudioAccountConfirmation) async {
        defer { if flow.operation == request.id { reset() } }
        let account = request.account
        let current: @MainActor () -> Bool = {
            !Task.isCancelled && flow.isCurrent(request, selection: model.selection, profile: model.profile,
                                                serverID: serverID, revision: connections?.revision)
        }
        guard current() else { return }
        do {
            if case .localKey(let stored) = request.action {
                let client = await model.studioClient()
                guard current() else { return }
                guard client?.studioServerID == account.serverID else { throw StudioAuthError.denied }
                if stored { try auth.revoke(account) }
                else { try auth.save(key, account: account) }
                message = stored ? "로컬 키를 삭제했어요." : "키를 저장했어요. 서비스는 미연결 상태예요."
                return
            }
            let scopes = try request.authorizedScopes(using: auth)
            let result = try await model.confirmStudioConnection(profile: account.profile, serverID: account.serverID,
                service: account.service, scopes: scopes, revision: request.revision, isCurrent: current)
            guard current() else { return }
            connections = result
            message = nil
            blocked = nil
            if case .disconnect = request.action {
                do { try auth.revoke(account) }
                catch { message = "서비스 연결은 해제했지만 키체인에서 키를 삭제할 수 없어요." }
            }
        } catch StudioConsentError.notEnrolled(let enrollment) {
            guard current() else { return }
            message = nil
            blocked = enrollment
        } catch {
            guard current() else { return }
            message = "연결 변경을 확인할 수 없어요. 새로고침 후 다시 시도해 주세요."
            if error as? StudioAuthError == .storage { message = "키체인 작업에 실패했어요." }
        }
    }
}

/// 확인창은 세션 상태 신호만 받는다. 서비스 검증과 권한 변경은 명시적으로 제출한 뒤에만 진행한다.
struct StudioAccountSheet: View {
    let request: StudioAccountConfirmation
    let auth: StudioAuthorization
    let busy: Bool
    @Binding var key: String
    let cancel: () -> Void
    let interrupted: () -> Void
    let submit: () -> Void
    @SettingsLocal private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("프로필 · \(request.account.profile)").font(.headline)
            Text("서비스 · \(request.account.service)")
            switch request.action {
            case .connect:
                scopeList("허용할 권한", request.scopes)
                Text(ready ? "제어권이 반환됐어요. 서비스 확인 후 이 프로필에 위 권한을 허용할까요?"
                           : "EGO에서 직접 로그인하고 창을 닫은 뒤 제어권을 반환해 주세요. 인증 중에는 AI가 화면이나 입력을 볼 수 없어요.")
            case .disconnect:
                scopeList("철회할 권한", request.scopes)
                Text("이 프로필의 연결을 해제하고 이 기기에 저장된 키를 삭제할까요?")
            case .localKey(let stored):
                Text("이 기기의 키체인만 변경해요. 서비스 연결이나 권한 부여는 이루어지지 않아요.")
                if !stored {
                    SecureField("API 키", text: $key)
                        .privacySensitive()
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("settings.studio.secureKey")
                }
            }
            HStack {
                Button("취소") {
                    if case .localKey = request.action { key = "" }
                    if case .connect(let id) = request.action { auth.cancel(id) }
                    cancel()
                }.keyboardShortcut(.cancelAction)
                switch request.action {
                case .localKey(let stored):
                    Button(stored ? "로컬 키 삭제" : "키체인에 저장") { submit() }
                        .disabled(!stored && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                case .disconnect:
                    Button("연결 해제", role: .destructive) { submit() }
                case .connect:
                    Button("권한 허용 및 연결") { submit() }
                        .disabled(!ready)
                }
                if busy { ProgressView().controlSize(.small) }
            }
        }.padding().frame(width: 420).disabled(busy).interactiveDismissDisabled(busy)
        .task(id: busy) {
            guard !busy, case .connect(let id) = request.action else { return }
            while !Task.isCancelled {
                do { ready = try auth.checkpoint(id) }
                catch {
                    ready = false
                    if !Task.isCancelled { interrupted() }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
        .onDisappear {
            if case .connect(let id) = request.action { auth.cancel(id) }
            if case .localKey = request.action { key = "" }
        }
    }

    private func scopeList(_ title: String, _ scopes: [String]) -> some View {
        ScrollView {
            Text(title + " · " + scopes.joined(separator: ", "))
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 88)
    }

}
