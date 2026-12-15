import Darwin
import Foundation
import StudioIPC

/// 신뢰된 시작 주체가 양쪽 프로세스를 고정한 경우에만 한 건을 받는다.
@MainActor package struct StudioToolRelay {
    private let directory: URL
    private let peer: StudioPeerPin
    private let stillTrusted: @Sendable () -> Bool

    package init(directory: URL, peer: StudioPeerPin, stillTrusted: @escaping @Sendable () -> Bool) {
        self.directory = directory
        self.peer = peer
        self.stillTrusted = stillTrusted
    }

    package func serveOnce() async throws {
        try await serveOnce(onListening: {}, execute: StudioVM.runTool)
    }

    func serveOnce(onListening: () throws -> Void,
                   execute: @MainActor (Data, @Sendable () throws -> Void) async throws -> Data) async throws {
        guard stillTrusted() else { throw IsolationError.signature }
        let (listener, cleanup) = try StudioSocket.bind(.tool, in: directory)
        defer { close(listener); cleanup() }
        try onListening()
        let deadline = ContinuousClock.now + .seconds(3)
        let client: Int32
        while true {
            try Task.checkCancellation()
            // 먼저 받아 보고 기다릴 때만 시한을 본다(늦게 깨어나도 이미 온 연결은 받는다).
            let fd = accept(listener, nil, nil)
            if fd >= 0 { client = fd; break }
            guard errno == EAGAIN || errno == EINTR else { throw IsolationError.devices }
            guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
        defer { close(client) }
        guard fcntl(client, F_SETFD, FD_CLOEXEC) == 0 else { throw IsolationError.devices }
        @Sendable func verify() throws {
            try Task.checkCancellation()
            try peer.verify(client)
            guard stillTrusted() else { throw IsolationError.signature }
        }
        let channel = try StudioFrames(fd: client, timeout: .seconds(3))
        try verify()
        try await channel.ready()
        let job = try ToolRequest.parse(await channel.receive())
        try verify()
        let result = try job.checkedResult(await execute(job.payload, verify))
        try verify()
        let reply = try StudioFrames(fd: client, timeout: .seconds(3))
        try await reply.send(result)
        try await reply.confirmReceipt()
    }
}
