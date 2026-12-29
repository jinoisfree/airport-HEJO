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
        #expect(throws: RecallCloudError.unapproved) { try RecallBackupFiles.current(.conversations, in: directory) }
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifest = try JSONEncoder().encode(["name": original, "sha256": digest])
        try RecallBackupFiles.publish("current.json", data: manifest, in: directory)
        #expect(try RecallBackupFiles.current(.conversations, in: directory) == payload)
        let archive = try RecallArchive(password: password)
        let sealed = try archive.seal(payload)
        #expect(try RecallBackupFiles.estimate(.conversations, in: directory) == Int64(sealed.count))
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
        #expect(throws: RecallCloudError.invalid) { try RecallBackupFiles.current(.conversations, in: directory) }
        try FileManager.default.removeItem(at: url.appendingPathComponent(original))
        try FileManager.default.createSymbolicLink(at: url.appendingPathComponent(original),
                                                   withDestinationURL: url.appendingPathComponent(manual))
        #expect(throws: Error.self) { try RecallBackupFiles.current(.conversations, in: directory) }
    }

    private struct Drive: RecallDrive {
        let directory: URL
        var prefix = ""
        var failure: RecallCloudError?
        var damaged = false
        var blockRemoval = false

        private func file(_ entry: RecallCloudCycle.Entry) -> URL {
            directory.appendingPathComponent(prefix + entry.name)
        }

        func upload(_ entry: RecallCloudCycle.Entry, _ data: Data) throws {
            try data.write(to: file(entry), options: .withoutOverwriting)
        }

        func downloadUploaded(_ entry: RecallCloudCycle.Entry) async throws -> Data {
            if let failure { throw failure }
            if damaged { return Data([0]) }
            return try Data(contentsOf: file(entry))
        }

        func remove(_ entry: RecallCloudCycle.Entry) throws {
            guard !blockRemoval else { throw RecallCloudError.storage }
            try FileManager.default.removeItem(at: file(entry))
        }
    }

    private func date(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
    }

    // 11월 8·15·22일은 일요일이다. 첫 실행은 주간본과 11월 월간본을 함께 올린다.
    @Test func weeklyVerificationAndRetry() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle()
        var drive = Drive(directory: url)
        for day in [8, 15] {
            try await cycle.run(now: date(11, day, 3), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        #expect(cycle.completed.count == 3)
        let old = try #require(cycle.completed.last)
        let manual = url.appendingPathComponent("manual.hejo")
        try Data([1]).write(to: manual)
        let now = try date(11, 22, 3)
        for corrupt in [false, true] {
            drive.failure = corrupt ? nil : .pending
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
        #expect(cycle.completed.count == 3)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent(old.name).path))
        #expect(try Data(contentsOf: manual) == Data([1]))
    }

    @Test func invalidConversationRowsAreNotUploaded() async throws {
        let place = try Place()
        defer { place.remove() }
        // 목록의 해시가 맞아도 빈 행은 복구할 수 없다.
        let invalid = Data(repeating: 0x22, count: 32) + Data("[[]]".utf8)
        try place.advertise("current.json", name: "auto-2026-11-18.bin", invalid)
        try place.advertise("data.json", name: "data-2026-11-18.bin", dataPayload)
        var job = try place.settings()
        #expect(throws: RecallCloudError.invalid) { try job.ssd.source(.conversations) }
        _ = await job.run(now: try date(11, 18, 12), drive: { place.drive($0) }, save: { _ in })
        #expect(try place.uploads(data: false).isEmpty)
        #expect(try place.uploads(data: true).count == 2)
    }

    @Test func onlyConversationsCanBeStaged() throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = open(url.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        let archive = try RecallArchive(password: password)
        for invalid in [Data(repeating: 0x22, count: 32) + Data("[[]]".utf8), dataPayload, Data("[]".utf8)] {
            let encrypted = try archive.seal(invalid)
            #expect(throws: RecallCloudError.invalid) {
                try RecallBackupFiles.stage(encrypted, password: password, in: directory, now: Date())
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
    }

    @Test func interruptedRetentionRechecksRemoteBeforeDeleting() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle()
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
        #expect(cycle.completed.count == 3)
        drive.blockRemoval = true
        do {
            try await cycle.run(now: now, calendar: calendar, archive: archive, drive: drive,
                                source: { throw RecallCloudError.unapproved }, save: { _ in })
            Issue.record("만료본 정리 실패를 무시함")
        } catch RecallCloudError.storage {}
        #expect(cycle.completed.count == 4)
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
        #expect(cycle.completed.count == 3)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent(oldest.name).path))
    }

    @Test func monthlyAndRevocation() async throws {
        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try RecallArchive(password: password)
        var cycle = RecallCloudCycle()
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
        var cycle = RecallCloudCycle()
        let drive = Drive(directory: url)
        for month in [1, 13] {
            try await cycle.run(now: date(month, 1, 4), calendar: calendar, archive: archive,
                                drive: drive, source: { payload }, save: { _ in })
        }
        let monthly = cycle.completed.filter { $0.period == .month }
        #expect(monthly.count == 1)
        #expect(try monthly.first?.date == date(13, 1, 4))
    }

    // MARK: 두 자료(HEJO 자료, 외부 대화)

    /// 서버가 만드는 HEJO 자료의 모양: 내용의 SHA-256 32바이트 뒤에 gzip.
    private var dataPayload: Data {
        let body = Data([0x1f, 0x8b, 0x08]) + Data("synthetic".utf8)
        return Data(SHA256.hash(data: body)) + body
    }

    /// SSD의 `recall/backups`와 iCloud 폴더를 대신하는 임시 폴더 한 벌.
    private struct Place {
        let root: URL
        var ssd: URL { root.appendingPathComponent("ssd") }
        var cloud: URL { root.appendingPathComponent("cloud") }
        var mark: URL { ssd.appendingPathComponent("icloud") }

        init() throws {
            let canonical = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
            defer { free(canonical) }
            root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
            for folder in [ssd, cloud] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func advertise(_ manifest: String, name: String, _ payload: Data) throws {
            let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            for (file, data) in [(name, payload), (manifest, try JSONEncoder().encode(["name": name, "sha256": digest]))] {
                try #require(FileManager.default.createFile(atPath: ssd.appendingPathComponent(file).path, contents: data,
                                                            attributes: [.posixPermissions: 0o600]))
            }
        }

        func uploads(data: Bool) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: cloud.path).filter { $0.hasPrefix("hejo-data-") == data }
        }

        /// 등록할 때 검사하는 외장·iCloud 조건만 건너뛴다. 저장된 폴더를 여는 검사는 그대로 거친다.
        func registered(_ url: URL) throws -> [String: Any] {
            let volume = try #require(try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString)
            let inode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
            return ["url": url.absoluteString, "volume": volume, "inode": inode, "onSSD": true]
        }

        /// 0.8.18이 키체인에 저장한 모양의 설정을 읽는다.
        func oldSettings(completed: [[String: Any]] = []) throws -> RecallCloudJob {
            let archive = ["salt": Data(repeating: 1, count: 16).base64EncodedString(),
                           "key": Data(repeating: 2, count: 32).base64EncodedString()]
            let saved: [String: Any] = ["ssd": try registered(ssd), "cloud": try registered(cloud), "archive": archive,
                                        "cycle": ["completed": completed, "enabledAt": 780_000_000.0]]
            return try JSONDecoder().decode(RecallCloudJob.self, from: JSONSerialization.data(withJSONObject: saved))
        }

        /// 지금 앱에서 켠 설정.
        func settings() throws -> RecallCloudJob {
            var job = try oldSettings()
            job.data = RecallCloudCycle()
            return job
        }

        func drive(_ kind: RecallBackupKind, failure: RecallCloudError? = nil) -> Drive {
            Drive(directory: cloud, prefix: kind == .data ? "hejo-data-" : "", failure: failure)
        }
    }

    private func place() throws -> Place {
        let place = try Place()
        try place.advertise("data.json", name: "data-2026-11-18.bin", dataPayload)
        try place.advertise("current.json", name: "auto-2026-11-18.bin", payload)
        return place
    }

    @Test func enablingUploadsAndVerifiesBothPeriodsAtOnce() async throws {
        let place = try place()
        defer { place.remove() }
        var job = try place.settings()
        var saved = job
        let now = try date(11, 18, 12)
        let lines = await job.run(now: now, drive: { place.drive($0) }, save: { saved = $0 })
        let latest = try date(11, 15, 3).formatted()
        #expect(lines == ["HEJO 자료 · 최근 원격 검증을 마친 예약분 · \(latest)",
                          "외부 대화 · 최근 원격 검증을 마친 예약분 · \(latest)"])
        for history in [try #require(saved.data), saved.cycle] {
            #expect(try history.completed.map(\.date) == [date(11, 1, 4), date(11, 15, 3)])
            #expect(history.pending == nil)
        }
        for (isData, original) in [(true, dataPayload), (false, payload)] {
            let names = try place.uploads(data: isData)
            #expect(names.count == 2)
            for name in names {
                let sealed = try Data(contentsOf: place.cloud.appendingPathComponent(name))
                #expect(try job.archive.open(sealed) == original)
            }
        }

        // 새로 올릴 것이 없어도 확인된 상태가 이어지면 표시의 시각만 새로 고친다.
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: place.mark.path)
        _ = await job.run(now: now, drive: { place.drive($0) }, save: { _ in Issue.record("바뀐 것이 없는데 저장함") })
        let mark = try FileManager.default.attributesOfItem(atPath: place.mark.path)
        #expect(try #require(mark[.modificationDate] as? Date) > old)
        #expect(mark[.size] as? Int == 0)
        #expect(mark[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.cloud.path).count == 4)
    }

    @Test func dataErrorDoesNotStopConversations() async throws {
        let place = try place()
        defer { place.remove() }
        var job = try place.settings()
        let lines = await job.run(now: try date(11, 18, 12), drive: {
            place.drive($0, failure: $0 == .data ? .capacity : nil)
        }, save: { _ in })
        #expect(lines.count == 2)
        #expect(lines.first == "HEJO 자료 · iCloud에 올리지 못했어요. iCloud 로그인과 남은 공간을 확인하세요.")
        #expect(lines.last?.hasPrefix("외부 대화 · 최근 원격 검증을 마친 예약분") == true)
        #expect(job.cycle.completed.count == 2)
        #expect(job.data?.completed.isEmpty == true && job.data?.pending != nil)
        #expect(!FileManager.default.fileExists(atPath: place.mark.path))
    }

    @Test func conversationErrorDoesNotStopData() async throws {
        let place = try place()
        defer { place.remove() }
        var job = try place.settings()
        let waiting = await job.run(now: try date(11, 18, 12), drive: {
            place.drive($0, failure: $0 == .conversations ? .pending : nil)
        }, save: { _ in })
        #expect(waiting.count == 2)
        #expect(waiting.first?.hasPrefix("HEJO 자료 · 최근 원격 검증을 마친 예약분") == true)
        #expect(waiting.last == "외부 대화 · 업로드와 원격 확인을 기다리고 있어요. 1분 뒤 재시도합니다.")
        #expect(job.data?.completed.count == 2)
        #expect(FileManager.default.fileExists(atPath: place.mark.path))
    }

    @Test func onlyMissingConversationManifestIsSilent() async throws {
        let place = try place()
        defer { place.remove() }
        let now = try date(11, 18, 12)
        try payload.dropLast().write(to: place.ssd.appendingPathComponent("auto-2026-11-18.bin"))
        var broken = try place.settings()
        let damaged = await broken.run(now: now, drive: { place.drive($0) }, save: { _ in })
        #expect(damaged.last == "외부 대화 · 백업 처리를 멈췄어요. SSD 백업, iCloud 상태와 복구 암호를 확인하세요.")

        try FileManager.default.removeItem(at: place.ssd.appendingPathComponent("current.json"))
        var alone = try place.settings()
        let lines = await alone.run(now: now, drive: { place.drive($0) }, save: { _ in })
        #expect(lines.count == 1)
        #expect(lines.first?.hasPrefix("HEJO 자료 · 최근 원격 검증을 마친 예약분") == true)

        try FileManager.default.removeItem(at: place.ssd.appendingPathComponent("data.json"))
        var empty = try place.settings()
        #expect(await empty.run(now: now, drive: { place.drive($0) }, save: { _ in })
                == ["HEJO 자료 · SSD에 아직 백업이 없어요."])
        #expect(try place.uploads(data: false).isEmpty)
    }

    @Test func eachKindExpiresOnlyItsOwnVerifiedCopies() async throws {
        let place = try place()
        defer { place.remove() }
        var job = try place.settings()
        for day in [8, 15] {
            _ = await job.run(now: try date(11, day, 3), drive: { place.drive($0) }, save: { _ in })
        }
        let before = Set(try place.uploads(data: true))
        #expect(before.count == 3)
        #expect(try place.uploads(data: false).count == 3)
        let now = try date(11, 22, 3)
        for failure in [RecallCloudError.pending, .capacity, .invalid] {
            _ = await job.run(now: now, drive: { place.drive($0, failure: $0 == .data ? failure : nil) }, save: { _ in })
            #expect(before.isSubset(of: try place.uploads(data: true)))
            #expect(try place.uploads(data: true).count == 4)
            #expect(try place.uploads(data: false).count == 3)
        }
        let oldest = try #require(job.data?.completed.last)
        _ = await job.run(now: now, drive: { place.drive($0) }, save: { _ in })
        #expect(before.subtracting(try place.uploads(data: true)) == ["hejo-data-\(oldest.id.uuidString).hejo"])
        #expect(try place.uploads(data: true).count == 3)
        #expect(try place.uploads(data: false).count == 3)
    }

    @Test func oldSettingsKeepUploadingOnlyConversations() async throws {
        let place = try place()
        defer { place.remove() }
        let id = UUID()
        let month = try date(11, 1, 4)
        var job = try place.oldSettings(completed: [[
            "id": id.uuidString, "period": "month", "date": month.timeIntervalSinceReferenceDate,
            "digest": Data(repeating: 3, count: 32).base64EncodedString()
        ]])
        var saved = job
        let lines = await job.run(now: try date(11, 18, 12), drive: { place.drive($0) }, save: { saved = $0 })
        #expect(lines.count == 2)
        #expect(lines.first == "HEJO 자료도 올리려면 자동 백업을 껐다 다시 켜세요")
        #expect(lines.last?.hasPrefix("외부 대화 · 최근 원격 검증을 마친 예약분") == true)
        let reread = try JSONDecoder().decode(RecallCloudJob.self, from: JSONEncoder().encode(saved))
        #expect(reread.data == nil)
        #expect(reread.cycle.completed.map(\.period) == [.week, .month])
        #expect(reread.cycle.completed.last?.id == id)
        #expect(try place.uploads(data: true).isEmpty)
        #expect(try place.uploads(data: false).count == 1)
        #expect(!FileManager.default.fileExists(atPath: place.mark.path))
    }

    /// 서버의 되살리기 시험이 푸는 파일과 같은 파일이다. 두 쪽의 암호 형식이 어긋나면 어느 한쪽이 실패한다.
    @Test func sampleForTheRestoreCommandOpensHereButIsNotStaged() throws {
        let root = (0..<7).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let sample = try Data(contentsOf: root.appendingPathComponent("plugin/tests/fixtures/hejo-data-sample.hejo"))
        let opened = try RecallArchive.recover(sample, password: "sample passphrase")
        #expect(opened.prefix(32) == Data(SHA256.hash(data: opened.dropFirst(32))))
        #expect(throws: Error.self) { try RecallArchive.recover(sample, password: password) }

        let url = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = open(url.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        #expect(throws: RecallCloudError.invalid) {
            try RecallBackupFiles.stage(sample, password: "sample passphrase", in: directory, now: Date())
        }
    }

    @Test func manifestCannotNameTheOtherKind() throws {
        let place = try place()
        defer { place.remove() }
        let directory = open(place.ssd.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        #expect(try RecallBackupFiles.current(.data, in: directory) == dataPayload)
        #expect(try RecallBackupFiles.current(.conversations, in: directory) == payload)
        try place.advertise("data.json", name: "auto-2026-11-18.bin", payload)
        try place.advertise("current.json", name: "data-2026-11-18.bin", dataPayload)
        for kind in RecallBackupKind.allCases {
            #expect(throws: RecallCloudError.invalid) { try RecallBackupFiles.current(kind, in: directory) }
        }
    }

    @Test func remoteNamesAreSeparate() throws {
        let place = try Place()
        defer { place.remove() }
        let folder = try JSONDecoder().decode(
            RecallFolder.self, from: JSONSerialization.data(withJSONObject: place.registered(place.cloud)))
        let entry = RecallCloudCycle.Entry(id: UUID(), period: .week, date: Date(), digest: Data())
        for kind in RecallBackupKind.allCases {
            try RecallICloudDrive(folder: folder, kind: kind).upload(entry, payload)
        }
        #expect(try place.uploads(data: true) == ["hejo-data-\(entry.id.uuidString).hejo"])
        #expect(try place.uploads(data: false) == ["\(entry.id.uuidString).hejo"])
    }

    @Test func turningOffRemovesOnlyTheMark() throws {
        let place = try place()
        defer { place.remove() }
        let directory = open(place.ssd.path, O_DIRECTORY | O_RDONLY)
        defer { close(directory) }
        let before = try FileManager.default.contentsOfDirectory(atPath: place.ssd.path).sorted()
        try RecallBackupFiles.unmarkCloud(in: directory)
        try RecallBackupFiles.markCloud(in: directory)
        #expect(FileManager.default.fileExists(atPath: place.mark.path))
        try RecallBackupFiles.unmarkCloud(in: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.ssd.path).sorted() == before)
    }
}
