import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallInboxTransferTests {
    let source = RecallSource(id: "demo", kind: "claude_app", device: "mac",
                              state: "waiting", count: 0, model: false, backup: false)

    @Test func requiresParticipationAndFreshGrantBeforeOpening() async throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical))
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = try RecallInbox(directory: root, verifyVolume: { @Sendable _ in true })
        let payload = Data("[]".utf8)
        try payload.write(to: root.appendingPathComponent("sample.json"))
        #expect(try await inbox.poll() == nil)
        let candidate = try #require(try await inbox.poll())
        var ops: [String] = []
        var revision = 2
        let call: RecallCall = { request in
            ops.append(request.op)
            if request.op == "ingest" {
                #expect(request.confirmed == true)
                #expect(request.data == payload.base64EncodedString())
                #expect(request.source == source.id && request.device == source.device)
            }
            return RecallResponse(revision: revision, storage: "ready", sources: [source])
        }
        func transfer(_ confirmed: Bool, deadline: Date = Date().addingTimeInterval(60)) async throws {
            _ = try await RecallExportIntake.transfer(source: source, revision: 1, expires: deadline,
                                                      participationConfirmed: confirmed, call: call) {
                try await inbox.read(candidate)
            }
        }
        for (confirmed, deadline) in [(false, Date.distantFuture), (true, .distantPast), (true, .distantFuture)] {
            do {
                try await transfer(confirmed, deadline: deadline)
                Issue.record("승인 없이 반영됨")
            } catch {}
        }
        #expect(ops == ["status"])
        revision = 1
        try await transfer(true)
        #expect(ops == ["status", "status", "status", "ingest"])
        #expect(try await inbox.poll() == nil)
    }
}
