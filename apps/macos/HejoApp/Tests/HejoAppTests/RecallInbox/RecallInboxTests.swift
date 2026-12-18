import Foundation
import Testing
@testable import HejoApp

struct RecallInboxTests {
    private func temporaryFolder(_ test: (URL) async throws -> Void) async throws {
        let manager = FileManager.default
        let canonical = try #require(realpath(manager.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        try await test(folder)
    }

    private func arm(_ folder: URL) throws -> RecallInbox {
        try RecallInbox(directory: folder, verifyVolume: { _ in true })
    }

    @Test func newAndStableOnly() async throws {
        try await temporaryFolder { folder in
            let old = folder.appendingPathComponent("old.json")
            try Data([1]).write(to: old)
            let inbox = try arm(folder)
            try FileManager.default.moveItem(at: old, to: folder.appendingPathComponent("renamed.json"))
            try Data([2]).write(to: folder.appendingPathComponent("progress.zip.download"))
            #expect(try await inbox.poll() == nil)
            let new = folder.appendingPathComponent("export.ZIP")
            try Data([3]).write(to: new)
            #expect(try await inbox.poll() == nil)
            let bytes = Data([3, 4])
            try bytes.write(to: new)
            #expect(try await inbox.poll() == nil)
            let candidate = try #require(try await inbox.poll())
            #expect(candidate.name == "export.ZIP")
            #expect(candidate.size == 2)
            let result = try await inbox.read(candidate)
            #expect(result.format == "zip")
            #expect(result.data == bytes)
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.read(candidate) }
            #expect(try await inbox.poll() == nil)
            #expect(try Data(contentsOf: new) == bytes)
        }
    }

    @Test func cannotTransferApprovalOrReplaceFile() async throws {
        try await temporaryFolder { folder in
            let first = try arm(folder)
            let second = try arm(folder)
            let file = folder.appendingPathComponent("export.json")
            try Data([1]).write(to: file)
            _ = try await first.poll()
            _ = try await second.poll()
            let candidate = try #require(try await first.poll())
            let other = try #require(try await second.poll())
            await #expect(throws: RecallInbox.Failure.self) { try await second.read(candidate) }
            try Data([2]).write(to: file, options: .atomic)
            await #expect(throws: RecallInbox.Failure.self) { try await second.read(other) }
            #expect(try await second.poll() == nil)
        }
    }

    @Test func multipleFilesInvalidateApproval() async throws {
        try await temporaryFolder { folder in
            let inbox = try arm(folder)
            try Data([1]).write(to: folder.appendingPathComponent("first.json"))
            _ = try await inbox.poll()
            let candidate = try #require(try await inbox.poll())
            try Data([2]).write(to: folder.appendingPathComponent("second.zip"))
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.read(candidate) }
        }
    }

    @Test func rejectLinksAndOversize() async throws {
        try await temporaryFolder { folder in
            let manager = FileManager.default
            let inbox = try arm(folder)
            let file = folder.appendingPathComponent("source")
            let link = folder.appendingPathComponent("export.json")
            try Data([1]).write(to: file)
            try manager.createSymbolicLink(at: link, withDestinationURL: file)
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.poll() }
            try manager.removeItem(at: link)
            try manager.linkItem(at: file, to: link)
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.poll() }
            try manager.removeItem(at: file)
            let handle = try FileHandle(forWritingTo: link)
            try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
            try handle.close()
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.poll() }
        }
    }

    @Test func rejectUnverifiedOrReplacedFolder() async throws {
        try await temporaryFolder { folder in
            let manager = FileManager.default
            let directory = folder.appendingPathComponent("inbox")
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            #expect(throws: RecallInbox.Failure.self) {
                try RecallInbox(directory: directory, verifyVolume: { _ in false })
            }
            let inbox = try arm(directory)
            let moved = folder.appendingPathComponent("moved")
            try manager.moveItem(at: directory, to: moved)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            await #expect(throws: RecallInbox.Failure.self) { try await inbox.poll() }
            let alias = folder.appendingPathComponent("alias")
            try manager.createSymbolicLink(at: alias, withDestinationURL: directory)
            #expect(throws: RecallInbox.Failure.self) { try arm(alias) }
        }
    }
}
