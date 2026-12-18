import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct LocalDeviceExecutorTests {
    private func request(_ op: String, _ payload: [String: String], seconds: Double = 30) -> DeviceRequest {
        DeviceRequest(id: "run", profile: "staff", topicID: "topic", deliveryID: "delivery",
                      op: op, payload: payload, expiresAt: Date().timeIntervalSince1970 + seconds,
                      location: "local")
    }

    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test func fixedCommandsOnly() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["date", "uptime", "pwd"] {
            let item = request("command", ["name": name])
            let result = try await LocalDeviceExecutor(root: root, request: item).execute(item)
            #expect(!result.isEmpty)
            if name == "pwd" { #expect(result == ".") }
        }
        for payload in [["name": "date; pwd"], ["name": "pwd", "args": "-P"]] {
            #expect(throws: LocalDeviceExecutor.Failure.denied) {
                try LocalDeviceExecutor(root: root, request: request("command", payload))
            }
        }
    }

    @Test func createReplaceRead() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"),
                                                withIntermediateDirectories: false)
        let path = "docs/note"
        for text in ["before", "after"] {
            let item = request("write", ["path": path, "text": text])
            let executor = try LocalDeviceExecutor(root: root, request: item)
            #expect(executor.replacesExistingFile == (text == "after"))
            _ = try await executor.execute(item)
            #expect(try Data(contentsOf: root.appendingPathComponent(path)) == Data(text.utf8))
        }
        let item = request("read", ["path": path])
        let result = try await LocalDeviceExecutor(root: root, request: item).execute(item)
        #expect(result == "after")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("docs").path) == ["note"])
    }

    @Test func scalarLimit() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = String(repeating: "e\u{301}", count: 2048)
        try Data((text + "x").utf8).write(to: root.appendingPathComponent("note"))
        let item = request("read", ["path": "note"])
        let output = try await LocalDeviceExecutor(root: root, request: item).execute(item)
        #expect(output.unicodeScalars.count == 4096)
        #expect(output == text)
        #expect(throws: LocalDeviceExecutor.Failure.denied) {
            try LocalDeviceExecutor(root: root, request: request("write", ["path": "note", "text": text + "x"]))
        }
    }

    @Test func rejectTraversalAndLinks() throws {
        let fm = FileManager.default
        let base = try folder()
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("work")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let original = base.appendingPathComponent("note")
        try Data("original".utf8).write(to: original)
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: base)
        try fm.createSymbolicLink(at: root.appendingPathComponent("soft"), withDestinationURL: original)
        try fm.linkItem(at: original, to: root.appendingPathComponent("hard"))
        for path in ["../note", "x/../note", "/note", "./note", "alias/note", "soft", "hard", "x\0y"] {
            #expect(throws: LocalDeviceExecutor.Failure.denied) {
                try LocalDeviceExecutor(root: root, request: request("write", ["path": path, "text": "bad"]))
            }
        }
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }

    @Test func conflictBeforeExecution() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appendingPathComponent("note")
        let item = request("write", ["path": "note", "text": "bad"])
        for atomic in [true, false, true] {
            let executor = try LocalDeviceExecutor(root: root, request: item)
            let latest = Data(UUID().uuidString.utf8)
            try latest.write(to: note, options: atomic ? .atomic : [])
            await #expect(throws: LocalDeviceExecutor.Failure.denied) { try await executor.execute(item) }
            #expect(try Data(contentsOf: note) == latest)
        }
    }

    @Test func expiredOrCancelledWrite() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = ["path": "note", "text": "bad"]
        #expect(throws: LocalDeviceExecutor.Failure.timeout) {
            try LocalDeviceExecutor(root: root, request: request("write", payload, seconds: -1))
        }
        let item = request("write", payload)
        let executor = try LocalDeviceExecutor(root: root, request: item)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await executor.execute(item)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
