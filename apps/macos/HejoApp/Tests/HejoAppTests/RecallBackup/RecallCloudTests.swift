import CryptoKit
import Foundation
import Testing
@testable import HejoApp

struct RecallCloudTests {
    private let password = "synthetic-passphrase"
    private let payload = Data(repeating: 0x22, count: 32) + Data(#"[["synthetic"]]"#.utf8)
    private let calendar = Calendar(identifier: .gregorian)

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func cleanupRetryDistinguishesMissingFromInvalid() throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let fd = open(url.path, O_DIRECTORY | O_RDONLY)
        defer { close(fd) }
        let name = "sample.hejo"
        let file = url.appendingPathComponent(name)
        try payload.write(to: file)
        #expect(try !RecallICloudDrive.alreadyRemoved(name, in: fd))
        try FileManager.default.removeItem(at: file)
        #expect(try RecallICloudDrive.alreadyRemoved(name, in: fd))
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: url.appendingPathComponent("missing"))
        #expect(throws: Error.self) { try RecallICloudDrive.alreadyRemoved(name, in: fd) }
        #expect(throws: Error.self) { try RecallICloudDrive.alreadyRemoved(name, in: -1) }
    }

    @Test func approvalAndQuarantine() throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = open(url.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        let original = "auto-2026-12-01.bin"
        try RecallBackupFiles.publish(original, data: payload, in: directory)
        #expect(throws: Error.self) { try RecallBackupFiles.current(in: directory) }
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifest = try JSONEncoder().encode(["name": original, "sha256": digest])
        try RecallBackupFiles.publish("current.json", data: manifest, in: directory)
        #expect(try RecallBackupFiles.current(in: directory) == payload)
        let archive = try RecallArchive(password: password)
        let sealed = try archive.seal(payload)
        #expect(try RecallBackupFiles.estimate(in: directory) == Int64(sealed.count))
        #expect(sealed.range(of: payload) == nil)
        #expect(try archive.seal(payload) != sealed)
        #expect(throws: Error.self) {
            try RecallBackupFiles.stage(sealed, password: "incorrect-recovery", in: directory, now: Date())
        }
        var damaged = sealed
        damaged[damaged.count - 1] ^= 1
        #expect(throws: Error.self) {
            try RecallBackupFiles.stage(damaged, password: password, in: directory, now: Date())
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() == [original, "current.json"])
        let manual = try RecallBackupFiles.stage(sealed, password: password, in: directory, now: Date())
        #expect(manual.wholeMatch(of: /manual-[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-f0-9]{32}\.bin/) != nil)
        #expect(try RecallBackupFiles.read(manual, in: directory) == payload)
        #expect(throws: Error.self) { try RecallBackupFiles.publish(original, data: damaged, in: directory) }
        #expect(try RecallBackupFiles.read(original, in: directory) == payload)
        try damaged.write(to: url.appendingPathComponent(original))
        #expect(throws: Error.self) { try RecallBackupFiles.current(in: directory) }
        try FileManager.default.removeItem(at: url.appendingPathComponent(original))
        try FileManager.default.createSymbolicLink(at: url.appendingPathComponent(original),
                                                   withDestinationURL: url.appendingPathComponent(manual))
        #expect(throws: Error.self) { try RecallBackupFiles.current(in: directory) }
    }

    private struct Drive: RecallDrive {
        let directory: URL
        var uploaded = true
        var damaged = false
        var blockRemoval = false

        func upload(_ entry: RecallCloudCycle.Entry, _ data: Data) throws {
            try data.write(to: directory.appendingPathComponent(entry.name), options: .withoutOverwriting)
        }

        func downloadUploaded(_ entry: RecallCloudCycle.Entry) async throws -> Data {
            guard uploaded else { throw RecallCloudError.pending }
            if damaged { return Data([0]) }
            return try Data(contentsOf: directory.appendingPathComponent(entry.name))
        }

        func remove(_ entry: RecallCloudCycle.Entry) throws {
            guard !blockRemoval else { throw RecallCloudError.storage }
            try FileManager.default.removeItem(at: directory.appendingPathComponent(entry.name))
        }
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
    }

    @Test func weeklyVerificationAndRetry() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        let prior = try date(11, 1, 5)
        var cycle = RecallCloudCycle(enabledAt: prior)
        var drive = Drive(directory: url)
        for day in [8, 15] {
            try await cycle.run(now: date(11, day, 3), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        #expect(cycle.completed.count == 2)
        let old = try #require(cycle.completed.last)
        let manual = url.appendingPathComponent("manual.hejo")
        try Data([1]).write(to: manual)
        let now = try date(11, 22, 3)
        for corrupt in [false, true] {
            drive.uploaded = corrupt
            drive.damaged = corrupt
            do {
                try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                                    source: { payload }, save: { _ in })
                Issue.record("원격 확인 실패를 무시함")
            } catch RecallCloudError.pending { #expect(!corrupt) }
              catch RecallCloudError.invalid { #expect(corrupt) }
            #expect(cycle.pending != nil)
            #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent(old.name).path))
        }
        let saved = try JSONEncoder().encode(cycle)
        cycle = try JSONDecoder().decode(RecallCloudCycle.self, from: saved)
        drive.damaged = false
        try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                            source: { throw RecallCloudError.unapproved }, save: { _ in })
        #expect(cycle.pending == nil)
        #expect(cycle.completed.count == 2)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent(old.name).path))
        #expect(try Data(contentsOf: manual) == Data([1]))
    }

    @Test func malformedSnapshotCannotBeUploadedOrStaged() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = open(url.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        let archive = try RecallArchive(password: password)
        let invalid = Data(repeating: 0x22, count: 32) + Data("[[]]".utf8)
        let encrypted = try archive.seal(invalid)
        #expect(throws: RecallCloudError.invalid) {
            try RecallBackupFiles.stage(encrypted, password: password, in: directory, now: Date())
        }
        var cycle = RecallCloudCycle(enabledAt: try date(1, 1, 0))
        do {
            try await cycle.run(now: date(1, 1, 4), calendar: calendar, archive: archive,
                                drive: Drive(directory: url), source: { invalid }, save: { _ in })
            Issue.record("복구 불가능한 자료가 업로드됨")
        } catch RecallCloudError.invalid {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
    }

    @Test func interruptedRetentionRechecksRemoteBeforeDeleting() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle(enabledAt: try date(11, 1, 5))
        var drive = Drive(directory: url)
        for day in [8, 15] {
            try await cycle.run(now: date(11, day, 3), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        let oldest = try #require(cycle.completed.last)
        let now = try date(11, 22, 3)
        do {
            try await cycle.run(now: now, calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { state in
                if state.pending == nil { throw RecallCloudError.keychain }
            })
            Issue.record("검증 결과 저장 실패를 무시함")
        } catch RecallCloudError.keychain {}
        #expect(cycle.pending != nil)
        #expect(cycle.completed.count == 2)
        drive.blockRemoval = true
        do {
            try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                                source: { throw RecallCloudError.unapproved }, save: { _ in })
            Issue.record("만료본 정리 실패를 무시함")
        } catch RecallCloudError.storage {}
        #expect(cycle.completed.count == 3)
        drive.blockRemoval = false
        drive.damaged = true
        do {
            try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                                source: { throw RecallCloudError.unapproved }, save: { _ in })
            Issue.record("정리 재시도 때 손상된 원격본을 무시함")
        } catch RecallCloudError.invalid {}
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent(oldest.name).path))
        drive.damaged = false
        try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                            source: { throw RecallCloudError.unapproved }, save: { _ in })
        #expect(cycle.completed.count == 2)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent(oldest.name).path))
    }

    @Test func monthlyAndRevocation() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle(enabledAt: try date(1, 1, 0))
        let drive = Drive(directory: url)
        var reads = 0
        do {
            try await cycle.run(now: date(1, 1, 4), calendar: calendar, archive: archive, drive: drive, source: {
                reads += 1
                guard reads == 1 else { throw RecallCloudError.unapproved }
                return payload
            }, save: { _ in })
            Issue.record("전송 직전 철회를 무시함")
        } catch RecallCloudError.unapproved {}
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
        for month in 1...13 {
            try await cycle.run(now: date(month, 1, 4), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        #expect(cycle.completed.filter { $0.period == .month }.count == 12)
        #expect(cycle.completed.filter { $0.period == .week }.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).count == 14)
    }

    @Test func missedMonthsExpireByDate() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle(enabledAt: try date(1, 1, 0))
        let drive = Drive(directory: url)
        for month in [1, 13] {
            try await cycle.run(now: date(month, 1, 4), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        let monthly = cycle.completed.filter { $0.period == .month }
        #expect(monthly.count == 1)
        #expect(try monthly.first?.date == date(13, 1, 4))
    }
}
