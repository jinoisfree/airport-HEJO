import AppKit
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallScheduleTests {
    private let source = RecallSource(id: "sample", kind: "claude_app", device: "mac",
                                      state: "waiting", count: 0, model: true, backup: false)

    @Test func eligibleAndRechecked() async {
        let center = NotificationCenter()
        let schedule = RecallSchedule(monitor: RecallMailMonitor(center: center), center: center)
        schedule.select(true)
        schedule.load { request in
            #expect(request == RecallRequest(op: "status"))
            return RecallResponse(revision: 1, storage: "ready", sources: [
                source,
                RecallSource(id: "code", kind: "claude_code", device: "mac",
                             state: "ready", count: 0, model: true, backup: false),
                RecallSource(id: "off", kind: "claude_app", device: "mac",
                             state: "waiting", count: 0, model: false, backup: false),
                RecallSource(id: "forgotten", kind: "claude_app", device: "mac",
                             state: "blocked", count: 0, model: true, backup: false)
            ])
        }
        await schedule.operation?.value
        #expect(schedule.sources == [source])
        schedule.authorize(source, folder: FileManager.default.temporaryDirectory, using: { request in
            #expect(request.op == "status")
            return RecallResponse(revision: 2, storage: "ready", sources: [source])
        }, make: { _, _, _ in
            Issue.record("권한이 바뀐 뒤 예약을 생성함")
            throw CocoaError(.fileWriteNoPermission)
        })
        await schedule.operation?.value
        #expect(schedule.sources.isEmpty && schedule.message != nil)
    }

    @Test func cancelReservation() async throws {
        let files = FileManager.default
        let canonical = try #require(realpath(files.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("recall")
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        #expect(files.createFile(atPath: folder.appendingPathComponent("recall.db").path,
                                 contents: Data(), attributes: [.posixPermissions: 0o600]))
        let call: RecallCall = { _ in RecallResponse(revision: 1, storage: "ready", sources: [source]) }
        let center = NotificationCenter()
        let monitor = RecallMailMonitor(center: center)
        let schedule = RecallSchedule(monitor: monitor, center: center)
        let actions: [() -> Void] = [
            { monitor.stop() }, { schedule.select(false) }, { schedule.dismiss() },
            { center.post(name: .recallPermissionChanged, object: nil) },
            { center.post(name: .recallSessionChanged, object: nil) },
            { center.post(name: NSApplication.willTerminateNotification, object: nil) }
        ]
        for action in actions {
            schedule.select(true)
            schedule.load(using: call)
            await schedule.operation?.value
            let began = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            schedule.authorize(source, folder: folder, using: call) {
                try RecallCronBridge(folder: $0, source: $1, revision: $2, now: began, verify: { _ in true })
            }
            await schedule.operation?.value
            let bridge = try #require(schedule.bridge)
            #expect(bridge.expires.timeIntervalSince(began) == 86_400)
            let request = try Data(contentsOf: folder.appendingPathComponent("cron-request.json"))
            let lease = try JSONSerialization.jsonObject(with: request) as? [String: Any]
            let nonce = try #require(lease?["nonce"] as? String)
            let tick = try JSONSerialization.data(withJSONObject: ["nonce": nonce, "at": Int(began.timeIntervalSince1970)])
            #expect(files.createFile(atPath: folder.appendingPathComponent("cron-tick.json").path,
                                     contents: tick, attributes: [.posixPermissions: 0o600]))
            do {
                _ = try await schedule.due(bridge) { _ in RecallResponse(revision: 2, storage: "ready") }
                Issue.record("다른 기기에서 철회된 예약을 허용했습니다.")
            } catch is CocoaError {}
            schedule.record("started", digest: String(repeating: "a", count: 64), sent: Date())
            #expect(files.fileExists(atPath: folder.appendingPathComponent("mail-event.json").path))
            action()
            #expect(schedule.bridge == nil)
            #expect(try files.contentsOfDirectory(atPath: folder.path) == ["recall.db"])
        }
    }
}
