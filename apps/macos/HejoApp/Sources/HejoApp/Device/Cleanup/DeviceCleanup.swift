import Darwin
import Foundation

/// 장부 파일의 배타 잠금이 작업 수명이다. 종료 후에도 남은 항목만 다음 실행에서 회수한다.
final class DeviceCleanup {
    private struct Identity: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds, nanos: Int

        init?(_ s: stat) {
            guard s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(),
                  s.st_nlink == 1, s.st_mode & 0o777 == 0o600 else { return nil }
            device = s.st_dev
            inode = s.st_ino
            seconds = s.st_birthtimespec.tv_sec
            nanos = s.st_birthtimespec.tv_nsec
        }

        init?(fd: Int32) {
            var s = stat()
            guard fstat(fd, &s) == 0 else { return nil }
            self.init(s)
        }
    }

    private struct Record: Codable {
        let id: UUID
        let ledger: Identity
        let staged: Identity
    }

    private static let flags = O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
    private static let folder = "Hejo-DeviceCleanup"
    private static let suffix = ".owner"
    private let root, ledger, file: FileHandle
    private let record: Record
    var directory: Int32 { root.fileDescriptor }
    var output: Int32 { file.fileDescriptor }
    var name: String { ".hejo-" + record.id.uuidString }

    private init(root: FileHandle, ledger: FileHandle, file: FileHandle, record: Record) {
        self.root = root
        self.ledger = ledger
        self.file = file
        self.record = record
    }

    private static func openRoot(_ url: URL) throws -> FileHandle {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let path = url.path.hasPrefix("/var/") || url.path.hasPrefix("/tmp/")
            ? "/private" + url.path : url.path
        let base = open(path, flags | O_DIRECTORY | O_RDONLY)
        guard base >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(base) }
        guard mkdirat(base, folder, 0o700) == 0 || errno == EEXIST else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fd = openat(base, folder, flags | O_DIRECTORY | O_RDONLY)
        var s = stat()
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o777 == 0o700 else {
            close(fd)
            throw CocoaError(.fileWriteNoPermission)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func stage(temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> DeviceCleanup {
        let root = try openRoot(temporaryDirectory)
        let fd = root.fileDescriptor
        let id = UUID()
        let reservation = id.uuidString + suffix
        let name = ".hejo-" + id.uuidString
        let create = flags | O_WRONLY | O_CREAT | O_EXCL
        let owner = openat(fd, reservation, create | O_EXLOCK, 0o600)
        guard owner >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let ledger = FileHandle(fileDescriptor: owner, closeOnDealloc: true)
        guard let key = Identity(fd: owner) else { throw CocoaError(.fileWriteNoPermission) }
        let output = openat(fd, name, create, 0o600)
        guard output >= 0 else {
            _ = remove(fd, reservation, key)
            throw CocoaError(.fileWriteUnknown)
        }
        let file = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        guard let staged = Identity(fd: output) else { throw CocoaError(.fileWriteNoPermission) }
        let record = Record(id: id, ledger: key, staged: staged)
        let ticket = DeviceCleanup(root: root, ledger: ledger, file: file, record: record)
        do {
            try ledger.write(contentsOf: JSONEncoder().encode(record))
            try ledger.synchronize()
            return ticket
        } catch {
            ticket.finish()
            throw error
        }
    }

    private static func remove(_ fd: Int32, _ name: String, _ expected: Identity) -> Bool {
        var s = stat()
        guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        return Identity(s) == expected && unlinkat(fd, name, 0) == 0
    }

    private static func release(_ fd: Int32, _ record: Record) -> Bool {
        // RENAME_SWAP 직후에는 같은 이름에 사용자 원본이 있을 수 있다.
        let id = record.id.uuidString
        var s = stat()
        guard fstatat(fd, id + suffix, &s, AT_SYMLINK_NOFOLLOW) == 0,
              Identity(s) == record.ledger else { return false }
        return remove(fd, ".hejo-" + id, record.staged) && remove(fd, id + suffix, record.ledger)
    }

    @discardableResult
    func finish() -> Bool {
        defer {
            try? file.close()
            try? ledger.close()
        }
        return Self.release(directory, record)
    }

    /// 다른 실행이 잠근 항목은 건너뛴다. 폴더 확인 실패는 미정리 1건으로 보고한다.
    @discardableResult
    static func recover(temporaryDirectory: URL = FileManager.default.temporaryDirectory) -> Int {
        // 접근을 끈 앱에서도 시작 시 복구하되, 빈 작업 폴더를 새로 만들지 않는다.
        var info = stat()
        if lstat(temporaryDirectory.appendingPathComponent(folder).path, &info) != 0 {
            return errno == ENOENT ? 0 : 1
        }
        guard let root = try? openRoot(temporaryDirectory) else { return 1 }
        defer { withExtendedLifetime(root) {} }
        let fd = root.fileDescriptor
        let copy = dup(fd)
        guard copy >= 0 else { return 1 }
        guard let stream = fdopendir(copy) else { close(copy); return 1 }
        defer { closedir(stream) }
        var pending = 0
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return pending + (errno == 0 ? 0 : 1) }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard name.hasSuffix(suffix), let id = UUID(uuidString: String(name.dropLast(suffix.count))),
                  id.uuidString + suffix == name else { continue }
            let owner = openat(fd, name, flags | O_RDONLY | O_EXLOCK)
            guard owner >= 0 else {
                if errno != EWOULDBLOCK && errno != ENOENT { pending += 1 }
                continue
            }
            let ledger = FileHandle(fileDescriptor: owner, closeOnDealloc: true)
            defer { try? ledger.close() }
            guard let key = Identity(fd: owner), let bytes = try? ledger.read(upToCount: 1024), bytes.count < 1024,
                  let record = try? JSONDecoder().decode(Record.self, from: bytes),
                  record.id == id, record.ledger == key, release(fd, record) else {
                pending += 1
                continue
            }
        }
    }
}
