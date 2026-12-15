import CryptoKit
import Darwin
import Foundation

/// 작업별 중계 소켓. 작업 VM을 소유한 헬퍼만 만들고 지운다. 도구 중계는 접속만 한다.
/// 위치는 사용자별 임시 영역(시스템이 정하는 0700 폴더, 환경 변수와 무관) 아래 0700 폴더다.
package enum StudioJobSocket {
    package enum Failure: Error, Equatable { case invalidIdentifier, unavailable, busy, timeout, closed, oversized }

    /// 요청·응답 한 건의 상한. 쓰기 내용과 읽기 결과는 512 KiB이고, JSON 이스케이프(제어 문자는 6배)를 넣어도
    /// 3 MiB 남짓이므로 4 MiB로 둔다. 받는 쪽은 길이를 먼저 확인한다.
    package static let frameLimit = 4 << 20

    /// 작업 ID·세대·배정 ID 형식. 게스트 실행기(IDENT)와 같은 규칙이다.
    package static func isIdentifier(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    package static func defaultDirectory() throws -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard count > 1, count <= buffer.count else { throw Failure.unavailable }
        let base = String(decoding: buffer.prefix(count - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard base.hasPrefix("/") else { throw Failure.unavailable }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("hsj", isDirectory: true)
    }

    /// 경로 길이를 고정하려고 작업 ID의 해시로 이름을 짓는다. 작업 ID 확인은 요청마다 따로 한다.
    package static func path(job: String, in directory: URL) throws -> String {
        guard isIdentifier(job), directory.isFileURL else { throw Failure.invalidIdentifier }
        let name = SHA256.hash(data: Data(job.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let path = directory.appendingPathComponent("j" + name + ".sock").path
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw Failure.unavailable }
        return path
    }

    package static func checkDirectory(_ directory: URL) throws {
        var info = stat()
        guard directory.isFileURL, lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else { throw Failure.unavailable }
    }

    /// 소유 헬퍼 전용. 없으면 0700으로 만들고, 있으면 소유자와 권한만 확인한다.
    package static func prepareDirectory(_ directory: URL) throws {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw Failure.unavailable }
        try checkDirectory(directory)
    }

    private static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func connectRaw(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var target = address(path)
        let status = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if status != 0 {
            let saved = errno
            close(fd)
            errno = saved
            return -1
        }
        return fd
    }

    /// 수신 소켓을 만든다. 같은 작업의 다른 소유자가 살아 있으면 거절하고, 주인 없는 옛 소켓만 지운다.
    package static func bind(job: String, in directory: URL) throws -> (Int32, @Sendable () -> Void) {
        try checkDirectory(directory)
        let path = try path(job: job, in: directory)
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else { throw Failure.unavailable }
            let probe = connectRaw(path)
            if probe >= 0 { close(probe); throw Failure.busy }
            guard errno == ECONNREFUSED || errno == ENOENT else { throw Failure.unavailable }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        var ready = false
        defer { if !ready { close(fd) } }
        var target = address(path)
        let mask = umask(0o077)
        let bound = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(mask)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, bound == 0,
              lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid()
        else { throw Failure.unavailable }
        let identity = info
        let cleanup: @Sendable () -> Void = {
            var current = stat()
            if lstat(path, &current) == 0, current.st_dev == identity.st_dev, current.st_ino == identity.st_ino {
                unlink(path)
            }
        }
        guard chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else {
            cleanup()
            throw Failure.unavailable
        }
        ready = true
        return (fd, cleanup)
    }

    /// 도구 중계 전용. 폴더와 소켓의 소유·종류만 확인하고 접속한다. 파일을 만들거나 읽지 않는다.
    package static func connect(job: String, in directory: URL) throws -> Int32 {
        try checkDirectory(directory)
        let path = try path(job: job, in: directory)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid()
        else { throw Failure.unavailable }
        let fd = connectRaw(path)
        guard fd >= 0 else { throw Failure.unavailable }
        do { try configure(fd) } catch { close(fd); throw error }
        return fd
    }

    package static func configure(_ fd: Int32) throws {
        var one: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0 else { throw Failure.unavailable }
    }

    // 4바이트 길이 + JSON 한 개. 비차단 기술자에서 마감 시각까지만 기다린다.
    private static func transfer(_ bytes: Data, fd: Int32, writing: Bool, until deadline: ContinuousClock.Instant)
        async throws -> Data {
        var buffer = bytes
        var offset = 0
        while offset < buffer.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            let n = buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
                let start = raw.baseAddress!.advanced(by: offset)
                return writing ? Darwin.write(fd, start, raw.count - offset) : Darwin.read(fd, start, raw.count - offset)
            }
            if n > 0 { offset += n }
            else if n < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(5)) }
            else { throw Failure.closed }
        }
        return buffer
    }

    package static func send(_ data: Data, fd: Int32, until deadline: ContinuousClock.Instant) async throws {
        guard (1...frameLimit).contains(data.count) else { throw Failure.oversized }
        let prefix = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        _ = try await transfer(prefix + data, fd: fd, writing: true, until: deadline)
    }

    package static func receive(fd: Int32, until deadline: ContinuousClock.Instant,
                                maximum: Int = frameLimit) async throws -> Data {
        let header = try await transfer(Data(count: 4), fd: fd, writing: false, until: deadline)
        let length = header.reduce(0) { $0 * 256 + Int($1) }
        guard (1...maximum).contains(length) else { throw Failure.oversized }
        return try await transfer(Data(count: length), fd: fd, writing: false, until: deadline)
    }
}
