import Darwin
import Foundation
import StudioIPC

/// 앱이 작업 VM 헬퍼(`HejoStudioHelper job`)를 작업마다 하나 띄우는 요청.
/// files는 확정 범위(배정 `work`, 단계 `implement`, 정규화된 경로 1–64개)이고
/// seed는 files의 경로마다 정확히 하나씩 현재 내용(없는 파일은 빈 content)이다.
/// 형식·해시·상한(파일당 512 KiB, 합계 8 MiB)이 맞지 않으면 헬퍼를 띄우지 않는다.
struct StudioJobLaunch: Sendable, Equatable {
    let job: String
    let generation: String
    let files: [String]
    let seed: [StudioSeedFile]
}

/// exported는 헬퍼가 해시를 확인하고 이 앱이 범위 안인지 다시 확인한 반출 파일들이다.
enum StudioJobEvent: Sendable, Equatable {
    case observed(String)
    case exported(files: [StudioSeedFile])
    case ended(String)
}

/// 작업 VM 헬퍼의 수명·취소·중복 실행 방지만 맡는다. 판정은 서버(G)가 한다.
/// - 같은 (작업, 세대)는 한 번만 시작한다. 끝난 작업을 다시 열려면 새 세대가 필요하다(새 소켓).
/// - 헬퍼가 끊기거나 결과가 불명이면 작업을 끝낸 것으로 본다. 자동으로 다시 보내거나 다른 실행기·호스트로 넘기지 않는다.
/// - 도구 호출자 판별(resolve)은 세대가 그대로일 때만 주입된 판별기에 묻는다.
actor StudioJobRegistry {
    typealias Resolver = @Sendable (StudioToolCaller) async -> String?

    private var used = Set<String>()
    private var active = [String: Session]()
    private var ending = Set<String>()
    private let grace: Duration
    private let readyTimeout: Duration

    init(grace: Duration = .seconds(5), readyTimeout: Duration = .seconds(180)) {
        self.grace = grace
        self.readyTimeout = readyTimeout
    }

    /// 서명된 앱 묶음 안의 헬퍼를 작업 모드로 띄울 프로세스. 환경 변수는 비운다(토큰을 넘기지 않는다).
    static func helperProcess(bundle: Bundle = .main) -> Process {
        let process = Process()
        process.executableURL = bundle.bundleURL.appendingPathComponent("Contents/Helpers/HejoStudioHelper")
        process.arguments = ["job"]
        process.environment = [:]
        return process
    }

    /// 헬퍼가 VM 부팅·구성·작업 소켓 준비를 끝내고 ready를 보내면 돌아온다. 실패하면 헬퍼를 끝내고 오류를 낸다.
    func start(_ launch: StudioJobLaunch, process: Process, resolve: @escaping Resolver,
               events: @escaping @Sendable (StudioJobEvent) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let start = StudioJobMessage.start(job: launch.job, generation: launch.generation, files: launch.files,
                                           seed: launch.seed)
        guard (try? StudioJobChannel.frame(start)) != nil, active[launch.job] == nil,
              used.insert(launch.job + "#" + launch.generation).inserted
        else { throw StudioFailure.invalidResponse }
        let session = try Session(launch: launch, process: process, resolve: resolve, events: events)
        active[launch.job] = session
        do {
            try process.run()
            try session.child.close()
            try session.send(start)
            try await session.waitReady(until: .now + readyTimeout)
        } catch {
            await end(launch.job, reason: "start_failed")
            throw error is CancellationError ? error : StudioFailure.unavailable
        }
        session.pump = Task { [weak self] in
            let reason = await session.pumpUntilEnd()
            await self?.end(launch.job, reason: reason)
        }
    }

    func generation(of job: String) -> String? { active[job]?.launch.generation }

    /// 작업 종료·취소. 소켓과 VM이 사라질 때까지 기다리고, 끝나지 않으면 강제로 끝낸다.
    func stop(job: String) async {
        await end(job, reason: "stopped")
    }

    /// 배정 회수 또는 세대 변경. 지금 세대와 다르거나 회수되면 그 세대의 헬퍼를 바로 끝낸다.
    func revoke(job: String, current generation: String?) async {
        guard let session = active[job], session.launch.generation != generation else { return }
        await end(job, reason: "revoked")
    }

    /// 앱 종료. 모든 작업 헬퍼를 끝낸다.
    func stopAll() async {
        // 다른 경로에서 이미 정리 중인 작업도 끝날 때까지 기다린다.
        while let job = active.keys.first {
            if ending.contains(job) { try? await Task.sleep(for: .milliseconds(10)) }
            else { await end(job, reason: "app_exit") }
        }
    }

    var running: [String] { Array(active.keys) }

    private func end(_ job: String, reason: String) async {
        // 정리가 끝나고 종료 알림을 보낸 뒤에야 목록에서 뺀다. 그 사이 같은 작업은 새로 시작할 수 없다.
        guard let session = active[job], ending.insert(job).inserted else { return }
        await session.terminate(grace: grace)
        session.events(.ended(reason))
        active[job] = nil
        ending.remove(job)
    }

    // MARK: 옛 일회 개발 경로

    /// 옛 일회 개발 요청(GuestJob)은 더 실행하지 않는다. 헬퍼를 띄우지 않고 실패로 닫는다.
    func execute(_ job: StudioJob, process: Process) async throws -> StudioResult {
        throw StudioFailure.unavailable
    }

    /// 다시 보내기·다른 실행기로의 재시도 경로는 없다.
    func recover(id: UUID, inputHash: Data) async throws -> StudioResult {
        throw StudioFailure.unavailable
    }

    // 파일 기술자와 프로세스는 이 세션만 소유한다.
    private final class Session: @unchecked Sendable {
        let launch: StudioJobLaunch
        let process: Process
        let control: FileHandle
        let child: FileHandle
        let resolve: Resolver
        let events: @Sendable (StudioJobEvent) -> Void
        var pump: Task<Void, Never>?
        private var reader = StudioJobChannel.Reader()
        private var queued: [StudioJobMessage] = []
        private let lock = NSLock()
        private var closed = false
        private var resolving = Set<Int>()

        init(launch: StudioJobLaunch, process: Process, resolve: @escaping Resolver,
             events: @escaping @Sendable (StudioJobEvent) -> Void) throws {
            self.launch = launch
            self.process = process
            self.resolve = resolve
            self.events = events
            var sockets = [Int32](repeating: -1, count: 2)
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw StudioFailure.unavailable }
            control = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
            child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
            var one: Int32 = 1
            guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
                  fcntl(sockets[0], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(sockets[1], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(sockets[0], F_SETFL, O_NONBLOCK) == 0 else { throw StudioFailure.unavailable }
            process.standardInput = child
            process.standardOutput = child
            process.standardError = FileHandle.nullDevice
        }

        deinit { closeAll() }

        func closeAll() {
            let first = lock.withLock { () -> Bool in
                defer { closed = true }
                return !closed
            }
            guard first else { return }
            try? control.close()
            try? child.close()
        }

        func send(_ message: StudioJobMessage) throws {
            let frame = try StudioJobChannel.frame(message)
            try lock.withLock {
                guard !closed else { throw StudioFailure.unavailable }
                var offset = 0
                let deadline = ContinuousClock.now + .seconds(5)
                while offset < frame.count {
                    guard ContinuousClock.now < deadline else { throw StudioFailure.unavailable }
                    let n = frame.withUnsafeBytes {
                        Darwin.write(control.fileDescriptor, $0.baseAddress!.advanced(by: offset), frame.count - offset)
                    }
                    if n > 0 { offset += n }
                    else if n < 0 && (errno == EAGAIN || errno == EINTR) { usleep(1000) }
                    else { throw StudioFailure.unavailable }
                }
            }
        }

        /// 다음 메시지. 통로가 닫히거나 형식이 틀리면 nil.
        private func next(until deadline: ContinuousClock.Instant?) async throws -> StudioJobMessage? {
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                if !queued.isEmpty { return queued.removeFirst() }
                try Task.checkCancellation()
                if let deadline, ContinuousClock.now >= deadline { throw StudioFailure.unavailable }
                guard lock.withLock({ !closed }) else { return nil }
                let n = Darwin.read(control.fileDescriptor, &chunk, chunk.count)
                if n > 0 {
                    guard let messages = try? reader.append(Data(chunk[0..<n])) else { return nil }
                    queued += messages
                } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(10))
                } else { return nil }
            }
        }

        func waitReady(until deadline: ContinuousClock.Instant) async throws {
            while let message = try await next(until: deadline) {
                switch message.kind {
                case .ready: return
                case .observed: if let line = message.line { events(.observed(line)) }
                default: throw StudioFailure.unavailable
                }
            }
            throw StudioFailure.unavailable
        }

        /// ready 이후 헬퍼가 보내는 메시지를 처리한다. 끝난 이유를 돌려준다.
        func pumpUntilEnd() async -> String {
            while true {
                guard let message = try? await next(until: nil) else { return "helper_gone" }
                switch message.kind {
                case .observed: if let line = message.line { events(.observed(line)) }
                case .exported:
                    // 해시·상한은 프레임 검사에서 확인했다. 범위 밖 경로가 하나라도 있으면 통째로 버린다.
                    if let outputs = message.outputs, Set(outputs.map(\.path)).isSubset(of: Set(launch.files)) {
                        events(.exported(files: outputs))
                    }
                case .resolve:
                    guard let seq = message.seq, let caller = message.caller,
                          lock.withLock({ resolving.insert(seq).inserted }) else { return "protocol" }
                    Task { [self] in
                        var answer: String?
                        if caller.job == launch.job, caller.generation == launch.generation {
                            answer = await resolve(caller)
                        }
                        if let value = answer, value != StudioWorkScope.assignment { answer = nil }
                        try? send(.resolved(seq: seq, assignment: answer))
                    }
                case .ended: return message.reason ?? "ended"
                default: return "protocol"
                }
            }
        }

        /// stop을 보내고 grace 안에 끝나지 않으면 SIGTERM, 다시 grace 뒤 SIGKILL.
        func terminate(grace: Duration) async {
            try? send(StudioJobMessage(kind: .stop))
            if process.processIdentifier > 0 {
                if !(await exited(within: grace)) {
                    process.terminate()
                    if !(await exited(within: grace)) {
                        kill(process.processIdentifier, SIGKILL)
                        _ = await exited(within: .seconds(5))
                    }
                }
            }
            pump?.cancel()
            closeAll()
        }

        private func exited(within duration: Duration) async -> Bool {
            let deadline = ContinuousClock.now + duration
            while process.isRunning {
                guard ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return true
        }
    }
}
