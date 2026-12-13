import CryptoKit
import Darwin
import Foundation

/// 한 개발 대화의 실행 기록. 사용한 ID는 대화가 끝날 때까지 재사용하지 않는다.
actor StudioJobRegistry {
    private var started = Set<UUID>()
    private var pending = [UUID: Session]()
    private let grace: Duration

    init(grace: Duration = .seconds(5)) { self.grace = grace }

    func execute(_ job: StudioJob, process: Process) async throws -> StudioResult {
        try Task.checkCancellation()
        let input = try job.encodedInput()
        guard started.insert(job.id).inserted else { throw StudioFailure.invalidResponse }
        let session = try Session(process: process, hash: Data(SHA256.hash(data: input)))
        var retained = false
        defer { if !retained { session.close() } }
        try process.run()
        try session.child.close()
        let header = withUnsafeBytes(of: UInt32(input.count).bigEndian) { Data($0) }
        try await session.write(header + input)
        let reply: StudioResult
        do {
            reply = try await session.response(from: session.output, id: job.id)
        } catch let error as URLError where error.code == .networkConnectionLost {
            try Task.checkCancellation()
            guard process.isRunning else { throw error }
            session.deadline = min(session.deadline, .now + grace)
            pending[job.id] = session
            retained = true
            Task { [weak self, grace, id = job.id] in
                try? await Task.sleep(for: grace)
                await self?.expire(id)
            }
            throw error
        }
        try await session.write(Data([0]))
        try await session.finished()
        return reply
    }

    private func expire(_ id: UUID) {
        pending.removeValue(forKey: id)?.close()
    }

    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        guard let session = pending.removeValue(forKey: id) else { throw URLError(.networkConnectionLost) }
        defer { session.close() }
        try Task.checkCancellation()
        guard session.hash == inputHash else { throw StudioFailure.invalidResponse }
        guard session.process.isRunning else { throw URLError(.networkConnectionLost) }
        let key = withUnsafeBytes(of: id.uuid) { Data($0) }
        try await session.write(Data([1]) + key + inputHash)
        let reply = try await session.response(from: session.control, id: id)
        try await session.finished()
        return reply
    }

    // 파일 기술자는 이 actor 안에서만 소유한다. 헬퍼는 결과 수신 확인까지 살아 있어야 한다.
    private final class Session {
        let process: Process
        let hash: Data
        let control, child, output: FileHandle
        var deadline = ContinuousClock.now + .seconds(120)
        private var closed = false

        init(process: Process, hash: Data) throws {
            self.process = process
            self.hash = hash
            var sockets = [Int32](repeating: -1, count: 2)
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw StudioFailure.unavailable }
            control = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
            child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
            let pipe = Pipe()
            output = pipe.fileHandleForReading
            var one: Int32 = 1
            guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
                  fcntl(sockets[0], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(sockets[1], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(sockets[0], F_SETFL, O_NONBLOCK) == 0,
                  fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw StudioFailure.unavailable }
            process.standardInput = child
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
        }

        deinit { close() }
        func close() {
            guard !closed else { return }
            closed = true
            try? control.close()
            try? child.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }

        func check() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
        }

        func transfer(_ bytes: Data, _ file: FileHandle, writing: Bool = false,
                      isolation: isolated (any Actor)? = #isolation) async throws -> Data {
            var buffer = bytes
            var offset = 0
            while offset < buffer.count {
                try check()
                let count = buffer.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Int in
                    let pointer = raw.baseAddress!.advanced(by: offset)
                    return writing ? Darwin.write(file.fileDescriptor, pointer, raw.count - offset)
                                   : Darwin.read(file.fileDescriptor, pointer, raw.count - offset)
                }
                if count > 0 { offset += count }
                else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(10))
                } else { throw URLError(.networkConnectionLost) }
            }
            return buffer
        }

        func write(_ data: Data, isolation: isolated (any Actor)? = #isolation) async throws {
            _ = try await transfer(data, control, writing: true)
        }

        func response(from file: FileHandle, id: UUID,
                      isolation: isolated (any Actor)? = #isolation) async throws -> StudioResult {
            let header = try await transfer(Data(count: 68), file)
            let count = header.suffix(4).reduce(0) { $0 * 256 + Int($1) }
            guard header.prefix(32) == hash, (1...1 << 20).contains(count) else { throw StudioFailure.invalidResponse }
            let body = try await transfer(Data(count: count), file)
            guard Data(SHA256.hash(data: body)) == header[32..<64] else { throw StudioFailure.invalidResponse }
            let result = try JSONDecoder().decode(StudioResult.self, from: body)
            guard result.id == id else { throw StudioFailure.invalidResponse }
            return result
        }

        func finished(isolation: isolated (any Actor)? = #isolation) async throws {
            while process.isRunning {
                try check()
                try await Task.sleep(for: .milliseconds(10))
            }
            try check()
            guard process.terminationReason == .exit, process.terminationStatus == 0
            else { throw StudioFailure.unavailable }
        }
    }
}
