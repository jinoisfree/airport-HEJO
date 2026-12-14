import SwiftUI
import HejoCore

protocol AgentPhotoService: Sendable {
    var studioServerID: String { get }
    func readAgentPhoto(profile: String, access: Data) async throws -> Data?
    func putAgentPhoto(profile: String, access: Data, sealed: Data) async throws
    func deleteAgentPhoto(profile: String, access: Data) async throws
}

extension PluginClient: AgentPhotoService {}

private enum AgentPhotoClientKey: EnvironmentKey {
    static let defaultValue: PluginClient? = nil
}

private enum AgentPhotoStoreKey: EnvironmentKey {
    static let defaultValue: AgentPhotoStore? = nil
}

extension EnvironmentValues {
    var agentPhotoClient: PluginClient? {
        get { self[AgentPhotoClientKey.self] }
        set { self[AgentPhotoClientKey.self] = newValue }
    }

    var agentPhotoStore: AgentPhotoStore? {
        get { self[AgentPhotoStoreKey.self] }
        set { self[AgentPhotoStoreKey.self] = newValue }
    }
}

/// 같은 직원을 표시하는 행끼리만 조회를 공유한다. 마지막 행이 사라지면 사진도 해제된다.
@MainActor
final class AgentPhotoStore {
    static let shared = AgentPhotoStore(keys: AgentPhotoKeychain())
    let keys: any AgentPhotoKeys
    private let sessions = NSMapTable<NSString, AgentPhotoSession>.strongToWeakObjects()

    init(keys: any AgentPhotoKeys) { self.keys = keys }

    func session(for scope: AgentPhotoScope) -> AgentPhotoSession {
        let account = scope.account as NSString
        if let existing = sessions.object(forKey: account) { return existing }
        let session = AgentPhotoSession()
        sessions.setObject(session, forKey: account)
        return session
    }

    func edit(_ action: AgentPhotoSession.Action, session: AgentPhotoSession, profile: String,
              service: () async -> (any AgentPhotoService)?, current: () -> Bool) async {
        await session.run(action, profile: profile, keys: keys, service: service, current: current) { scope, image in
            self.sessions.object(forKey: scope.account as NSString)?.replacePreview(image)
        }
    }
}

enum PhotoFailure: String, Error {
    case keychain = "이 Mac의 키체인에서 사진 열쇠를 사용할 수 없어요."
    case image = "16MB 이하, 6,400만 화소 이하의 JPEG·PNG·HEIC 사진을 선택해 주세요."
    case integrity = "저장된 사진을 확인할 수 없어요. 다시 등록해 주세요."
    case connection = "사진 요청 결과를 확인하지 못했어요. 연결을 확인하고 다시 불러오세요."
}

@MainActor
final class AgentPhotoSession: ObservableObject {
    enum Action { case load, save(URL?), remove }

    @Published private(set) var preview: NSImage?
    @Published private(set) var failure: PhotoFailure?
    @Published private(set) var busy = false
    private var request = UUID()
    private var loaded = false

    fileprivate func replacePreview(_ image: NSImage?) {
        request = UUID()
        busy = false
        failure = nil
        loaded = true
        preview = image
    }

    func loadAvatar(profile: String, keys: any AgentPhotoKeys, client: any AgentPhotoService) async {
        guard !loaded, !busy else { return }
        await run(.load, profile: profile, keys: keys, service: { client }, current: { true })
        if !Task.isCancelled, failure == nil { loaded = true }
    }

    func reset() {
        request = UUID()
        loaded = false
        preview = nil
        failure = nil
        busy = false
    }

    func run(_ action: Action, profile: String, keys: any AgentPhotoKeys,
             service: () async -> (any AgentPhotoService)?, current: () -> Bool,
             didWrite: (AgentPhotoScope, NSImage?) -> Void = { _, _ in }) async {
        if case .save(nil) = action { return }
        if case .load = action { reset() }
        guard !busy, current() else { return }
        let ticket = UUID()
        request = ticket
        busy = true
        failure = nil
        defer { if ticket == request { busy = false } }
        func valid() -> Bool { request == ticket && current() && !Task.isCancelled }
        guard let client = await service(), valid() else {
            if valid() { preview = nil; failure = .connection }
            return
        }
        let scope = AgentPhotoScope(serverID: client.studioServerID, profile: profile)
        func connected() async -> Bool {
            guard valid() else { return false }
            let id = await service()?.studioServerID
            guard valid() else { return false }
            if id == scope.serverID { return true }
            preview = nil
            failure = .connection
            return false
        }
        do {
            var photo: Data?
            if case .save(let url?) = action { photo = try await AgentPhotoImage.prepare(url) }
            guard valid() else { return }
            let crypto = try await AgentPhotoCrypto.resolve(scope: scope, keys: keys, create: photo != nil)
            guard await connected() else { return }
            guard let crypto else {
                preview = nil
                if case .remove = action { failure = .keychain }
                return
            }
            switch action {
            case .load:
                if let sealed = try await client.readAgentPhoto(profile: profile, access: crypto.access) {
                    photo = try crypto.open(sealed)
                }
            case .save:
                guard let photo else { throw PhotoFailure.image }
                try await client.putAgentPhoto(profile: profile, access: crypto.access, sealed: crypto.seal(photo))
            case .remove:
                try await client.deleteAgentPhoto(profile: profile, access: crypto.access)
            }
            guard await connected() else { return }
            preview = photo.flatMap { NSImage(data: $0) }
            if photo != nil && preview == nil { failure = .integrity }
            switch action {
            case .load: break
            case .save, .remove: didWrite(scope, preview)
            }
        } catch {
            guard await connected() else { return }
            failure = error as? PhotoFailure ?? .connection
        }
    }
}

struct AgentPhotoEditor: View {
    @ObservedObject var model: AgentSettingsModel
    @Environment(\.agentPhotoStore) private var store
    @SettingsLocal private var session = AgentPhotoSession()

    init(model: AgentSettingsModel) {
        self.model = model
    }

    var body: some View {
        if let profile = model.profile {
            let selection = model.selection
            let generation = model.studioServerGeneration
            PhotoControls(session: session) { action in
                await (store ?? .shared).edit(action, session: session, profile: profile, service: { await model.studioClient() }) {
                    model.profile == profile && model.selection == selection && model.studioServerGeneration == generation
                }
            }
            .id(selection)
            .onDisappear { session.reset() }
        }
    }
}

private struct PhotoControls: View {
    @ObservedObject var session: AgentPhotoSession
    let run: @MainActor (AgentPhotoSession.Action) async -> Void
    @SettingsLocal private var confirmRemoval = false

    init(session: AgentPhotoSession, run: @escaping @MainActor (AgentPhotoSession.Action) async -> Void) {
        self.session = session
        self.run = run
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image = session.preview {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 52, height: 52).clipShape(Circle()).accessibilityLabel("직원 사진")
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button(session.preview == nil && session.failure != .integrity ? "사진 추가" : "사진 변경") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = AgentPhotoImage.types
                        let url = panel.runModal() == .OK ? panel.url : nil
                        Task { await run(.save(url)) }
                    }
                    .accessibilityIdentifier("settings.agents.photo")
                    .disabled(session.failure == .connection || session.failure == .keychain)
                    if session.preview != nil || session.failure == .integrity {
                        Button("사진 삭제", role: .destructive) { confirmRemoval = true }
                            .accessibilityIdentifier("settings.agents.photo.remove")
                            .confirmationDialog("이 Mac의 직원 사진을 삭제할까요?", isPresented: $confirmRemoval) {
                                Button("사진 삭제", role: .destructive) { Task { await run(.remove) } }
                            }
                    }
                    if session.failure != nil {
                        Button("다시 불러오기") { Task { await run(.load) } }
                    }
                    if session.busy { ProgressView().controlSize(.small) }
                }.disabled(session.busy)
                Text("서버에 암호화해 저장하고 이 Mac에서만 볼 수 있어요. 열쇠를 잃으면 이전 사진은 서버에 남아 복구하거나 삭제할 수 없어요.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let failure = session.failure {
                    Text(failure.rawValue).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .task { await run(.load) }
    }
}
