import Darwin
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallChatImportTests {
    private let source = RecallSource(id: "demo", kind: "claude_app", device: "test",
                                      state: "waiting", count: 0, model: false, backup: false)
    private var ready: RecallResponse {
        RecallResponse(revision: 4, storage: "ready", sources: [source])
    }

    private func temporary(_ run: (URL) async throws -> Void) async throws {
        let manager = FileManager.default
        let canonical = try #require(realpath(manager.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let url = root.appendingPathComponent("export.json")
        try Data("[]".utf8).write(to: url)
        try await run(url)
    }

    @Test func submitsOnlyOnceWithTwoFreshChecks() async throws {
        try await temporary { url in
            for ext in ["json", "zip"] {
                let file = url.deletingPathExtension().appendingPathExtension(ext)
                let bytes = ext == "zip" ? Data([80, 75, 3, 4, 255]) : Data("[]".utf8)
                try bytes.write(to: file)
                let item = try RecallChatImport(url: file)
                var requests: [RecallRequest] = []
                let call: RecallCall = { request in
                    requests.append(request)
                    if request.op == "ingest" { return RecallResponse(revision: 5, storage: "ready") }
                    return ready
                }
                let result = try await item.submit(source: source, revision: 4, confirmed: true, call: call)
                #expect(result.revision == 5)
                do {
                    _ = try await item.submit(source: source, revision: 4, confirmed: true, call: call)
                    Issue.record("중복 제출 허용")
                } catch is CocoaError {}
                #expect(requests == [RecallRequest(op: "status"), RecallRequest(op: "status"),
                    RecallRequest(op: "ingest", revision: 4, source: "demo", device: "test",
                                  format: ext, data: bytes.base64EncodedString(), confirmed: true)])
            }
        }
    }

    @Test func rejectsUnconfirmedOrReplacedSelectionBeforeCalling() async throws {
        try await temporary { url in
            let call: RecallCall = { _ in
                Issue.record("참여 미확인 또는 파일 교체 후 호출")
                return ready
            }
            for confirmed in [false, true] {
                let item = try RecallChatImport(url: url)
                if confirmed {
                    try Data("[]".utf8).write(to: url, options: .atomic)
                    #expect(throws: CocoaError.self) { try item.verifyVersion() }
                }
                do {
                    _ = try await item.submit(source: source, revision: 4, confirmed: confirmed, call: call)
                    Issue.record("유효하지 않은 선택 허용")
                } catch is CocoaError {}
            }
        }
    }

    @Test func refusesRevocationOrReplacementDuringGrantChecks() async throws {
        try await temporary { url in
            for check in [1, 2] {
                for replace in [false, true] {
                    let item = try RecallChatImport(url: url)
                    var ops: [String] = []
                    do {
                        _ = try await item.submit(source: source, revision: 4, confirmed: true) { request in
                            ops.append(request.op)
                            guard ops.count == check else { return ready }
                            if replace {
                                try Data("{}".utf8).write(to: url, options: .atomic)
                                return ready
                            }
                            return RecallResponse(revision: 4, storage: "ready")
                        }
                        Issue.record("승인 철회 또는 파일 교체 후 전송")
                    } catch is CocoaError {}
                    #expect(ops == Array(repeating: "status", count: check))
                }
            }
        }
    }

    @Test func cancellationDuringFinalCheckStopsSubmission() async throws {
        try await temporary { url in
            let item = try RecallChatImport(url: url)
            var ops: [String] = []
            let operation = Task { @MainActor in
                try await item.submit(source: source, revision: 4, confirmed: true) { request in
                    ops.append(request.op)
                    if ops.count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    return ready
                }
            }
            do {
                _ = try await operation.value
                Issue.record("취소 후 전송")
            } catch is CancellationError {}
            #expect(ops == ["status", "status"])
        }
    }

    @Test func rejectsInvalidFilesAtSelection() async throws {
        try await temporary { url in
            let other = url.appendingPathExtension("jsonl")
            try Data("[]".utf8).write(to: other)
            #expect(throws: CocoaError.self) { try RecallChatImport(url: other) }
            let link = url.appendingPathExtension("zip")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            #expect(throws: CocoaError.self) { try RecallChatImport(url: link) }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 32 * 1024 * 1024)
            _ = try RecallChatImport(url: url)
            try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
            #expect(throws: CocoaError.self) { try RecallChatImport(url: url) }
        }
    }
}
