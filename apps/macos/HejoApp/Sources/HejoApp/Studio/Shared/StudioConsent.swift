import Foundation
import HejoCore

/// 부여·연결 변경. 사용자가 확인 버튼을 누른 직후에만 부르며, 화면에 보인 값으로 서명해 한 번 보낸다.
extension AgentSettingsModel {
    private func confirmed<T: Sendable>(_ operation: StudioConsent.Operation, profile: String, body: StudioConsent.Body,
                                        serverID: String, isCurrent: @MainActor () -> Bool,
                                        send: @MainActor (PluginClient, StudioConsentProof) async throws -> T) async throws -> T {
        guard let studioSigner else { throw StudioConsentError.unavailable }
        let initial = selection
        func current() -> Bool { selection == initial && self.profile == profile && isCurrent() }
        guard current(), let client = await studioClient(), client.studioServerID == serverID
        else { throw StudioConsentError.changed }
        let proof = try await studioSigner.proof(operation, profile: profile, body: body, server: client)
        guard current(), !Task.isCancelled else { throw StudioConsentError.changed }
        let result = try await send(client, proof)
        guard await studioClient()?.studioServerID == serverID, current() else { throw StudioConsentError.changed }
        return result
    }

    func confirmStudioGrant(profile: String, serverID: String, package: StudioPackage, action: String,
                            revision: Int, isCurrent: @MainActor () -> Bool) async throws -> StudioList<StudioGrant> {
        let result = try await confirmed(.grants, profile: profile, body: .grant(package, action: action, revision: revision),
                                         serverID: serverID, isCurrent: isCurrent) { client, proof in
            try await client.changeStudioGrant(profile: profile, package: package, action: action, revision: revision,
                                               consent: proof)
        }
        let matches = result.items.filter { $0.kind == package.kind && $0.name == package.name }
        guard result.revision == revision + 1,
              action == "revoke" ? matches.isEmpty : matches.map(\.version) == [package.version]
        else { throw StudioConsentError.changed }
        return result
    }

    /// scopes가 nil이면 연결 해제다.
    func confirmStudioConnection(profile: String, serverID: String, service: String, scopes: [String]?,
                                 revision: Int, isCurrent: @MainActor () -> Bool) async throws -> StudioList<StudioConnection> {
        let body: StudioConsent.Body = scopes.map { .connection(service: service, scopes: $0, revision: revision) }
            ?? .disconnection(service: service, revision: revision)
        let result = try await confirmed(scopes == nil ? .disconnect : .connections, profile: profile, body: body,
                                         serverID: serverID, isCurrent: isCurrent) { client, proof in
            try await client.changeStudioConnection(profile: profile, service: service, scopes: scopes, revision: revision,
                                                    consent: proof)
        }
        let matches = result.items.filter { $0.service == service }
        guard result.revision == revision + 1, matches.count == (scopes == nil ? 0 : 1),
              matches.first?.scopes.sorted() == scopes?.sorted() else { throw StudioConsentError.changed }
        return result
    }
}
