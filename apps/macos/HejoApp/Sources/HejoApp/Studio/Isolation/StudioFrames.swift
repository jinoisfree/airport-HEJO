import Darwin
import Foundation

struct StudioFrames: Sendable {
    let fd: Int32
    let end: ContinuousClock.Instant

    init(fd: Int32, timeout: Duration) throws {
        self.fd = fd
        var one: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0 else { throw IsolationError.devices }
        self.end = .now + timeout
    }

    private func transfer(_ bytes: Data, writing: Bool) async throws -> Data {
        var buffer = bytes
        var offset = 0
        while offset < buffer.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < end else { throw IsolationError.timeout }
            let n = buffer.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) -> Int in
                let start = ptr.baseAddress!.advanced(by: offset)
                return writing ? write(fd, start, ptr.count-offset) : read(fd, start, ptr.count-offset)
            }
            if n > 0 { offset += n }
            else if n < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(10)) }
            else { throw IsolationError.protocolViolation }
        }
        return buffer
    }
    func ready() async throws {
        _ = try await transfer(Data("HEJOTO01".utf8), writing: true)
    }

    func confirmReceipt() async throws {
        guard try await transfer(Data(count: 1), writing: false) == Data([1])
        else { throw IsolationError.protocolViolation }
    }

    func send(_ data: Data) async throws {
        guard data.count <= StudioVM.limit else { throw IsolationError.protocolViolation }
        let prefix = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        _ = try await transfer(prefix + data, writing: true)
    }
    func receive(maximum: Int = StudioVM.limit) async throws -> Data {
        let header = try await transfer(Data(count: 4), writing: false)
        let length = header.reduce(0) { $0 * 256 + Int($1) }
        guard (1...maximum).contains(length) else { throw IsolationError.protocolViolation }
        return try await transfer(Data(count: length), writing: false)
    }
}
