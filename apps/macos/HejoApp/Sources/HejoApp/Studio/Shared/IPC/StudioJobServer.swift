import Darwin
import Foundation

/// 도구 호출 한 건의 호출 주장. 세션 ID는 Paseo가 도구 프로세스에 넣은 `PASEO_AGENT_ID`,
/// 도구 호출 ID는 `_meta["claudecode/toolUseId"]`다. 이 값만으로 실행하지 않고 앱 쪽 판별을 거친다.
package struct StudioToolCaller: Codable, Sendable, Equatable {
    package let job: String
    package let generation: String
    package let session: String
    package let toolUse: String

    package init(job: String, generation: String, session: String, toolUse: String) {
        self.job = job
        self.generation = generation
        self.session = session
        self.toolUse = toolUse
    }

    package static func isCallerID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }

    package var isWellFormed: Bool {
        StudioJobSocket.isIdentifier(job) && StudioJobSocket.isIdentifier(generation) &&
            Self.isCallerID(session) && Self.isCallerID(toolUse)
    }
}

/// 실제 호출자(상위 세션 또는 그 하위 에이전트)를 데몬 기록에서 찾아 그 호출자의 배정 ID를 돌려준다.
/// 찾지 못하거나 세대가 바뀌었으면 nil이고, 그러면 아무것도 실행하지 않는다.
package protocol StudioCallerResolver: Sendable {
    func assignment(for caller: StudioToolCaller) async -> String?
}

/// 판정을 통과해 게스트로 갈 호출 한 건. run의 path는 실행기 요청의 `test`(배정된 `test*.py`)다.
package struct StudioGuestCall: Sendable, Equatable {
    package enum Operation: String, Sendable, CaseIterable { case write, read, list, run, export }

    package let operation: Operation
    package let assignment: String
    package let path: String?
    package let content: String?

    package init(operation: Operation, assignment: String, path: String? = nil, content: String? = nil) {
        self.operation = operation
        self.assignment = assignment
        self.path = path
        self.content = content
    }

    /// 배정 경로 기준 상대 경로. 실행기 normalise와 같은 규칙(StudioWorkScope.isPath)이다.
    package static func isPath(_ path: String) -> Bool { StudioWorkScope.isPath(path) }

    static let contentLimit = StudioWorkScope.contentLimit
}

/// 작업 VM의 게스트 실행기로만 전달한다. 응답은 "ok"를 가진 JSON 객체다. 호스트에서는 아무것도 실행하지 않는다.
package protocol StudioGuestExecutor: Sendable {
    func perform(_ call: StudioGuestCall) async throws -> Data
}

package enum StudioToolRefusal: String, Sendable, CaseIterable {
    case callerUnverified = "caller_unverified"
    case forgedAssignment = "forged_assignment"
    case wrongJob = "wrong_job"
    case staleGeneration = "stale_generation"
    case jobClosed = "job_closed"
    case badRequest = "bad_request"
    case duplicateCall = "duplicate_call"
    case observerLost = "observer_lost"
    case guestUnavailable = "guest_unavailable"
    case peerRejected = "peer_rejected"
    case socketUnavailable = "socket_unavailable"

    package var reply: Data {
        Data(#"{"ok":false,"reason":"\#(rawValue)"}"#.utf8)
    }
}

/// 작업 VM을 소유한 헬퍼의 작업 소켓 수신기. job_id와 배정 세대 하나에 묶인다.
/// 연결마다 상대 서명 확인 → 인사(job, generation) → 요청 한 건 → 응답 한 건으로 끝난다.
package final class StudioJobServer: @unchecked Sendable {
    package let job: String
    package let generation: String
    package let path: String
    private let directory: URL
    private let peer: any StudioPeerVerifier
    private let resolver: any StudioCallerResolver
    private let executor: any StudioGuestExecutor
    private let available: @Sendable () -> StudioToolRefusal?
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "studio.job.socket")
    private var source: DispatchSourceRead?
    private var cleanup: (@Sendable () -> Void)?
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var used = Set<String>()
    private var stopped = false

    package init(job: String, generation: String, directory: URL, peer: any StudioPeerVerifier,
                 callerResolver: any StudioCallerResolver, executor: any StudioGuestExecutor,
                 available: @escaping @Sendable () -> StudioToolRefusal? = { nil }) throws {
        guard StudioJobSocket.isIdentifier(job), StudioJobSocket.isIdentifier(generation)
        else { throw StudioJobSocket.Failure.invalidIdentifier }
        self.job = job
        self.generation = generation
        self.directory = directory
        self.path = try StudioJobSocket.path(job: job, in: directory)
        self.peer = peer
        self.resolver = callerResolver
        self.executor = executor
        self.available = available
    }

    deinit { stop() }

    package var isStopped: Bool { lock.withLock { stopped } }

    package func start() throws {
        try lock.withLock {
            guard !stopped, source == nil else { throw StudioJobSocket.Failure.unavailable }
            let (fd, cleanup) = try StudioJobSocket.bind(job: job, in: directory)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptPending(fd) }
            source.setCancelHandler { close(fd) }
            self.source = source
            self.cleanup = cleanup
            source.resume()
        }
    }

    /// 소켓 파일을 지우고 수신과 진행 중 연결을 모두 끝낸다. 여러 번 불러도 된다.
    package func stop() {
        let (source, cleanup, workers) = lock.withLock { () -> (DispatchSourceRead?, (@Sendable () -> Void)?, [Task<Void, Never>]) in
            stopped = true
            defer { self.source = nil; self.cleanup = nil; self.workers = [:] }
            return (self.source, self.cleanup, Array(self.workers.values))
        }
        cleanup?()
        source?.cancel()
        workers.forEach { $0.cancel() }
    }

    private func acceptPending(_ listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            let id = UUID()
            let accepted = lock.withLock { () -> Bool in
                guard !stopped, workers.count < 8 else { return false }
                workers[id] = Task { [weak self] in
                    await self?.handle(client)
                    self?.finish(id)
                }
                return true
            }
            if !accepted { close(client) }
        }
    }

    private func finish(_ id: UUID) { lock.withLock { _ = workers.removeValue(forKey: id) } }

    private func handle(_ fd: Int32) async {
        defer { close(fd) }
        let deadline = ContinuousClock.now + .seconds(10)
        do {
            try StudioJobSocket.configure(fd)
            try peer.verify(fd)
        } catch { return }
        let hello = Data(#"{"generation":"\#(generation)","job":"\#(job)","v":1}"#.utf8)
        guard (try? await StudioJobSocket.send(hello, fd: fd, until: deadline)) != nil,
              let body = try? await StudioJobSocket.receive(fd: fd, until: deadline) else { return }
        let reply = await answer(body) { [peer] in try peer.verify(fd) }
        try? await StudioJobSocket.send(reply, fd: fd, until: .now + .seconds(10))
    }

    /// 요청 한 건을 판정하고 허용된 것만 게스트로 보낸다. 거절 사유 순서는 고정이다.
    package func answer(_ body: Data, verifyPeer: () throws -> Void) async -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(object.keys) == ["job", "generation", "session", "toolUse", "arguments"],
              let job = object["job"] as? String, let generation = object["generation"] as? String,
              let arguments = object["arguments"] as? [String: Any]
        else { return StudioToolRefusal.badRequest.reply }
        guard job == self.job else { return StudioToolRefusal.wrongJob.reply }
        guard generation == self.generation else { return StudioToolRefusal.staleGeneration.reply }
        guard !isStopped else { return StudioToolRefusal.jobClosed.reply }
        guard let session = object["session"] as? String, let toolUse = object["toolUse"] as? String,
              StudioToolCaller.isCallerID(session), StudioToolCaller.isCallerID(toolUse)
        else { return StudioToolRefusal.callerUnverified.reply }
        guard let parsed = Self.parse(arguments) else { return StudioToolRefusal.badRequest.reply }
        do { try verifyPeer() } catch { return StudioToolRefusal.peerRejected.reply }
        let fresh = lock.withLock { used.insert(toolUse).inserted }
        guard fresh else { return StudioToolRefusal.duplicateCall.reply }
        let caller = StudioToolCaller(job: job, generation: generation, session: session, toolUse: toolUse)
        guard let assignment = await resolver.assignment(for: caller), StudioJobSocket.isIdentifier(assignment)
        else { return StudioToolRefusal.callerUnverified.reply }
        if let claimed = parsed.assignment, claimed != assignment { return StudioToolRefusal.forgedAssignment.reply }
        guard !isStopped, !Task.isCancelled else { return StudioToolRefusal.jobClosed.reply }
        if let refusal = available() { return refusal.reply }
        do { try verifyPeer() } catch { return StudioToolRefusal.peerRejected.reply }
        let call = StudioGuestCall(operation: parsed.operation, assignment: assignment,
                                   path: parsed.path, content: parsed.content)
        guard let reply = try? await executor.perform(call),
              (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["ok"] is Bool
        else { return StudioToolRefusal.guestUnavailable.reply }
        return reply
    }

    private struct Parsed {
        let operation: StudioGuestCall.Operation
        let assignment, path, content: String?
    }

    /// 도구 인자. run은 `test`(또는 같은 뜻의 `path`, 둘 중 하나만)로 배정된 `test*.py`를 고른다.
    /// propose_scope는 도구 중계가 소켓 없이 답하므로 여기까지 오면 형식 오류다.
    private static func parse(_ arguments: [String: Any]) -> Parsed? {
        guard Set(arguments.keys).isSubset(of: ["op", "assignment", "path", "content", "test"]),
              let raw = arguments["op"] as? String, let operation = StudioGuestCall.Operation(rawValue: raw)
        else { return nil }
        var assignment: String?
        if let value = arguments["assignment"] {
            guard let text = value as? String, StudioJobSocket.isIdentifier(text) else { return nil }
            assignment = text
        }
        var path = arguments["path"] as? String
        let content = arguments["content"] as? String
        let test = arguments["test"] as? String
        guard (arguments["path"] == nil) == (path == nil), (arguments["content"] == nil) == (content == nil),
              (arguments["test"] == nil) == (test == nil) else { return nil }
        if let test {
            guard operation == .run, path == nil else { return nil }
            path = test
        }
        if let path, !StudioGuestCall.isPath(path) { return nil }
        if let content, content.utf8.count > StudioGuestCall.contentLimit { return nil }
        switch operation {
        case .write: guard path != nil, content != nil else { return nil }
        case .read: guard path != nil, content == nil else { return nil }
        case .run: guard let path, content == nil, StudioWorkScope.isTestPath(path) else { return nil }
        case .list, .export: guard path == nil, content == nil else { return nil }
        }
        return Parsed(operation: operation, assignment: assignment, path: path, content: content)
    }
}
