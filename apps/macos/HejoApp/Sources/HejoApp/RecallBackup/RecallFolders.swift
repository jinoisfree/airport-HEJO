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

    func source() throws -> Data {
        try access { try RecallBackupFiles.current(in: $0) }
    }
}

enum RecallBackupFiles {
    private struct Approval: Decodable {
        let name: String
        let sha256: String
    }

    private static func approved(in folder: Int32) throws -> (Approval, Data) {
        let grant = try read("current.json", in: folder)
        let approval = try JSONDecoder().decode(Approval.self, from: grant)
        guard approval.name.wholeMatch(of: /auto-[0-9]{4}-[0-9]{2}-[0-9]{2}\.bin/) != nil
        else { throw RecallCloudError.unapproved }
        return (approval, grant)
    }

    static func estimate(in folder: Int32) throws -> Int64 {
        let (approval, _) = try approved(in: folder)
        var info = stat()
        guard fstatat(folder, approval.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { throw RecallCloudError.storage }
        return info.st_size + Int64(RecallArchive.overhead)
    }

    static func current(in folder: Int32) throws -> Data {
        let (approval, grant) = try approved(in: folder)
        let data = try read(approval.name, in: folder)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == approval.sha256,
              try read("current.json", in: folder) == grant else { throw RecallCloudError.unapproved }
        return data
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

    static func stage(_ encrypted: Data, password: String, in folder: Int32, now: Date) throws -> String {
        let data = try RecallArchive.recover(encrypted, password: password)
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let name = "manual-\(day)-\(id).bin"
        try publish(name, data: data, in: folder)
        return name
    }
}

struct RecallICloudDrive: RecallDrive {
    let folder: RecallFolder

    func upload(_ entry: RecallCloudCycle.Entry, _ data: Data) throws {
        try folder.access { fd in
            if let space = try folder.url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                .volumeAvailableCapacity, space < data.count { throw RecallCloudError.capacity }
            try RecallBackupFiles.publish(entry.name, data: data, in: fd)
        }
    }

    private func status(_ url: URL) throws -> URLUbiquitousItemDownloadingStatus? {
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
            .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
            .ubiquitousItemUploadingErrorKey, .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey
        ])
        guard values.isUbiquitousItem == true, values.ubiquitousItemIsUploaded == true,
              values.ubiquitousItemIsUploading == false, values.ubiquitousItemUploadingError == nil,
              values.ubiquitousItemDownloadingError == nil, values.ubiquitousItemHasUnresolvedConflicts == false
        else { throw RecallCloudError.pending }
        return values.ubiquitousItemDownloadingStatus
    }

    func downloadUploaded(_ entry: RecallCloudCycle.Entry) async throws -> Data {
        let url = folder.url.appendingPathComponent(entry.name)
        try folder.access { _ in
            if try status(url) == .current { try FileManager.default.evictUbiquitousItem(at: url) }
            guard try status(url) == .notDownloaded else { throw RecallCloudError.pending }
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        // 로컬 캐시가 비워진 뒤 새로 받은 파일만 원격 대조에 쓴다.
        for _ in 0..<60 {
            try await Task.sleep(for: .seconds(1))
            if try status(url) == .current {
                return try folder.access {
                    let data = try RecallBackupFiles.read(entry.name, in: $0, privateFile: false)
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
        try folder.access { fd in
            if try Self.alreadyRemoved(entry.name, in: fd) { return }
            let url = folder.url.appendingPathComponent(entry.name)
            if try status(url) == .notDownloaded {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                throw RecallCloudError.pending
            }
            guard try status(url) == .current,
                  Data(SHA256.hash(data: try RecallBackupFiles.read(entry.name, in: fd, privateFile: false))) == entry.digest,
                  try status(url) == .current,
                  unlinkat(fd, entry.name, 0) == 0 else { throw RecallCloudError.storage }
        }
    }
}
