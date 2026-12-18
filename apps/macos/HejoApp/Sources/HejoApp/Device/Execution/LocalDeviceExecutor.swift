import Darwin
import Foundation
import HejoCore

/// 승인 화면을 만들 때 대상을 고정하고, 실행 시 같은 요청과 파일 버전인지 확인한다.
struct LocalDeviceExecutor: DeviceExecutor {
    enum Failure: String, Error { case denied, unavailable, timeout, failed }
    private static let limit = 4096
    private let request: DeviceRequest
    private let target: Target?
    var replacesExistingFile: Bool { request.op == "write" && target?.version != nil }

    init(root: URL, request: DeviceRequest) throws {
        self.request = request
        try Self.checkDeadline(request)
        let data = request.payload
        guard request.location == "local", data.values.allSatisfy({
            (1...Self.limit).contains($0.unicodeScalars.count) && !$0.utf8.contains(0)
        }) else { throw Failure.denied }
        switch request.op {
        case "command":
            guard data.count == 1, let name = data["name"], ["date", "uptime", "pwd"].contains(name)
            else { throw Failure.denied }
            target = nil
        case "read", "write":
            guard let path = data["path"],
                  request.op == "write" ? data.count == 2 && data["text"] != nil : data.count == 1
            else { throw Failure.denied }
            let file = try Target(root: root, path: path)
            guard request.op == "write" || file.version != nil else { throw Failure.unavailable }
            target = file
        default: throw Failure.unavailable
        }
    }

    func execute(_ supplied: DeviceRequest) async throws -> String {
        guard supplied == request else { throw Failure.denied }
        try Self.checkDeadline(request)
        if let target {
            if let text = request.payload["text"] {
                try target.replace(with: Data(text.utf8), request: request)
                return "OK"
            }
            let output = try target.readText()
            try Self.checkDeadline(request)
            return output
        }
        // 자식 프로세스를 만들지 않는다. 작업 폴더의 절대 경로도 전달하지 않는다.
        switch request.payload["name"] {
        case "date": return Date().ISO8601Format()
        case "uptime": return "\(Int(ProcessInfo.processInfo.systemUptime)) s"
        case "pwd": return "."
        default: throw Failure.denied
        }
    }

    private static func checkDeadline(_ request: DeviceRequest) throws {
        try Task.checkCancellation()
        guard request.expiresAt.isFinite, Date().timeIntervalSince1970 < request.expiresAt
        else { throw Failure.timeout }
    }
}

private extension LocalDeviceExecutor {
    struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, changed: timespec

        init(_ info: stat) throws {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.denied }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
            changed = info.st_ctimespec
        }

        func matchesAfterRename(_ other: Version?) -> Bool {
            guard let other else { return false }
            return device == other.device && inode == other.inode && size == other.size &&
                modified.tv_sec == other.modified.tv_sec && modified.tv_nsec == other.modified.tv_nsec
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.matchesAfterRename(rhs) && lhs.changed.tv_sec == rhs.changed.tv_sec &&
                lhs.changed.tv_nsec == rhs.changed.tv_nsec
        }
    }

    struct Target {
        let parent: String
        let name: String
        let directory: FileHandle
        let version: Version?
        private var fd: Int32 { directory.fileDescriptor }
        private static let flags = O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC

        init(root: URL, path: String) throws {
            // 문자 결합 여부와 무관하게 POSIX의 바이트 단위 구분자를 사용한다.
            var parts = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            guard root.isFileURL, root.path.hasPrefix("/"), !root.path.utf8.contains(0),
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            else { throw Failure.denied }
            name = parts.removeLast()
            // Foundation shortens the system temporary directory to /var even after resolving it.
            // Keep O_NOFOLLOW_ANY for the entire user-controlled suffix.
            let rootPath = root.path.hasPrefix("/var/") || root.path.hasPrefix("/tmp/")
                ? "/private" + root.path : root.path
            parent = ([rootPath] + parts).joined(separator: "/")
            let handle = open(parent, Self.flags | O_DIRECTORY | O_RDONLY)
            guard handle >= 0 else { throw Failure.denied }
            directory = FileHandle(fileDescriptor: handle, closeOnDealloc: true)
            version = try Self.inspect(handle, name)
        }

        private static func inspect(_ fd: Int32, _ name: String) throws -> Version? {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw Failure.denied
            }
            return try Version(info)
        }

        private func validate() throws {
            let current = open(parent, Self.flags | O_DIRECTORY | O_RDONLY)
            guard current >= 0 else { throw Failure.denied }
            defer { close(current) }
            var before = stat(), after = stat()
            guard fstat(fd, &before) == 0, fstat(current, &after) == 0,
                  before.st_dev == after.st_dev, before.st_ino == after.st_ino,
                  try Self.inspect(fd, name) == version else { throw Failure.denied }
        }

        private func openOriginal(lock: Int32) throws -> FileHandle {
            try validate()
            let input = openat(fd, name, Self.flags | O_RDONLY | lock)
            guard input >= 0 else { throw Failure.denied }
            let file = FileHandle(fileDescriptor: input, closeOnDealloc: true)
            var info = stat()
            guard fstat(input, &info) == 0, try Version(info) == version else { throw Failure.denied }
            return file
        }

        func readText() throws -> String {
            let input = try openOriginal(lock: O_SHLOCK)
            defer { withExtendedLifetime(input) {} }
            // UTF-8 한 스칼라는 최대 4바이트다. 끝에서 잘린 바이트는 결과 범위 밖이다.
            var bytes = [UInt8](repeating: 0, count: limit * 4)
            let count = read(input.fileDescriptor, &bytes, bytes.count)
            guard let version, count == min(version.size, Int64(bytes.count)) else { throw Failure.failed }
            try validate()
            let decoded = String(decoding: bytes.prefix(count), as: UTF8.self)
            let output = String(decoded.unicodeScalars.prefix(limit))
            guard !output.utf8.contains(0), bytes.starts(with: output.utf8) else { throw Failure.failed }
            return output
        }

        func replace(with bytes: Data, request: DeviceRequest) throws {
            let original = version == nil ? nil : try openOriginal(lock: O_EXLOCK)
            defer { withExtendedLifetime(original) {} }
            if original == nil { try validate() }
            let ticket = try DeviceCleanup.stage()
            let temp = ticket.name, output = ticket.output, staging = ticket.directory
            var finished = false
            defer { if !finished { ticket.finish() } }
            var info = stat()
            let count = bytes.withUnsafeBytes { write(output, $0.baseAddress, $0.count) }
            guard count == bytes.count, fsync(output) == 0, fstat(output, &info) == 0
            else { throw Failure.failed }
            let staged = try Version(info)
            try validate()
            guard try Self.inspect(staging, temp) == staged else { throw Failure.denied }
            try LocalDeviceExecutor.checkDeadline(request)
            // 새 파일은 배타 생성한다. 기존 파일은 교환 후 밀려난 원본까지 확인한다.
            let flags = UInt32(version == nil ? RENAME_EXCL : RENAME_SWAP)
            guard renameatx_np(staging, temp, fd, name, flags) == 0 else { throw Failure.failed }
            if let version {
                let displaced = try? Self.inspect(staging, temp)
                guard version.matchesAfterRename(displaced) else {
                    if staged.matchesAfterRename(try? Self.inspect(fd, name)) {
                        _ = renameatx_np(staging, temp, fd, name, UInt32(RENAME_SWAP))
                    }
                    throw Failure.denied
                }
                guard unlinkat(staging, temp, 0) == 0 else { throw Failure.failed }
            }
            finished = true
            guard ticket.finish() else { throw Failure.failed }
        }
    }
}
