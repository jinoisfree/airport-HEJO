import CryptoKit
import Foundation

/// 경로가 재사용되어도 등록한 볼륨과 디렉터리에서만 작업한다.
struct RecallFolder: Codable, Sendable {
    let url: URL
    private let volume: String
    private let inode: ino_t
    private let onSSD: Bool

    init(_ url: URL, onSSD: Bool) throws {
        self.url = url
        self.onSSD = onSSD
        let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsInternalKey,
                                                      .isUbiquitousItemKey])
        guard let volume = values.volumeUUIDString else { throw RecallCloudError.storage }
        if onSSD {
            guard values.volumeIsInternal == false, values.isUbiquitousItem != true,
                  url.lastPathComponent == "backups", url.deletingLastPathComponent().lastPathComponent == "recall"
            else { throw RecallCloudError.storage }
        } else if values.isUbiquitousItem != true { throw RecallCloudError.storage }
        self.volume = volume
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw RecallCloudError.storage }
        inode = info.st_ino
        try access { _ in }
    }

    func access<T>(_ action: (Int32) throws -> T) throws -> T {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw RecallCloudError.storage }
        defer { close(fd) }
        var info = stat()
        let fresh = URL(fileURLWithPath: url.path)
        let values = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .isUbiquitousItemKey])
        guard values.volumeUUIDString == volume, fstat(fd, &info) == 0,
              info.st_ino == inode, info.st_uid == getuid(),
              onSSD ? (info.st_mode & 0o077 == 0) : (values.isUbiquitousItem == true)
        else { throw RecallCloudError.storage }
        return try action(fd)
    }

    func source(_ kind: RecallBackupKind) throws -> Data {
        try access { try RecallBackupFiles.current(kind, in: $0) }
    }
}

/// 같은 SSD 폴더와 iCloud 폴더를 쓰는 두 자료. 이름이 겹치지 않아 서로의 파일을 읽거나 지우지 않는다.
enum RecallBackupKind: CaseIterable {
    case data, conversations

    var title: String { self == .data ? "HEJO 자료" : "외부 대화" }
    var manifest: String { self == .data ? "data.json" : "current.json" }
    var prefix: String { self == .data ? "data-" : "auto-" }
    var cloudPrefix: String { self == .data ? "hejo-data-" : "" }
}

enum RecallBackupFiles {
    private struct Approval: Decodable {
        let name: String
        let sha256: String
    }

    private static func approved(_ kind: RecallBackupKind, in folder: Int32) throws -> (Approval, Data) {
        // 목록이 없으면 올릴 사본이 아직 없는 것이다. 읽지 못한 오류와 나눈다.
        if try RecallICloudDrive.alreadyRemoved(kind.manifest, in: folder) { throw RecallCloudError.unapproved }
        let grant = try read(kind.manifest, in: folder)
        let approval = try JSONDecoder().decode(Approval.self, from: grant)
        guard approval.name.hasPrefix(kind.prefix),
              approval.name.dropFirst(kind.prefix.count).wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}\.bin/) != nil
        else { throw RecallCloudError.invalid }
        return (approval, grant)
    }

    static func estimate(_ kind: RecallBackupKind, in folder: Int32) throws -> Int64 {
        let (approval, _) = try approved(kind, in: folder)
        var info = stat()
        guard fstatat(folder, approval.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { throw RecallCloudError.storage }
        return info.st_size + Int64(RecallArchive.overhead)
    }

    static func current(_ kind: RecallBackupKind, in folder: Int32) throws -> Data {
        let (approval, grant) = try approved(kind, in: folder)
        let data = try read(approval.name, in: folder)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == approval.sha256,
              try read(kind.manifest, in: folder) == grant else { throw RecallCloudError.invalid }
        if kind == .conversations { try validateConversations(data) }
        return data
    }

    /// 서버는 이 빈 파일을 고친 시각만 보고 HEJO 자료의 iCloud 확인이 이어지는지 안다.
    static func markCloud(in folder: Int32) throws {
        let fd = openat(folder, "icloud", O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecallCloudError.storage }
        defer { close(fd) }
        guard futimens(fd, nil) == 0 else { throw RecallCloudError.storage }
    }

    static func unmarkCloud(in folder: Int32) throws {
        guard unlinkat(folder, "icloud", 0) == 0 || errno == ENOENT else { throw RecallCloudError.storage }
    }

    static func read(_ name: String, in folder: Int32, privateFile: Bool = true) throws -> Data {
        let fd = openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecallCloudError.storage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), !privateFile || info.st_mode & 0o077 == 0,
              let data = try handle.readToEnd(), data.count == info.st_size
        else { throw RecallCloudError.invalid }
        return data
    }

    static func publish(_ name: String, data: Data, in folder: Int32) throws {
        let temp = "." + UUID().uuidString + ".tmp"
        let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecallCloudError.storage }
        defer { unlinkat(folder, temp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard try read(temp, in: folder) == data,
              renameatx_np(folder, temp, folder, name, UInt32(RENAME_EXCL)) == 0
        else { throw RecallCloudError.invalid }
    }

    private static func validateConversations(_ data: Data) throws {
        // 앞 32바이트의 서명 및 현재 권한 판정은 서버가 맡는다.
        guard let rows = try? JSONSerialization.jsonObject(with: data.dropFirst(32)) as? [[String]],
              !rows.isEmpty, rows.allSatisfy({ !$0.isEmpty }) else { throw RecallCloudError.invalid }
    }

    static func stage(_ encrypted: Data, password: String, in folder: Int32, now: Date) throws -> String {
        let data = try RecallArchive.recover(encrypted, password: password)
        try validateConversations(data)
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let name = "manual-\(day)-\(id).bin"
        try publish(name, data: data, in: folder)
        return name
    }
}

struct RecallICloudDrive: RecallDrive {
    let folder: RecallFolder
    let kind: RecallBackupKind

    private func name(_ entry: RecallCloudCycle.Entry) -> String { kind.cloudPrefix + entry.name }

    func upload(_ entry: RecallCloudCycle.Entry, _ data: Data) throws {
        try folder.access { fd in
            if let space = try folder.url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                .volumeAvailableCapacity, space < data.count { throw RecallCloudError.capacity }
            try RecallBackupFiles.publish(name(entry), data: data, in: fd)
        }
    }

    private func status(_ url: URL) throws -> URLUbiquitousItemDownloadingStatus? {
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
            .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
            .ubiquitousItemUploadingErrorKey, .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey
        ])
        guard values.ubiquitousItemUploadingError == nil else { throw RecallCloudError.capacity }
        guard values.isUbiquitousItem == true, values.ubiquitousItemIsUploaded == true,
              values.ubiquitousItemIsUploading == false,
              values.ubiquitousItemDownloadingError == nil, values.ubiquitousItemHasUnresolvedConflicts == false
        else { throw RecallCloudError.pending }
        return values.ubiquitousItemDownloadingStatus
    }

    func downloadUploaded(_ entry: RecallCloudCycle.Entry) async throws -> Data {
        let url = folder.url.appendingPathComponent(name(entry))
        try folder.access { _ in
            if try status(url) == .current { try FileManager.default.evictUbiquitousItem(at: url) }
            guard try status(url) == .notDownloaded else { throw RecallCloudError.pending }
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        // 로컬 캐시가 비워진 뒤 새로 받은 파일만 원격 대조에 쓴다.
        for _ in 0..<600 {
            try await Task.sleep(for: .seconds(1))
            if try status(url) == .current {
                return try folder.access {
                    let data = try RecallBackupFiles.read(name(entry), in: $0, privateFile: false)
                    guard try status(url) == .current else { throw RecallCloudError.pending }
                    return data
                }
            }
        }
        throw RecallCloudError.pending
    }

    // 삭제 직후 키체인 갱신에 실패했다면 같은 디렉터리에서 사라진 항목만 건너뛴다.
    static func alreadyRemoved(_ name: String, in fd: Int32) throws -> Bool {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw RecallCloudError.storage }
            return false
        }
        guard errno == ENOENT else { throw RecallCloudError.storage }
        return true
    }

    func remove(_ entry: RecallCloudCycle.Entry) throws {
        let name = self.name(entry)
        try folder.access { fd in
            if try Self.alreadyRemoved(name, in: fd) { return }
            let url = folder.url.appendingPathComponent(name)
            if try status(url) == .notDownloaded {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw RecallCloudError.pending
            }
            guard try status(url) == .current,
                  Data(SHA256.hash(data: try RecallBackupFiles.read(name, in: fd, privateFile: false))) == entry.digest,
                  try status(url) == .current,
                  unlinkat(fd, name, 0) == 0 else { throw RecallCloudError.storage }
        }
    }
}
