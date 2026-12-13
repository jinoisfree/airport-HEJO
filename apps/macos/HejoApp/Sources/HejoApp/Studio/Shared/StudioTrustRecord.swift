import Darwin
import Foundation

/// 실행 관리자가 발급한 단기 기록만 읽는다. 사용자 설정으로 경로를 바꿀 수 없다.
struct StudioTrustRecord: Equatable, Sendable {
    private enum Failure: Error { case directory, file, invalidRecord, invalidLifetime }
    private static let byteCount = 172

    let directory: URL
    let serverID: String
    let appToken: Data
    let appHash: String
    let pythonToken: Data
    let pythonHash: String
    let leafHash: String
    let expires: UInt64

    static func load() throws -> StudioTrustRecord {
        let base = URL(fileURLWithPath: "/private/var/db/hejo-studio/\(geteuid())", isDirectory: true)
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var parent = AT_FDCWD
        defer { if parent != AT_FDCWD { close(parent) } }
        var info = stat()
        // 루트부터 한 단계씩 열고 검사한 디렉터리의 기술자로만 다음 항목을 연다.
        for component in base.pathComponents {
            let next = openat(parent, component, flags | O_DIRECTORY)
            guard next >= 0 else { throw Failure.directory }
            if parent != AT_FDCWD { close(parent) }
            parent = next
            guard fstat(parent, &info) == 0, trustedDirectory(info) else { throw Failure.directory }
        }
        let fd = openat(parent, "trust.v1", flags)
        guard fd >= 0 else { throw Failure.file }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, trustedFile(info) else { throw Failure.file }
        var bytes = Data(count: byteCount + 1)
        let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count == byteCount else { throw Failure.file }
        bytes.removeLast()
        let now = time(nil)
        guard now >= 0 else { throw Failure.invalidLifetime }
        return try StudioTrustRecord(bytes: bytes, base: base, now: UInt64(now))
    }

    static func trustedDirectory(_ info: stat) -> Bool {
        info.st_uid == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o022 == 0
    }

    static func trustedFile(_ info: stat) -> Bool {
        info.st_uid == 0 && info.st_gid == getegid() && info.st_nlink == 1 &&
            info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o7777 == 0o440 &&
            info.st_size == byteCount
    }

    init(bytes: Data, base: URL, now: UInt64) throws {
        guard bytes.count == Self.byteCount, bytes.starts(with: "HEJOTR01".utf8)
        else { throw Failure.invalidRecord }
        expires = bytes.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard expires > now, expires - now <= 300 else { throw Failure.invalidLifetime }

        var remaining = bytes.dropFirst(16)
        func field(_ size: Int) throws -> Data {
            let value = remaining.prefix(size)
            guard value.contains(where: { $0 != 0 }) else { throw Failure.invalidRecord }
            remaining = remaining.dropFirst(size)
            return Data(value)
        }
        func hash() throws -> String {
            try field(20).map { String(format: "%02x", $0) }.joined()
        }
        directory = base.appendingPathComponent("session", isDirectory: true)
        serverID = try field(32).base64EncodedString()
        appToken = try field(32)
        appHash = try hash()
        pythonToken = try field(32)
        pythonHash = try hash()
        leafHash = try hash()
    }
}
