import CryptoKit
import Darwin
import Foundation
import StudioIPC
import Testing
@testable import StudioIsolation

func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

func seedFile(_ path: String, _ content: String) -> StudioSeedFile {
    StudioSeedFile(path: path, sha256: digest(content), content: content)
}

/// 실제 VM 없이 게스트 실행기와 관측기를 흉내 낸다. 제어는 한 줄 JSON, 관측은 50ms마다 한 줄과 ack 수신.
/// 요청 모양(키 집합·실행기 버전·step)과 응답 모양은 guest/executor.py를 따른다. 입력 해시의 정확한 대조는
/// 실제 실행기를 쓰는 StudioExecutorWireTests가 맡는다.
final class FakeGuest: @unchecked Sendable {
    static let fields: [String: Set<String>] = [
        "configure": ["assignments"], "write": ["assignment", "step", "path", "content"],
        "read": ["assignment", "step", "path"], "list": ["assignment", "step"], "run": ["assignment", "step", "test"],
        "export": ["assignment", "step"], "revoke": ["assignment", "step"], "status": [], "shutdown": [],
    ]
    let controlHost: Int32, observerHost: Int32
    private let controlGuest: Int32, observerGuest: Int32
    private let lock = NSLock()
    private var commandLog: [String] = []
    private var requestLog: [[String: Any]] = []
    private var lastAck: ContinuousClock.Instant?
    private var emitting = true
    private var violation = false
    private var stopped = false
    private var assignments: [String: (step: String, files: [String])] = [:]
    private var files: [String: String] = [:]
    private var exported = false
    /// 이 경로의 write 응답 해시를 틀리게 돌려준다(seed 대조 실패 시험).
    var corruptWrite: String?
    /// export 응답에 범위 밖 경로를 더한다.
    var exportExtra = false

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
    var requests: [[String: Any]] { lock.withLock { requestLog } }
    func content(_ path: String) -> String? { lock.withLock { files[path] } }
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
        send(controlGuest, ["event": "ready", "executor": "2.0.0", "identity": ["uid": 100]])
        lines(controlGuest) { line in
            guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = request["id"] as? String, let command = request["cmd"] as? String else { return false }
            var reply = lock.withLock { () -> [String: Any] in
                commandLog.append(command)
                requestLog.append(request)
                return handle(request, command)
            }
            reply["id"] = id
            if reply["ok"] as? Bool == true {
                reply["cmd"] = command
                reply["executor"] = "2.0.0"
                reply["input"] = request["input"]
            }
            send(controlGuest, reply)
            return command != "shutdown"
        }
    }

    /// 실행기 판정 순서를 줄인 것: 형식 → 배정 → 단계 → 반출 완료 → 경로 → 관측.
    private func handle(_ request: [String: Any], _ command: String) -> [String: Any] {
        let bad: [String: Any] = ["ok": false, "reason": "bad_request"]
        guard let expected = Self.fields[command],
              Set(request.keys) == expected.union(["id", "cmd", "executor", "input"]),
              request["executor"] as? String == "2.0.0", (request["input"] as? String)?.utf8.count == 64 else { return bad }
        let alive = lastAck.map { ContinuousClock.now - $0 < .milliseconds(1500) } ?? false
        switch command {
        case "configure":
            guard assignments.isEmpty, let given = request["assignments"] as? [String: [String: Any]],
                  given.values.allSatisfy({ Set($0.keys) == ["step", "files"] }) else { return bad }
            guard alive else { return ["ok": false, "reason": "observer_lost"] }
            var echo: [String: Any] = [:]
            for (ident, entry) in given {
                guard let step = entry["step"] as? String, let paths = entry["files"] as? [String],
                      (1...64).contains(paths.count) else { return bad }
                assignments[ident] = (step, paths)
                paths.forEach { files[$0] = "" }
                echo[ident] = ["step": step, "files": Dictionary(uniqueKeysWithValues: paths.map { ($0, digest("")) })]
            }
            return ["ok": true, "assignments": echo]
        case "shutdown": return ["ok": true, "shutdown": true]
        case "status": return ["ok": true]
        default:
            guard let ident = request["assignment"] as? String, let bound = assignments[ident]
            else { return ["ok": false, "reason": "unknown_assignment"] }
            guard request["step"] as? String == bound.step else { return bad }
            guard !exported else { return ["ok": false, "reason": "revoked"] }
            let path = (request["path"] ?? request["test"]) as? String
            if let path, !bound.files.contains(path) { return ["ok": false, "reason": "path_not_assigned"] }
            if ["write", "read", "export", "run"].contains(command) && !alive {
                return ["ok": false, "reason": "observer_lost"]
            }
            switch command {
            case "write":
                let text = request["content"] as? String ?? ""
                files[path!] = text
                return ["ok": true, "path": path!, "size": text.utf8.count,
                        "sha256": path == corruptWrite ? digest("tampered") : digest(text)]
            case "read": return ["ok": true, "path": path!, "content": files[path!] ?? "", "sha256": digest(files[path!] ?? "")]
            case "list":
                return ["ok": true, "files": Dictionary(uniqueKeysWithValues: bound.files.map { ($0, digest(files[$0] ?? "")) })]
            case "run":
                return ["ok": true, "test": path!, "exit_code": 0, "output": "1 passed", "pid": 7, "argv": ["python3"],
                        "inputs": [String: String](), "outputs": [String: String]()]
            case "export":
                exported = true
                var map: [String: Any] = Dictionary(uniqueKeysWithValues: bound.files.map {
                    ($0, ["sha256": digest(files[$0] ?? ""), "content": files[$0] ?? ""])
                })
                if exportExtra { map["outside.py"] = ["sha256": digest(""), "content": ""] }
                return ["ok": true, "files": map]
            default: return bad
            }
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
/// 실제 앱(StudioJobRegistry.pumpUntilEnd)처럼 전용 스레드가 통로를 계속 비운다. 시험 본문이 다른 일을 기다리는 동안
/// 관측 프레임(50ms마다)이 소켓 버퍼에 쌓이면 헬퍼의 관측 스레드가 쓰기에서 막혀 ack가 끊기고(observer_lost),
/// 헬퍼 메인 액터도 같은 쓰기 잠금에서 멈춘다. 그래서 읽기를 시험 본문의 진행에 묶지 않는다.
final class AppEnd: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var queued: [StudioJobMessage] = []
    private var finished = false
    private var closing = false
    private var exited = false
    private var observedCount = 0

    init(_ fd: Int32) {
        self.fd = fd
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        Thread.detachNewThread { [self] in drain() }
    }

    var observed: Int { lock.withLock { observedCount } }

    func send(_ message: StudioJobMessage) throws {
        let frame = try StudioJobChannel.frame(message)
        _ = frame.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// 앱이 사라진 것처럼 통로를 끊는다. 헬퍼는 바로 EOF를 본다. 기술자는 읽기 스레드와 이 호출 중 나중 쪽이 닫는다.
    func close() {
        lock.withLock {
            guard !closing else { return }
            closing = true
            if exited { _ = Darwin.close(fd) } else { shutdown(fd, SHUT_RDWR) }
        }
    }

    private func drain() {
        var reader = StudioJobChannel.Reader()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0, let messages = try? reader.append(Data(chunk[0..<n])) else { break }
            lock.withLock {
                for message in messages {
                    if message.kind == .observed { observedCount += 1 } else { queued.append(message) }
                }
            }
        }
        lock.withLock {
            finished = true
            exited = true
            if closing { _ = Darwin.close(fd) }
        }
    }

    /// observed 외의 다음 메시지. 이미 받은 메시지는 제한 시간과 상관없이 먼저 돌려준다.
    /// 제한 시간은 헬퍼가 멈췄을 때 시험이 끝나지 않는 것만 막는다. 전체 병렬 실행에서는 다른 묶음의 동기 렌더링이
    /// 메인 액터(헬퍼 수명 루프가 도는 곳)를 수 초씩 잡으므로 시간 자체를 검증하지 않는다.
    func next(timeout: Duration = .seconds(90)) async throws -> StudioJobMessage {
        let deadline = ContinuousClock.now + timeout
        while true {
            let (message, ended) = lock.withLock { () -> (StudioJobMessage?, Bool) in
                queued.isEmpty ? (nil, finished) : (queued.removeFirst(), false)
            }
            if let message { return message }
            if ended { throw IsolationError.protocolViolation }
            guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor struct StudioJobHostTests {
    private let files = ["src/child.py", "src/test_child.py", "src/new.py"]
    private var seed: [StudioSeedFile] {
        [seedFile("src/child.py", "print(0)\n"), seedFile("src/test_child.py", "import unittest\n"),
         seedFile("src/new.py", "")]
    }

    private func start(_ job: String) -> StudioJobMessage {
        .start(job: job, generation: "g1", files: files, seed: seed)
    }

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

    private static let seedCommands = ["configure", "write", "write", "write", "list"]

    private func launchReady(_ job: String, stale: Duration = .milliseconds(1500), exportExtra: Bool = false)
        async throws -> (Task<String, Never>, AppEnd, FakeBackend, URL) {
        let (host, app, backend, sockets, _) = try launch(stale: stale)
        do {
            backend.guest.exportExtra = exportExtra
            try app.send(start(job))
            let message = try await app.next()
            let kind = message.kind
            let reason = message.reason ?? "none"
            try #require(kind == .ready, "kind=\(kind.rawValue) reason=\(reason)")
            return (host, app, backend, sockets)
        } catch {
            app.close()
            _ = await host.value
            try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent())
            throw error
        }
    }

    @Test func jobVMLifecycleSeedsThenResolvesCallerBeforeExecuting() async throws {
        let (host, app, backend, sockets) = try await launchReady("job-1")
        defer { app.close(); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let path = try StudioJobSocket.path(job: "job-1", in: sockets)
        #expect(FileManager.default.fileExists(atPath: path))
        // ready 전에 configure → 범위 파일마다 write → list 대조가 끝났다.
        try #require(backend.guest.commands == Self.seedCommands)
        let requests = backend.guest.requests
        let first = try #require(requests.first)
        let configure = first["assignments"] as? [String: [String: Any]]
        #expect(configure?.keys.sorted() == ["work"])
        #expect(configure?["work"]?["step"] as? String == "implement" && configure?["work"]?["files"] as? [String] == files)
        for request in requests.dropFirst() {
            #expect(request["assignment"] as? String == "work" && request["step"] as? String == "implement")
        }
        #expect(backend.guest.content("src/child.py") == "print(0)\n" && backend.guest.content("src/new.py") == "")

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
        let written = try await call(["op": "write", "path": "src/child.py", "content": "print(1)\n"], "tu-1", answer: "work")
        #expect(written["ok"] as? Bool == true && written["sha256"] as? String == digest("print(1)\n"))
        #expect(written["size"] as? Int == 9 && written["cmd"] == nil && written["input"] == nil)
        let unresolved = try await call(["op": "read", "path": "src/child.py"], "tu-2", answer: nil)
        #expect(unresolved["reason"] as? String == "caller_unverified")
        let forged = try await call(["op": "write", "assignment": "a1", "path": "src/child.py", "content": "x"],
                                    "tu-3", answer: "work")
        #expect(forged["reason"] as? String == "forged_assignment")
        let outside = try await call(["op": "write", "path": "src/parent.py", "content": "x"], "tu-4", answer: "work")
        #expect(outside["reason"] as? String == "path_not_assigned")
        let ran = try await call(["op": "run", "test": "src/test_child.py"], "tu-5", answer: "work")
        #expect(ran["exit_code"] as? Int == 0 && ran["test"] as? String == "src/test_child.py")
        #expect(ran["argv"] == nil && ran["pid"] == nil && ran["inputs"] == nil)
        // 반출 내용은 모델에 돌려주지 않고 앱에만 보낸다. 모델은 경로별 해시만 받는다.
        let exported = try await call(["op": "export"], "tu-6", answer: "work")
        #expect(exported["ok"] as? Bool == true && exported["content"] == nil)
        #expect(exported["files"] as? [String: String] == [
            "src/child.py": digest("print(1)\n"), "src/new.py": digest(""), "src/test_child.py": digest("import unittest\n")])
        let event = try await app.next()
        #expect(event.kind == .exported)
        #expect(event.outputs == [seedFile("src/child.py", "print(1)\n"), seedFile("src/new.py", ""),
                                  seedFile("src/test_child.py", "import unittest\n")])
        #expect(backend.guest.commands == Self.seedCommands + ["write", "write", "run", "export"])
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

    /// 실행기가 돌려준 write 해시가 seed와 다르면 작업 소켓을 열지 않고 끝낸다.
    @Test func seedMismatchNeverOpensJobSocket() async throws {
        let (host, app, backend, sockets, _) = try launch()
        defer { app.close(); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        backend.guest.corruptWrite = "src/test_child.py"
        try app.send(start("job-5"))
        let ended = try await app.next()
        #expect(ended.kind == .ended && ended.reason == "seed_failed")
        #expect(await host.value == "seed_failed")
        #expect(!FileManager.default.fileExists(atPath: try StudioJobSocket.path(job: "job-5", in: sockets)))
        #expect(!FileManager.default.fileExists(atPath: sockets.path))
        #expect(backend.guest.commands == ["configure", "write", "write", "shutdown"])
        #expect(backend.shutdowns == 1)
    }

    /// 반출에 범위 밖 경로가 섞이면 앱에 보내지 않고 모델에는 guest_unavailable만 간다.
    @Test func exportOutsideScopeIsDropped() async throws {
        let (host, app, _, sockets) = try await launchReady("job-6", exportExtra: true)
        defer { app.close(); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let bridge = StudioToolBridge(job: "job-6", session: "agent-parent", directory: sockets, peer: Trusting())
        let pending = Task { await bridge.respond(to: toolCall(["op": "export"])) }
        let resolve = try await app.next()
        try app.send(.resolved(seq: resolve.seq ?? -1, assignment: "work"))
        #expect(toolReply(await pending.value).reply["reason"] as? String == "guest_unavailable")
        try app.send(StudioJobMessage(kind: .stop))
        let ended = try await app.next()
        #expect(ended.kind == .ended)
        _ = await host.value
    }

    @Test func observerSilenceRefusesBeforeReachingGuest() async throws {
        let (host, app, backend, sockets) = try await launchReady("job-2", stale: .milliseconds(300))
        defer { app.close(); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        backend.guest.pauseObserver()
        try await Task.sleep(for: .milliseconds(500))
        let bridge = StudioToolBridge(job: "job-2", session: "agent-parent", directory: sockets, peer: Trusting())
        let pending = Task { await bridge.respond(to: toolCall(["op": "write", "path": "src/child.py", "content": "x"])) }
        let resolve = try await app.next()
        try app.send(.resolved(seq: resolve.seq ?? -1, assignment: "work"))
        #expect(toolReply(await pending.value).reply["reason"] as? String == "observer_lost")
        #expect(backend.guest.commands == Self.seedCommands)
        try app.send(StudioJobMessage(kind: .stop))
        _ = await host.value
    }

    @Test(arguments: ["violation", "app_gone"])
    func jobEndsAndCleansUp(_ trigger: String) async throws {
        let (host, app, backend, sockets) = try await launchReady("job-3")
        defer { app.close(); try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let path = try StudioJobSocket.path(job: "job-3", in: sockets)
        if trigger == "violation" {
            backend.guest.injectViolation()
            let ended = try await app.next()
            #expect(ended.kind == .ended && ended.reason == "observer_violation")
        }
        app.close()
        let reason = await host.value
        #expect(reason == (trigger == "violation" ? "observer_violation" : "app_gone"))
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(backend.shutdowns == 1)
    }

    @Test func invalidStartNeverLaunchesGuest() async throws {
        for start in [StudioJobMessage.start(job: "job-4", generation: "g1", files: ["src/a", "src/a/b"],
                                             seed: [seedFile("src/a", ""), seedFile("src/a/b", "")]),
                      StudioJobMessage(kind: .stop)] {
            let (host, app, backend, sockets, _) = try launch()
            if start.kind == .start {
                // 겹치는 배정은 프레임으로도 만들 수 없다. 앱이 닫히면 게스트를 띄우지 않고 끝난다.
                #expect(throws: StudioJobChannel.Failure.self) { try app.send(start) }
                app.close()
            } else {
                try app.send(start)
            }
            let reason = await host.value
            #expect(reason == "bad_start" && backend.shutdowns == 0)
            app.close()  // 헬퍼 쪽 끝은 읽기 스레드가 끝날 때까지 닫지 않는다.
            try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent())
        }
    }
}
