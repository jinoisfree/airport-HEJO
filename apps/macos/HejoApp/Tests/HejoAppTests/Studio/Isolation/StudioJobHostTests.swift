import CryptoKit
import Darwin
import Foundation
import StudioIPC
import Testing
@testable import StudioIsolation

/// 실제 VM 없이 게스트 실행기와 관측기를 흉내 낸다. 제어는 한 줄 JSON, 관측은 50ms마다 한 줄과 ack 수신.
final class FakeGuest: @unchecked Sendable {
    let controlHost: Int32, observerHost: Int32
    private let controlGuest: Int32, observerGuest: Int32
    private let lock = NSLock()
    private var commandLog: [String] = []
    private var lastAck: ContinuousClock.Instant?
    private var emitting = true
    private var violation = false
    private var stopped = false
    private var assignments: [String: String] = [:]
    private var files: [String: String] = [:]

    init() {
        var control: [Int32] = [-1, -1], observer: [Int32] = [-1, -1]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &control)
        socketpair(AF_UNIX, SOCK_STREAM, 0, &observer)
        var one: Int32 = 1
        for fd in control + observer { setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) }
        controlHost = control[0]; controlGuest = control[1]
        observerHost = observer[0]; observerGuest = observer[1]
    }

    var commands: [String] { lock.withLock { commandLog } }
    func pauseObserver() { lock.withLock { emitting = false } }
    func injectViolation() { lock.withLock { violation = true } }

    func start() {
        Thread.detachNewThread { [self] in controlLoop() }
        Thread.detachNewThread { [self] in observerLoop() }
        Thread.detachNewThread { [self] in ackLoop() }
    }

    func stop() {
        let first = lock.withLock { () -> Bool in defer { stopped = true }; return !stopped }
        guard first else { return }
        shutdown(controlGuest, SHUT_RDWR)
        shutdown(observerGuest, SHUT_RDWR)
    }

    private func send(_ fd: Int32, _ object: [String: Any]) {
        var line = try! JSONSerialization.data(withJSONObject: object)
        line.append(10)
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    private func lines(_ fd: Int32, _ handle: (Data) -> Bool) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return }
            buffer.append(contentsOf: chunk[0..<n])
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                if !handle(line) { return }
            }
        }
    }

    private func controlLoop() {
        send(controlGuest, ["event": "ready", "uid": 100])
        lines(controlGuest) { line in
            guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = request["id"] as? String, let command = request["cmd"] as? String else { return false }
            let reply = lock.withLock { () -> [String: Any] in
                commandLog.append(command)
                let alive = lastAck.map { ContinuousClock.now - $0 < .milliseconds(1500) } ?? false
                let assignment = request["assignment"] as? String
                switch command {
                case "configure":
                    guard assignments.isEmpty, let given = request["assignments"] as? [String: String]
                    else { return ["ok": false, "reason": "already_configured"] }
                    assignments = given
                    return ["ok": true, "assignments": given]
                case "shutdown": return ["ok": true]
                case "status": return ["ok": true]
                default:
                    guard let assignment, let bound = assignments[assignment]
                    else { return ["ok": false, "reason": "unknown_assignment"] }
                    if let path = request["path"] as? String, path != bound {
                        return ["ok": false, "reason": "path_not_assigned"]
                    }
                    if ["write", "export", "run"].contains(command) && !alive {
                        return ["ok": false, "reason": "observer_lost"]
                    }
                    let content = files[bound] ?? ""
                    let digest = SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
                    switch command {
                    case "write":
                        let text = request["content"] as? String ?? ""
                        files[bound] = text
                        return ["ok": true, "cgroup": true,
                                "sha256": SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()]
                    case "read": return ["ok": true, "content": content]
                    case "list": return ["ok": true, "files": [bound]]
                    case "run": return ["ok": true, "exit_code": 0, "output": "1 passed"]
                    case "export": return ["ok": true, "sha256": digest, "content": content]
                    default: return ["ok": false, "reason": "bad_request"]
                    }
                }
            }
            var answer = reply
            answer["id"] = id
            send(controlGuest, answer)
            return command != "shutdown"
        }
    }

    private func observerLoop() {
        var seq = 0
        while !lock.withLock({ stopped }) {
            let (emit, bad) = lock.withLock { (emitting, violation) }
            if emit {
                send(observerGuest, ["seq": seq, "t": Double(seq) / 10, "files": [String: String](), "agent_procs": [String](),
                                     "ifaces": bad ? ["lo", "eth0"] : ["lo"], "root_ro": true, "dev_sessions": 0])
                seq += 1
            }
            usleep(50_000)
        }
    }

    private func ackLoop() {
        lines(observerGuest) { line in
            if String(decoding: line, as: UTF8.self).hasPrefix("ack ") { lock.withLock { lastAck = .now } }
            return true
        }
    }
}

@MainActor final class FakeBackend: StudioGuestBackend {
    let guest = FakeGuest()
    var shutdowns = 0
    func launch(stopped: @escaping @Sendable (String) -> Void) async throws -> (control: Int32, observer: Int32) {
        guest.start()
        return (guest.controlHost, guest.observerHost)
    }
    func shutdown() async {
        shutdowns += 1
        guest.stop()
    }
}

/// 시험에서 앱 역할: 헬퍼 통로의 앱 쪽 끝.
final class AppEnd: @unchecked Sendable {
    let fd: Int32
    private var reader = StudioJobChannel.Reader()
    private var queued: [StudioJobMessage] = []
    private(set) var observed = 0

    init(_ fd: Int32) {
        self.fd = fd
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    }

    func send(_ message: StudioJobMessage) throws {
        let frame = try StudioJobChannel.frame(message)
        _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// observed는 세기만 하고 건너뛴다.
    func next(timeout: Duration = .seconds(10)) async throws -> StudioJobMessage {
        let deadline = ContinuousClock.now + timeout
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            while !queued.isEmpty {
                let message = queued.removeFirst()
                if message.kind == .observed { observed += 1; continue }
                return message
            }
            guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { queued += try reader.append(Data(chunk[0..<n])) }
            else if n == 0 { throw IsolationError.protocolViolation }
            else { try await Task.sleep(for: .milliseconds(5)) }
        }
    }
}

@MainActor struct StudioJobHostTests {
    private let assignments = ["a1": "src/parent.py", "a2": "src/child.py"]

    private func launch(stale: Duration = .milliseconds(1500))
        throws -> (Task<String, Never>, AppEnd, FakeBackend, URL, Int32) {
        let base = try shortTemporaryDirectory()
        let sockets = base.appendingPathComponent("jobs", isDirectory: true)
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        var one: Int32 = 1
        setsockopt(pair[1], SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        let backend = FakeBackend()
        let helperEnd = pair[1]
        let host = Task { @MainActor in
            await StudioJobHost.run(input: helperEnd, output: helperEnd, backend: backend, socketDirectory: sockets,
                                    peer: Trusting(), observerStale: stale)
        }
        return (host, AppEnd(pair[0]), backend, sockets, helperEnd)
    }

    @Test func jobVMLifecycleResolvesCallerBeforeExecuting() async throws {
        let (host, app, backend, sockets, _) = try launch()
        defer { close(app.fd); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        try app.send(.start(job: "job-1", generation: "g1", assignments: assignments))
        #expect(try await app.next().kind == .ready)
        let path = try StudioJobSocket.path(job: "job-1", in: sockets)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(backend.guest.commands == ["configure"])

        let bridge = StudioToolBridge(job: "job-1", session: "agent-parent", directory: sockets, peer: Trusting())
        func call(_ arguments: [String: Any], _ toolUse: String, answer: String?) async throws -> [String: Any] {
            let pending = Task { await bridge.respond(to: toolCall(arguments, toolUse: toolUse)) }
            let resolve = try await app.next()
            #expect(resolve.kind == .resolve)
            #expect(resolve.caller == StudioToolCaller(job: "job-1", generation: "g1", session: "agent-parent",
                                                       toolUse: toolUse))
            try app.send(.resolved(seq: resolve.seq ?? -1, assignment: answer))
            return toolReply(await pending.value).reply
        }
        let written = try await call(["op": "write", "path": "src/child.py", "content": "print(1)\n"], "tu-1", answer: "a2")
        #expect(written["ok"] as? Bool == true && written["cgroup"] == nil)
        let unresolved = try await call(["op": "read", "path": "src/child.py"], "tu-2", answer: nil)
        #expect(unresolved["reason"] as? String == "caller_unverified")
        let forged = try await call(["op": "write", "assignment": "a1", "path": "src/parent.py", "content": "x"],
                                    "tu-3", answer: "a2")
        #expect(forged["reason"] as? String == "forged_assignment")
        let outside = try await call(["op": "write", "path": "src/parent.py", "content": "x"], "tu-4", answer: "a2")
        #expect(outside["reason"] as? String == "path_not_assigned")
        let ran = try await call(["op": "run", "path": "src/child.py"], "tu-5", answer: "a2")
        #expect(ran["exit_code"] as? Int == 0)
        // 반출 내용은 모델에 돌려주지 않고 앱에만 보낸다.
        let exported = try await call(["op": "export"], "tu-6", answer: "a2")
        #expect(exported["ok"] as? Bool == true && exported["content"] == nil)
        let event = try await app.next()
        #expect(event.kind == .exported && event.assignment == "a2" && event.content == "print(1)\n")
        #expect(backend.guest.commands == ["configure", "write", "write", "run", "export"])
        #expect(app.observed > 0)

        try app.send(StudioJobMessage(kind: .stop))
        let ended = try await app.next()
        #expect(ended.kind == .ended && ended.reason == "stopped")
        #expect(await host.value == "stopped")
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(backend.shutdowns == 1 && backend.guest.commands.last == "shutdown")
        let after = toolReply(await bridge.respond(to: toolCall(["op": "list"], toolUse: "tu-7")))
        #expect(after.reply["reason"] as? String == "socket_unavailable")
    }

    @Test func observerSilenceRefusesBeforeReachingGuest() async throws {
        let (host, app, backend, sockets, _) = try launch(stale: .milliseconds(300))
        defer { close(app.fd); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        try app.send(.start(job: "job-2", generation: "g1", assignments: assignments))
        #expect(try await app.next().kind == .ready)
        backend.guest.pauseObserver()
        try await Task.sleep(for: .milliseconds(500))
        let bridge = StudioToolBridge(job: "job-2", session: "agent-parent", directory: sockets, peer: Trusting())
        let pending = Task { await bridge.respond(to: toolCall(["op": "write", "path": "src/parent.py", "content": "x"])) }
        let resolve = try await app.next()
        try app.send(.resolved(seq: resolve.seq ?? -1, assignment: "a1"))
        #expect(toolReply(await pending.value).reply["reason"] as? String == "observer_lost")
        #expect(backend.guest.commands == ["configure"])
        try app.send(StudioJobMessage(kind: .stop))
        _ = await host.value
    }

    @Test(arguments: ["violation", "app_gone"])
    func jobEndsAndCleansUp(_ trigger: String) async throws {
        let (host, app, backend, sockets, _) = try launch()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        try app.send(.start(job: "job-3", generation: "g1", assignments: assignments))
        #expect(try await app.next().kind == .ready)
        let path = try StudioJobSocket.path(job: "job-3", in: sockets)
        if trigger == "violation" {
            backend.guest.injectViolation()
            let ended = try await app.next()
            #expect(ended.kind == .ended && ended.reason == "observer_violation")
            close(app.fd)
        } else {
            close(app.fd)
        }
        let reason = await host.value
        #expect(reason == (trigger == "violation" ? "observer_violation" : "app_gone"))
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(backend.shutdowns == 1)
    }

    @Test func invalidStartNeverLaunchesGuest() async throws {
        for start in [StudioJobMessage.start(job: "job-4", generation: "g1", assignments: ["a1": "src/a", "a2": "src/a/b"]),
                      StudioJobMessage(kind: .stop)] {
            let (host, app, backend, sockets, _) = try launch()
            if start.kind == .start {
                // 겹치는 배정은 프레임으로도 만들 수 없다. 앱이 닫히면 게스트를 띄우지 않고 끝난다.
                #expect(throws: StudioJobChannel.Failure.self) { try app.send(start) }
                shutdown(app.fd, SHUT_RDWR)
            } else {
                try app.send(start)
            }
            let reason = await host.value
            #expect(reason == "bad_start" && backend.shutdowns == 0)
            close(app.fd)  // 헬퍼 쪽 끝은 읽기 스레드가 끝날 때까지 닫지 않는다.
            try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent())
        }
    }
}
