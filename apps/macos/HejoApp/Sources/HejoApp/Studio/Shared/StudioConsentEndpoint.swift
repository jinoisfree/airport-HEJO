import Darwin
import Foundation
import StudioIPC

/// 신뢰된 실행 관리자가 서버와 프로세스를 함께 고정한다. 최초 접속 정보로 등록하지 않는다.
struct StudioConsentEndpoint: Sendable {
    let directory: URL
    let serverID: String
    let peer: StudioPeerPin
    var stillTrusted: @Sendable () -> Bool = { true }

    @MainActor func listen(session: StudioConsentSession) throws -> StudioConsentListener {
        guard serverID == session.serverID, !serverID.isEmpty, stillTrusted() else { throw StudioConsentError.unavailable }
        guard let (fd, cleanup) = try? StudioSocket.bind(.consent, in: directory)
        else { throw StudioConsentError.unavailable }
        return StudioConsentListener(fd: fd, peer: peer, session: session, cleanup: cleanup)
    }
}

@MainActor
final class StudioConsentListener {
    private let source: DispatchSourceRead
    private let cleanup: @Sendable () -> Void
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var stopped = false

    fileprivate init(fd: Int32, peer: StudioPeerPin, session: StudioConsentSession,
                     cleanup: @escaping @Sendable () -> Void) {
        self.cleanup = cleanup
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            guard self.workers.count < 4, fcntl(client, F_SETFD, FD_CLOEXEC) == 0 else {
                close(client)
                return
            }
            let id = UUID()
            self.workers[id] = Task { [weak self] in
                defer { self?.workers[id] = nil }
                try? await Self.exchange(client, peer: peer) { [weak self] request in
                    guard self?.stopped == false else { throw StudioConsentError.unavailable }
                    return try session.reply(to: request, boundServerID: session.serverID)
                }
            }
        }
        source.resume()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        source.cancel()
        workers.values.forEach { $0.cancel() }
        cleanup()
    }

    private nonisolated static func exchange(_ fd: Int32, peer: StudioPeerPin,
        reply: @MainActor @Sendable (Data) throws -> Data) async throws {
        defer { close(fd) }
        let deadline = ContinuousClock.now + .seconds(3)
        var one: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0 else { throw StudioConsentError.unavailable }
        try peer.verify(fd)
        func transfer(_ data: Data, writing: Bool = false) async throws -> Data {
            var buffer = data
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                // 먼저 주고받아 보고 기다릴 때만 시한을 본다(늦게 깨어나도 이미 온 바이트는 처리한다).
                let n = buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int in
                    let start = bytes.baseAddress!.advanced(by: offset)
                    return writing ? write(fd, start, bytes.count - offset) : read(fd, start, bytes.count - offset)
                }
                if n > 0 { offset += n }
                else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    guard ContinuousClock.now < deadline else { throw StudioConsentError.unavailable }
                    try await Task.sleep(for: .milliseconds(5))
                }
                else { throw StudioConsentError.unavailable }
            }
            return buffer
        }
        let header = try await transfer(Data(count: 4))
        let length = header.reduce(0) { $0 * 256 + Int($1) }
        guard (1...1024).contains(length) else { throw StudioConsentError.changed }
        let request = try await transfer(Data(count: length))
        try peer.verify(fd)
        guard ContinuousClock.now < deadline else { throw StudioConsentError.unavailable }
        let result = try await reply(request)
        let prefix = withUnsafeBytes(of: UInt32(result.count).bigEndian) { Data($0) }
        _ = try await transfer(prefix + result, writing: true)
    }
}
