import Darwin
import Foundation

/// 한 번의 내보내기 요청에만 사용한다. 승인 전에는 디렉터리와 파일 메타데이터만 확인한다.
actor RecallInbox {
    struct Candidate: Equatable, Sendable {
        let name: String
        let format: String
        var size: Int { version.size }
        fileprivate let session: UUID
        fileprivate let version: RecallIntake.Version
    }

    enum Failure: LocalizedError {
        case storage, ambiguous, changed

        var errorDescription: String? {
            switch self {
            case .storage: "로컬 외장 SSD의 수신 폴더를 확인하세요."
            case .ambiguous: "새 내보내기가 여러 개입니다. 가져올 파일을 직접 선택하세요."
            case .changed: "새 파일의 크기나 상태를 확인할 수 없습니다. 파일을 직접 선택하세요."
            }
        }
    }

    private let path: String
    private let device: dev_t
    private let inode: ino_t
    private let session = UUID()
    private let existingNames: Set<String>
    private let existingFiles: Set<ino_t>
    private var last: Candidate?
    private var offered: Candidate?
    private var consumed = false

    init(directory: URL, verifyVolume: (URL) throws -> Bool = RecallInbox.externalSSD) throws {
        let path = directory.path(percentEncoded: false)
        guard directory.isFileURL, (directory.host ?? "").isEmpty, path.hasPrefix("/"),
              !path.utf8.contains(0), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw Failure.storage }
        let folder = try Self.identity(path)
        guard (try? verifyVolume(URL(fileURLWithPath: path))) == true else { throw Failure.storage }
        self.path = path
        device = folder.st_dev
        inode = folder.st_ino
        var names = Set<String>()
        var files = Set<ino_t>()
        try Self.entries(path, device: device, inode: inode) { name, file in
            names.insert(name)
            files.insert(file)
        }
        existingNames = names
        existingFiles = files
    }

    func poll() throws -> Candidate? {
        guard !consumed else { return nil }
        let previous = last
        last = nil
        offered = nil
        last = try current()
        if last == previous { offered = last }
        return offered
    }

    /// 호출자가 이 후보에 대한 승인을 받은 뒤에만 호출한다. 실패 시에도 승인을 재사용하지 않는다.
    func read(_ candidate: Candidate) throws -> (format: String, data: Data) {
        guard !consumed, candidate == offered else { throw Failure.changed }
        consumed = true
        guard try current() == candidate else { throw Failure.changed }
        let file = path + "/" + candidate.name
        let fd = open(file, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Failure.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard (try? RecallIntake.Version(file, fd: fd)) == candidate.version,
              let data = try? handle.read(upToCount: candidate.size), data.count == candidate.size,
              (try? RecallIntake.Version(file, fd: fd)) == candidate.version,
              try current() == candidate else { throw Failure.changed }
        return (candidate.format, data)
    }

    private func current() throws -> Candidate? {
        var found: Candidate?
        try Self.entries(path, device: device, inode: inode) { name, file in
            guard !name.hasPrefix("."), !existingNames.contains(name), !existingFiles.contains(file) else { return }
            let format = (name as NSString).pathExtension.lowercased()
            guard format == "json" || format == "zip" else { return }
            guard found == nil else { throw Failure.ambiguous }
            guard let version = try? RecallIntake.Version(path + "/" + name),
                  version.device == device, version.inode == file else { throw Failure.changed }
            found = Candidate(name: name, format: format, session: session, version: version)
        }
        return found
    }

    private static func identity(_ path: String) throws -> stat {
        var info = stat()
        guard fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { throw Failure.storage }
        return info
    }

    private static func entries(_ path: String, device: dev_t, inode: ino_t,
                                _ visit: (String, ino_t) throws -> Void) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.storage }
        guard let stream = fdopendir(fd) else { close(fd); throw Failure.storage }
        defer { closedir(stream) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode else { throw Failure.storage }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw Failure.storage }
                break
            }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(bytes: $0.prefix(count), encoding: .utf8) }
            guard let name else { throw Failure.storage }
            try visit(name, entry.pointee.d_ino)
        }
        let folder = try Self.identity(path)
        guard folder.st_dev == device, folder.st_ino == inode else { throw Failure.storage }
    }

    private static func externalSSD(_ directory: URL) throws -> Bool {
        let values = try directory.resourceValues(forKeys: [
            .volumeIsInternalKey, .volumeIsLocalKey, .volumeURLKey, .volumeUUIDStringKey, .isUbiquitousItemKey
        ])
        guard values.volumeIsInternal == false, values.volumeIsLocal == true, values.isUbiquitousItem != true,
              let volume = values.volume, let uuid = values.volumeUUIDString else { return false }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "-plist", volume.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let data,
              let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let mount = info["MountPoint"] as? String,
              try identity(mount).st_dev == identity(directory.path).st_dev
        else { return false }
        return info["Internal"] as? Bool == false && info["SolidState"] as? Bool == true
            && info["VolumeUUID"] as? String == uuid
    }
}
