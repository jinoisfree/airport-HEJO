import SwiftUI
import HejoCore

struct StudioRegistrationView: View {
    @ObservedObject var model: AgentSettingsModel
    let files: [String: Data]
    let snapshot: StudioPublication
    @SettingsLocal private var request: UUID? = nil
    @SettingsLocal private var status = ""

    var body: some View {
        VStack(alignment: .leading) {
            Button("게시본 확인 후 공유 라이브러리에 등록") {
                guard request == nil, let profile = model.profile else { return }
                let id = UUID(), selection = model.selection
                request = id
                status = "원격 게시본을 확인하고 있어요."
                Task {
                    defer { if request == id { request = nil } }
                    do {
                        let registered = try await Self.register(
                            profile: profile, snapshot: snapshot, confirmation: AlertConfirmation(),
                            current: { request == id && model.selection == selection && model.profile == profile },
                            client: { await model.studioClient() },
                            published: { try await StudioPublisher.publishedPackage(files, snapshot: snapshot) })
                        guard request == id else { return }
                        status = registered ? "등록을 확인했어요. 에이전트별 부여는 공유 라이브러리에서 할 수 있어요." : "등록을 취소했어요."
                    } catch {
                        guard request == id else { return }
                        status = "등록을 확인하지 못했어요. 게시본과 서버의 승인·검증 기록, 공유 라이브러리 목록을 확인해 주세요."
                    }
                }
            }.disabled(request != nil || model.profile == nil)
            if !status.isEmpty { Text(verbatim: status) }
        }
        .onChange(of: model.selection) { reset() }
        .onChange(of: files) { reset() }
        .onChange(of: snapshot) { reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        request = nil
        status = ""
    }

    @MainActor
    static func register(profile: String, snapshot: StudioPublication, confirmation: any ConfirmationPrompting,
                         current: @MainActor () -> Bool, client: @MainActor () async -> PluginClient?,
                         published: @MainActor () async throws -> StudioPackage) async throws -> Bool {
        guard current(), let server = await client() else { throw StudioPublisher.Block.changed }
        func checkTarget() async throws {
            guard await client()?.studioServerID == server.studioServerID, current(), !Task.isCancelled
            else { throw StudioPublisher.Block.changed }
        }
        let package = try await published()
        guard package.commit == snapshot.commit, package.sha256 == snapshot.sha256,
              StudioTargets.packageKeys.contains(package.kind), package.kind == snapshot.target
        else { throw StudioPublisher.Block.changed }
        try await checkTarget()
        let message = """
        선택한 프로필  \(profile)
        서버 ID  \(server.studioServerID)
        \(package.kind) · \(package.name) · \(package.version)
        \(StudioTargets.label(for: snapshot.target) ?? snapshot.target) · \(snapshot.remote) · main
        커밋  \(snapshot.commit)
        SHA-256  \(snapshot.sha256)

        서버에 별도 승인·검증 기록이 있어야 등록돼요. 에이전트에게 권한을 부여하지 않아요.
        """
        guard await confirmation.confirm(title: "공유 라이브러리에 등록할까요?", message: message,
                                         confirmTitle: "등록") else { return false }
        guard current(), try await published() == package else { throw StudioPublisher.Block.changed }
        try await checkTarget()
        let catalog = try await server.registerStudioPackage(package)
        try await checkTarget()
        let matches = catalog.filter {
            $0.kind == package.kind && $0.name == package.name && $0.version == package.version
        }
        guard matches == [package] else { throw StudioPublisher.Block.changed }
        return true
    }
}
