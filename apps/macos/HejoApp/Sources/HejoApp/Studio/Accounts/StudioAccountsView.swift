import SwiftUI
import HejoCore

struct StudioAccountsView: View {
    @ObservedObject var model: AgentSettingsModel
    @SettingsLocal private var auth = StudioAuthorization()
    @SettingsLocal private var serverID: String? = nil
    @SettingsLocal private var connections: StudioList<StudioConnection>? = nil
    @SettingsLocal private var packages: [StudioPackage] = []
    @SettingsLocal private var message: String? = nil
    @SettingsLocal private var busy = false
    @SettingsLocal private var pending: StudioAccount? = nil
    @SettingsLocal private var loginID: UUID? = nil
    @SettingsLocal private var key = ""
    @SettingsLocal private var stored = false
    @SettingsLocal private var scopes: Set<String> = []

    var body: some View {
        if let profile = model.profile {
            SettingsCard("서비스 연결") {
                if let connections, let serverID {
                    ForEach(connections.items, id: \.service) { entry in
                        HStack {
                            details(entry.service, entry.scopes)
                            Spacer()
                            Button("연결 해제", role: .destructive) {
                                pending = StudioAccount(serverID: serverID, profile: profile, service: entry.service)
                                scopes = []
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
                                scopes = Set(package.scopes)
                                do {
                                    loginID = try auth.begin(account, scopes: scopes)
                                    pending = account
                                } catch { message = "안전한 로그인 창을 열 수 없어요." }
                            }.disabled(!auth.supportsEGO)
                            Button("보안 입력") {
                                let account = StudioAccount(serverID: serverID, profile: profile, service: package.service)
                                do {
                                    stored = try auth.hasKey(account)
                                    scopes = Set(package.scopes)
                                    pending = account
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
                if busy { ProgressView().controlSize(.small) }
                Button("새로고침") { Task { await load(profile) } }
            }
            .disabled(busy)
            .task(id: profile) { await load(profile) }
            .onDisappear { reset() }
            .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { reset() } })) {
                if let account = pending {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(account.profile) · \(account.service)").font(.headline)
                        if scopes.isEmpty {
                            Text("이 에이전트의 연결을 해제하고 저장된 키를 삭제할까요?")
                        } else {
                            Text("요청 범위 · " + scopes.sorted().joined(separator: ", "))
                            if loginID != nil {
                                Text("EGO에서 로그인 창을 닫고 제어권을 반환해 주세요.")
                            } else {
                                Text("서비스 미검증 · 미연결. 로컬 저장만 가능해요.")
                                if !stored { SecureField("API 키", text: $key).privacySensitive() }
                            }
                        }
                        HStack {
                            Button("취소") { reset() }.keyboardShortcut(.cancelAction)
                            if !scopes.isEmpty && loginID == nil {
                                Button(stored ? "로컬 키 삭제" : "키체인에 저장") {
                                    Task { await updateLocalKey(account) }
                                }.disabled(!stored && key.isEmpty)
                            } else {
                                Button(scopes.isEmpty ? "연결 해제" : "확인하고 허용") {
                                    Task { await change(account) }
                                }
                            }
                        }
                    }.padding().disabled(busy).interactiveDismissDisabled(busy)
                }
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
        stored = false
        auth.cancel()
        pending = nil
        loginID = nil
        scopes = []
    }

    private func updateLocalKey(_ account: StudioAccount) async {
        guard !busy else { return }
        busy = true
        defer { busy = false; reset() }
        guard let client = await model.studioClient(), client.studioServerID == account.serverID,
              model.profile == account.profile, pending == account else {
            message = "서버 또는 에이전트가 바뀌었어요. 새로고침해 주세요."
            return
        }
        do {
            if stored { try auth.revoke(account) }
            else { try auth.save(key, account: account) }
            message = stored ? "로컬 키를 삭제했어요." : "키를 저장했어요. 서비스는 미연결 상태예요."
        } catch { message = "키체인 작업에 실패했어요." }
    }

    private func load(_ profile: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        connections = nil
        packages = []
        do {
            guard let client = await model.studioClient() else { throw StudioAuthError.denied }
            let list = try await client.studioConnections(profile: profile)
            guard !Task.isCancelled, model.profile == profile else { return }
            serverID = client.studioServerID
            connections = list
            let catalog = try await client.studioPackages()
            guard !Task.isCancelled, model.profile == profile else { return }
            packages = catalog
        } catch { message = "서비스 목록을 불러올 수 없어요." }
    }

    private func change(_ account: StudioAccount) async {
        guard !busy, let revision = connections?.revision else { return }
        busy = true
        defer { busy = false; reset() }
        do {
            guard let client = await model.studioClient(), client.studioServerID == account.serverID,
                  model.profile == account.profile,
                  pending == account else { throw StudioAuthError.denied }
            let requested = scopes.isEmpty ? nil : scopes.sorted()
            if requested != nil {
                guard let loginID else { throw StudioAuthError.denied }
                try auth.finish(loginID, account: account, scopes: scopes)
            }
            let result = try await client.changeStudioConnection(profile: account.profile,
                service: account.service, scopes: requested, revision: revision)
            guard result.items.first(where: { $0.service == account.service })?.scopes.sorted() == requested
            else { throw StudioAuthError.denied }
            if requested == nil { try auth.revoke(account) }
            connections = result
            message = nil
        } catch {
            message = "연결 변경을 확인할 수 없어요. 새로고침 후 다시 시도해 주세요."
            if error as? StudioAuthError == .storage { message = "키체인에서 키를 삭제할 수 없어요." }
        }
    }
}
