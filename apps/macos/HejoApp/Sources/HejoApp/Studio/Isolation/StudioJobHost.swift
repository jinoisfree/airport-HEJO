import Darwin
import Foundation
import StudioIPC

/// `HejoStudioHelper job`: 앱이 작업마다 띄우는 소유 헬퍼. 작업 VM·관측 확인·seed 넣기·작업 소켓을 소유하고
/// 작업 종료·취소·앱 종료(입력 닫힘)·배정 회수·신호에서 모두 정리한다.
@MainActor package enum StudioJobHost {
    @MainActor final class Parts {
        var server: StudioJobServer?
        var watch: StudioObserverWatch?
        var control: StudioGuestControl?
    }

    enum Event: Sendable {
        case started
        case message(StudioJobMessage)
        case closed
        case ended(String)
    }

    /// 제품 실행. 표준 입력·출력이 앱과의 통로다.
    package static func runProduct() async -> Int32 {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        guard let runBase = try? StudioRunDirectory.defaultBase(),
              let sockets = try? StudioJobSocket.defaultDirectory() else {
            AppLink.writeOnce(StudioJobMessage.ended("unavailable"), to: STDOUT_FILENO)
            return 1
        }
        let peer: any StudioPeerVerifier
        do { peer = try StudioSignaturePeer() } catch {
            AppLink.writeOnce(StudioJobMessage.ended("unsigned"), to: STDOUT_FILENO)
            return 1
        }
        let reason = await run(input: STDIN_FILENO, output: STDOUT_FILENO, backend: StudioJobVM(runBase: runBase),
                               socketDirectory: sockets, peer: peer, signals: true)
        return reason == "stopped" ? 0 : 1
    }

    /// 한 작업의 전체 수명. 끝난 이유를 돌려준다. 어느 경로로 끝나도 소켓·게스트·개인 폴더를 정리한다.
    static func run(input: Int32, output: Int32, backend: any StudioGuestBackend, socketDirectory: URL,
                    peer: any StudioPeerVerifier, observerStale: Duration = .milliseconds(1500),
                    startTimeout: Duration = .seconds(10), signals: Bool = false) async -> String {
        let (events, sink) = AsyncStream.makeStream(of: Event.self)
        let link = AppLink(input: input, output: output, sink: sink)
        link.start()
        var sources: [DispatchSourceSignal] = []
        if signals {
            for number in [SIGTERM, SIGINT, SIGHUP] {
                let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
                source.setEventHandler { sink.yield(.ended("signal")) }
                source.resume()
                sources.append(source)
            }
        }
        defer { sources.forEach { $0.cancel() } }
        var iterator = events.makeAsyncIterator()

        let timer = Task {
            guard (try? await Task.sleep(for: startTimeout)) != nil else { return }
            sink.yield(.ended("start_timeout"))
        }
        let first = await iterator.next()
        timer.cancel()
        // start는 프레임 검사(StudioJobMessage.isValid)에서 범위·seed 해시·상한을 이미 통과했다.
        guard case .message(let start) = first, start.kind == .start, let job = start.job,
              let generation = start.generation, let files = start.files, let seed = start.seed else {
            link.send(.ended("bad_start"))
            link.finish()
            return "bad_start"
        }

        let resolver = AppResolver(link: link, job: job, generation: generation)
        link.onResolved = { seq, assignment in Task { await resolver.fulfil(seq, assignment) } }
        let parts = Parts()
        // 시작(봉인·부팅·관측 확인·구성·seed 넣기)은 따로 돌린다. 그동안에도 중지·앱 종료·신호를 받아 바로 정리한다.
        // 작업 소켓은 seed를 모두 넣고 해시를 대조한 뒤에만 연다. 어느 단계든 실패하면 소켓 없이 끝난다.
        let startup = Task { @MainActor in
            do {
                let channels = try await backend.launch(stopped: { sink.yield(.ended($0)) })
                let observer = StudioObserverWatch(fd: channels.observer, staleAfter: observerStale,
                                                   record: { link.send(.observed($0)) },
                                                   violation: { sink.yield(.ended($0)) })
                parts.watch = observer
                observer.start()
                let guest = try StudioGuestControl(fd: channels.control)
                parts.control = guest
                try await guest.awaitReady(timeout: .seconds(60))
                // 실행기는 configure·write를 관측 확인(1.5초 안의 ack)이 있을 때만 받는다.
                guard await observer.waitFirstReport(timeout: .seconds(10)) else { throw IsolationError.timeout }
                try await guest.configure(files: files)
                try Task.checkCancellation()
                try await guest.seed(seed)
                try Task.checkCancellation()
                try StudioJobSocket.prepareDirectory(socketDirectory)
                let executor = StudioJobGuest(control: guest, files: Set(files), gate: { observer.refusal }) { outputs in
                    link.send(.exported(files: outputs))
                }
                let listener = try StudioJobServer(job: job, generation: generation, directory: socketDirectory,
                                                   peer: peer, callerResolver: resolver, executor: executor,
                                                   available: { observer.refusal })
                parts.server = listener
                try listener.start()
                sink.yield(.started)
            } catch is StudioSeedFailure {
                sink.yield(.ended("seed_failed"))
            } catch {
                sink.yield(.ended("start_failed"))
            }
        }
        var reason = "stopped"
        loop: while let event = await iterator.next() {
            switch event {
            case .started: link.send(StudioJobMessage(kind: .ready))
            case .message(let message):
                switch message.kind {
                case .resolved: continue
                case .stop: reason = "stopped"; break loop
                default: reason = "protocol"; break loop
                }
            case .closed: reason = "app_gone"; break loop
            case .ended(let why): reason = why; break loop
            }
        }
        startup.cancel()
        await startup.value
        // 정리 순서: 새 호출 차단(소켓 삭제) → 대기 중 판별 거절 → 게스트 종료 → 관측 종료 → 앱에 알림.
        parts.server?.stop()
        await resolver.cancelAll()
        if let control = parts.control { _ = try? await control.call("shutdown", timeout: .seconds(1)) }
        await backend.shutdown()
        parts.watch?.stop()
        link.send(.ended(StudioJobSocket.isIdentifier(reason) ? reason : "ended"))
        link.finish()
        return reason
    }
}

/// 앱 통로. 읽기는 전용 스레드, 쓰기는 잠금 아래 한 프레임씩. 쓰기 실패는 앱이 사라진 것으로 본다.
final class AppLink: @unchecked Sendable {
    private let input: Int32
    private let output: Int32
    private let sink: AsyncStream<StudioJobHost.Event>.Continuation
    private let lock = NSLock()
    private var broken = false
    var onResolved: (@Sendable (Int, String?) -> Void)?

    init(input: Int32, output: Int32, sink: AsyncStream<StudioJobHost.Event>.Continuation) {
        self.input = input
        self.output = output
        self.sink = sink
    }

    static func writeOnce(_ message: StudioJobMessage, to fd: Int32) {
        guard let frame = try? StudioJobChannel.frame(message) else { return }
        _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    func start() {
        Thread.detachNewThread { [self] in
            var reader = StudioJobChannel.Reader()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(input, &chunk, chunk.count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0, let messages = try? reader.append(Data(chunk[0..<n])) else { break }
                for message in messages {
                    if message.kind == .resolved, let seq = message.seq { onResolved?(seq, message.assignment) }
                    sink.yield(.message(message))
                }
            }
            sink.yield(.closed)
        }
    }

    func send(_ message: StudioJobMessage) {
        guard let frame = try? StudioJobChannel.frame(message) else { return }
        let failed = lock.withLock { () -> Bool in
            guard !broken else { return false }
            var offset = 0
            while offset < frame.count {
                let n = frame.withUnsafeBytes { write(output, $0.baseAddress!.advanced(by: offset), frame.count - offset) }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { broken = true; return true }
                offset += n
            }
            return false
        }
        if failed { sink.yield(.closed) }
    }

    func finish() {
        lock.withLock { broken = true }
        sink.finish()
    }
}

/// 실제 호출자 판별을 앱에 묻는다. 앱이 답하지 않거나(20초) 작업이 끝나면 nil, 즉 실행하지 않는다.
actor AppResolver: StudioCallerResolver {
    private let link: AppLink
    private let job: String
    private let generation: String
    private var seq = 0
    private var pending: [Int: CheckedContinuation<String?, Never>] = [:]
    private var closed = false

    init(link: AppLink, job: String, generation: String) {
        self.link = link
        self.job = job
        self.generation = generation
    }

    func assignment(for caller: StudioToolCaller) async -> String? {
        guard !closed, caller.job == job, caller.generation == generation, caller.isWellFormed else { return nil }
        seq += 1
        let id = seq
        return await withCheckedContinuation { continuation in
            pending[id] = continuation
            link.send(.resolve(seq: id, caller: caller))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                await self?.fulfil(id, nil)
            }
        }
    }

    func fulfil(_ id: Int, _ assignment: String?) {
        pending.removeValue(forKey: id)?.resume(returning: assignment)
    }

    func cancelAll() {
        closed = true
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(returning: nil) }
    }
}
