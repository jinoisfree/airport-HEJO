import Foundation
import HejoCore

/// 서버 Mac 전용. 신호 파일은 메일 읽기 시점만 정하고, 자료 전송 권한을 부여하지 않는다.
final class RecallCronBridge {
    private struct Lease: Codable, Equatable {
        let nonce: String
        let expires: Int
    }
    private struct Tick: Decodable {
        let nonce: String
        let at: Int
    }
    private struct Event: Encodable {
        let nonce: String
        let source: String
        let device: String
        let revision: Int
        let state: String
        let digest: String
        let sent: Int
    }

    private let url: URL
    private let identity: stat
    private let lease: Lease
    var expires: Date { Date(timeIntervalSince1970: TimeInterval(lease.expires)) }
    private let began: Int
    private var consumed = 0
    private var closed = false
    private let source: RecallSource
    private let revision: Int

    init(folder: URL, source: RecallSource, revision: Int, now: Date = Date(),
         verify: (URL) throws -> Bool = RecallCronBridge.external) throws {
        guard source.kind == "claude_app", source.model, source.state != "blocked", revision > 0,
              folder.isFileURL, folder.lastPathComponent == "recall", try verify(folder)
        else { throw CocoaError(.fileReadNoPermission) }
        self.url = folder
        self.source = source
        self.revision = revision
        began = Int(now.timeIntervalSince1970)
        lease = Lease(nonce: UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""),
                      expires: began + 86400)
        var initial = stat()
        guard lstat(folder.path, &initial) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        identity = initial
        try access { fd in
            var db = stat()
            guard fstatat(fd, "recall.db", &db, AT_SYMLINK_NOFOLLOW) == 0,
                  db.st_mode & S_IFMT == S_IFREG, db.st_uid == getuid(), db.st_nlink == 1,
                  db.st_mode & 0o077 == 0, db.st_dev == initial.st_dev
            else { throw CocoaError(.fileReadNoPermission) }
            let name = "cron-request.json"
            if let data = try? Self.read(name, fd) {
                let existing = try JSONDecoder().decode(Lease.self, from: data)
                guard existing.expires <= began else { throw CocoaError(.fileWriteFileExists) }
                guard unlinkat(fd, name, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
            }
            try RecallBackupFiles.publish(name, data: JSONEncoder().encode(lease), in: fd)
        }
    }

    private static func external(_ folder: URL) throws -> Bool {
        let values = try folder.resourceValues(forKeys: [.volumeIsInternalKey, .isUbiquitousItemKey])
        return values.volumeIsInternal == false && values.isUbiquitousItem != true
    }

    private func access<T>(_ work: (Int32) throws -> T) throws -> T {
        let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == identity.st_dev, info.st_ino == identity.st_ino,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0
        else { throw CocoaError(.fileReadNoPermission) }
        return try work(fd)
    }

    private static func read(_ name: String, _ fd: Int32) throws -> Data {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size <= 2048
        else { throw CocoaError(.fileReadCorruptFile) }
        return try RecallBackupFiles.read(name, in: fd)
    }

    private func owns(_ fd: Int32) -> Bool {
        guard let data = try? Self.read("cron-request.json", fd) else { return false }
        return (try? JSONDecoder().decode(Lease.self, from: data)) == lease
    }

    func pulse(now: Date = Date()) -> Bool {
        let seconds = Int(now.timeIntervalSince1970)
        guard !closed, seconds < lease.expires else { return false }
        return (try? access { fd in
            guard owns(fd) else { return false }
            let tick = try JSONDecoder().decode(Tick.self, from: Self.read("cron-tick.json", fd))
            guard tick.nonce == lease.nonce, tick.at >= began, tick.at > consumed,
                  tick.at <= seconds, seconds - tick.at < 600,
                  consumed == 0 || tick.at - consumed >= 540 else { return false }
            consumed = tick.at
            return true
        }) ?? false
    }

    func record(_ state: String, digest: String, sent: Date, now: Date = Date()) throws {
        guard !closed, ["started", "ready"].contains(state), digest.wholeMatch(of: /[a-f0-9]{64}/) != nil,
              Int(now.timeIntervalSince1970) < lease.expires, sent <= now, now.timeIntervalSince(sent) < 86400
        else { throw CocoaError(.fileWriteNoPermission) }
        try access { fd in
            guard owns(fd) else { throw CocoaError(.fileWriteNoPermission) }
            let event = Event(nonce: lease.nonce, source: source.id, device: source.device, revision: revision,
                              state: state, digest: digest, sent: Int(sent.timeIntervalSince1970))
            let temp = UUID().uuidString + ".tmp"
            try RecallBackupFiles.publish(temp, data: JSONEncoder().encode(event), in: fd)
            defer { unlinkat(fd, temp, 0) }
            guard owns(fd), renameat(fd, temp, fd, "mail-event.json") == 0
            else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    func cancel() {
        closed = true
        try? access { fd in
            guard owns(fd) else { return }
            for file in ["mail-event.json", "cron-tick.json", "cron-request.json"] {
                unlinkat(fd, file, 0)
            }
        }
    }
}
