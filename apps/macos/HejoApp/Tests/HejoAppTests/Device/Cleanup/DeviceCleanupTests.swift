import Darwin
import Foundation
import Testing
@testable import HejoApp

struct DeviceCleanupTests {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var folder: URL { root.appendingPathComponent("Hejo-DeviceCleanup") }

    private func interrupted() throws -> URL {
        let active = try DeviceCleanup.stage(temporaryDirectory: root)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 0)
        let url = folder.appendingPathComponent(active.name)
        #expect(fm.fileExists(atPath: url.path))
        return url // finish 없이 파일 기술자만 닫힌 상태
    }

    @Test func recoversOnlyInterruptedStaging() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let interrupted = try interrupted()
        let active = try DeviceCleanup.stage(temporaryDirectory: root)
        let other = folder.appendingPathComponent(".hejo-" + UUID().uuidString)
        try Data("other".utf8).write(to: other)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 0)
        #expect(!fm.fileExists(atPath: interrupted.path))
        #expect(fm.fileExists(atPath: folder.appendingPathComponent(active.name).path))
        #expect(active.finish())
        #expect(try fm.contentsOfDirectory(atPath: folder.path) == [other.lastPathComponent])
    }

    @Test func preservesSwappedOriginalAndLinks() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let staged = try interrupted()
        let result = root.appendingPathComponent("result")
        let original = Data("original".utf8)
        try original.write(to: result)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: result.path)
        try #require(renamex_np(staged.path, result.path, UInt32(RENAME_SWAP)) == 0)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 1)
        #expect(try Data(contentsOf: staged) == original)
        try fm.moveItem(at: staged, to: root.appendingPathComponent("original"))
        try fm.createSymbolicLink(at: staged, withDestinationURL: result)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 1)
        #expect(try fm.destinationOfSymbolicLink(atPath: staged.path) == result.path)
        try fm.removeItem(at: staged)
        try fm.linkItem(at: result, to: staged)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 1)
        #expect(fm.fileExists(atPath: staged.path))
        try fm.removeItem(at: staged)
        #expect(DeviceCleanup.recover(temporaryDirectory: root) == 0)
        #expect(fm.fileExists(atPath: result.path))
    }

    @Test func refusesUnsafeLedgerDirectory() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(at: folder, withDestinationURL: root)
        #expect(throws: CocoaError.self) { try DeviceCleanup.stage(temporaryDirectory: root) }
        try fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        #expect(throws: CocoaError.self) { try DeviceCleanup.stage(temporaryDirectory: root) }
    }
}
