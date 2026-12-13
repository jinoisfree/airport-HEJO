import Darwin
import Foundation

package enum StudioSocket {
    package enum Role: String { case consent, tool }
    enum Failure: Error { case unavailable }

    package static func bind(_ role: Role, in directory: URL) throws -> (Int32, @Sendable () -> Void) {
        let ipc = directory.appendingPathComponent("IPC")
        var info = stat()
        for folder in [directory, ipc] {
            guard folder.isFileURL, lstat(folder.path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
                  info.st_mode & 0o777 == 0o700 else { throw Failure.unavailable }
        }
        let path = ipc.appendingPathComponent(role.rawValue + ".sock").path
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path),
              !bytes.dropLast().contains(0) else { throw Failure.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        var ready = false
        defer { if !ready { close(fd) } }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              withUnsafePointer(to: &address, { pointer in
                  pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                      Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                  }
              }) == 0 else { throw Failure.unavailable }
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid()
        else { throw Failure.unavailable }
        let identity = info
        let cleanup: @Sendable () -> Void = {
            var current = stat()
            if lstat(path, &current) == 0, current.st_dev == identity.st_dev, current.st_ino == identity.st_ino {
                unlink(path)
            }
        }
        guard chmod(path, 0o600) == 0, Darwin.listen(fd, 4) == 0 else {
            cleanup()
            throw Failure.unavailable
        }
        ready = true
        return (fd, cleanup)
    }
}
