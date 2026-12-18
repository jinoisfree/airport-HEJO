import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallBridgeTests {
    let source = RecallSource(id: "sample", kind: "claude_app", device: "mac",
                              state: "waiting", count: 0, model: true, backup: false)

    @Test func wakeOnceAndRevoke() throws {
        let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical))
            .appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("recall")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let db = folder.appendingPathComponent("recall.db")
        #expect(FileManager.default.createFile(atPath: db.path, contents: Data(),
                                                attributes: [.posixPermissions: 0o600]))
        let bridge = try RecallCronBridge(folder: folder, source: source, revision: 1, verify: { _ in true })
        #expect(!bridge.pulse())
        let request = folder.appendingPathComponent("cron-request.json")
        let lease = try JSONSerialization.jsonObject(with: Data(contentsOf: request)) as? [String: Any]
        let nonce = try #require(lease?["nonce"] as? String)
        let tick = folder.appendingPathComponent("cron-tick.json")
        let now = Date()
        let json = try JSONSerialization.data(withJSONObject: ["nonce": nonce, "at": Int(now.timeIntervalSince1970)])
        #expect(FileManager.default.createFile(atPath: tick.path, contents: json,
                                                attributes: [.posixPermissions: 0o600]))
        #expect(bridge.pulse(now: now))
        #expect(!bridge.pulse(now: now))
        let digest = String(repeating: "a", count: 64)
        try bridge.record("ready", digest: digest, sent: now)
        let event = folder.appendingPathComponent("mail-event.json")
        #expect(FileManager.default.fileExists(atPath: event.path))
        #expect(throws: (any Error).self) {
            try bridge.record("imported", digest: digest, sent: now)
        }
        bridge.cancel()
        #expect(!bridge.pulse())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["recall.db"])
    }

    @Test func verifiedDownloadRechecksGrant() async throws {
        let request = RecallEgoRequest(id: UUID(), space: "sample", tab: "p1", approved: true,
                                       senderVerified: true, expires: Date().addingTimeInterval(60))
        var operations: [String] = []
        var revision = 1
        let call: RecallCall = { req in
            operations.append(req.op)
            return RecallResponse(revision: revision, storage: "ready", sources: [source])
        }
        let data = Data("[]".utf8)
        _ = try await RecallExportIntake.receive(request, source: source, revision: 1,
            participationConfirmed: true, call: call, download: { _ in ("json", data) })
        #expect(operations == ["status", "status", "ingest"])
        operations.removeAll()
        do {
            _ = try await RecallExportIntake.receive(request, source: source, revision: 1,
                participationConfirmed: true, call: call, download: { _ in revision += 1; return ("json", data) })
            Issue.record("승인 변경 후 전송됨")
        } catch {
            #expect(operations == ["status", "status"])
        }
    }
}
