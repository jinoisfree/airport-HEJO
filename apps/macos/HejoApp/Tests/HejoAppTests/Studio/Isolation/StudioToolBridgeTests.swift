import Darwin
import Foundation
import StudioIPC
import Testing
@testable import StudioIsolation

struct Trusting: StudioPeerVerifier { func verify(_ fd: Int32) throws {} }
struct Rejecting: StudioPeerVerifier {
    struct Refused: Error {}
    func verify(_ fd: Int32) throws { throw Refused() }
}

struct FixedResolver: StudioCallerResolver {
    let answer: String?
    func assignment(for caller: StudioToolCaller) async -> String? { answer }
}

final class RecordingExecutor: StudioGuestExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [StudioGuestCall] = []
    var calls: [StudioGuestCall] { lock.withLock { recorded } }

    func perform(_ call: StudioGuestCall) async throws -> Data {
        lock.withLock { recorded.append(call) }
        return Data(#"{"ok":true,"sha256":"\#(String(repeating: "0", count: 64))"}"#.utf8)
    }
}

func object(_ data: Data?) -> [String: Any] {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
}

func rpc(_ id: Int, _ method: String, _ params: [String: Any]? = nil) -> Data {
    var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
    if let params { message["params"] = params }
    return try! JSONSerialization.data(withJSONObject: message)
}

func toolCall(_ arguments: [String: Any], toolUse: String? = "toolu_1", name: String = "guest") -> Data {
    var params: [String: Any] = ["name": name, "arguments": arguments]
    if let toolUse { params["_meta"] = ["claudecode/toolUseId": toolUse] }
    return rpc(7, "tools/call", params)
}

/// MCP 결과에서 도구 응답 객체와 isError를 꺼낸다.
func toolReply(_ line: Data?) -> (reply: [String: Any], isError: Bool?) {
    let result = object(line)["result"] as? [String: Any] ?? [:]
    let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
    return (object(Data(text.utf8)), result["isError"] as? Bool)
}

struct StudioToolBridgeTests {
    private func directory() throws -> URL {
        let base = try shortTemporaryDirectory()
        let sockets = base.appendingPathComponent("jobs", isDirectory: true)
        try StudioJobSocket.prepareDirectory(sockets)
        return sockets
    }

    private func server(_ job: String = "job-a", generation: String = "g1", in directory: URL,
                        peer: any StudioPeerVerifier = Trusting(), resolver: String? = "work",
                        executor: RecordingExecutor = RecordingExecutor(),
                        available: @escaping @Sendable () -> StudioToolRefusal? = { nil }) throws -> StudioJobServer {
        let server = try StudioJobServer(job: job, generation: generation, directory: directory, peer: peer,
                                         callerResolver: FixedResolver(answer: resolver), executor: executor,
                                         available: available)
        try server.start()
        return server
    }

    @Test func mcpFramingExposesExactlyOneGuestTool() async throws {
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: nil, peer: nil)
        let initialize = object(await bridge.respond(to: rpc(1, "initialize", ["protocolVersion": "2025-06-18"])))
        let result = initialize["result"] as? [String: Any]
        #expect(initialize["id"] as? Int == 1 && result?["protocolVersion"] as? String == "2025-06-18")
        #expect((result?["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect(await bridge.respond(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        let list = object(await bridge.respond(to: rpc(2, "tools/list")))
        let tools = (list["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        #expect(tools.compactMap { $0["name"] as? String } == ["guest"])
        let schema = tools.first?["inputSchema"] as? [String: Any]
        let properties = schema?["properties"] as? [String: Any]
        let ops = (properties?["op"] as? [String: Any])?["enum"] as? [String]
        #expect(ops == ["write", "read", "list", "run", "export", "propose_scope"])
        #expect(properties?.keys.sorted() == ["assignment", "content", "files", "op", "path", "reason", "test"])
        #expect((properties?["files"] as? [String: Any])?["type"] as? String == "array")
        #expect(schema?["additionalProperties"] as? Bool == false)
        let unknown = object(await bridge.respond(to: rpc(3, "resources/list")))
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
        let wrongTool = object(await bridge.respond(to: toolCall(["op": "list"], name: "shell")))
        #expect((wrongTool["error"] as? [String: Any])?["code"] as? Int == -32602)
        let garbage = object(await bridge.respond(to: Data("not json".utf8)))
        #expect((garbage["error"] as? [String: Any])?["code"] as? Int == -32700)
    }

    /// propose_scope는 소켓·호출자·실행 없이 안내 문장만 돌려준다. 형식이 틀리면 bad_request.
    @Test func proposeScopeAnswersLocallyAndExecutesNothing() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let proposal: [String: Any] = ["op": "propose_scope", "files": ["src/a.py", "tests/test_a.py"], "reason": "기능 추가"]
        // 소켓·서명 확인기·세션이 없어도 같은 답이다.
        for bridge in [StudioToolBridge(job: "job-a", session: nil, directory: nil, peer: nil),
                       StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Rejecting())] {
            let line = await bridge.respond(to: toolCall(proposal, toolUse: nil))
            let result = object(line)["result"] as? [String: Any]
            let text = (result?["content"] as? [[String: Any]])?.first?["text"] as? String
            #expect(text == StudioToolBridge.proposalRecorded && result?["isError"] as? Bool == false)
        }
        // 작업 소켓이 살아 있어도 접속하지 않는다.
        let executor = RecordingExecutor()
        let live = try server(in: sockets, executor: executor)
        defer { live.stop() }
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Trusting())
        #expect(toolReply(await bridge.respond(to: toolCall(proposal))).isError == false)
        for (index, bad) in [["op": "propose_scope", "files": "src/a.py", "reason": "x"],
                             ["op": "propose_scope", "files": [String](), "reason": "x"],
                             ["op": "propose_scope", "files": ["src/a.py"]],
                             ["op": "propose_scope", "files": [1], "reason": "x"],
                             ["op": "propose_scope", "files": ["src/a.py"], "reason": "x", "path": "src/a.py"]]
            .enumerated() {
            let reply = toolReply(await bridge.respond(to: toolCall(bad, toolUse: "toolu_p\(index)")))
            #expect(reply.isError == true && reply.reply["reason"] as? String == "bad_request")
        }
        #expect(executor.calls.isEmpty)
        // 소켓에 직접 넣어도 propose_scope는 게스트 명령이 아니다.
        let direct = try JSONSerialization.data(withJSONObject: [
            "job": "job-a", "generation": "g1", "session": "agent-1", "toolUse": "x9", "arguments": proposal])
        #expect(object(await live.answer(direct) {})["reason"] as? String == "bad_request")
        #expect(executor.calls.isEmpty)
    }

    @Test func toolCallFailsClosedWithoutSocketOrCaller() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Trusting())
        let absent = toolReply(await bridge.respond(to: toolCall(["op": "list"])))
        #expect(absent.isError == true && absent.reply["reason"] as? String == "socket_unavailable")
        let executor = RecordingExecutor()
        let live = try server(in: sockets, executor: executor)
        defer { live.stop() }
        let noSession = StudioToolBridge(job: "job-a", session: nil, directory: sockets, peer: Trusting())
        #expect(toolReply(await noSession.respond(to: toolCall(["op": "list"]))).reply["reason"] as? String
                == "caller_unverified")
        let noToolUse = toolReply(await bridge.respond(to: toolCall(["op": "list"], toolUse: nil)))
        #expect(noToolUse.reply["reason"] as? String == "caller_unverified")
        let unsigned = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: nil)
        #expect(toolReply(await unsigned.respond(to: toolCall(["op": "list"]))).reply["reason"] as? String
                == "socket_unavailable")
        let distrust = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Rejecting())
        #expect(toolReply(await distrust.respond(to: toolCall(["op": "list"]))).reply["reason"] as? String
                == "peer_rejected")
        #expect(executor.calls.isEmpty)
    }

    @Test func toolCallForwardsCallerAndResolvedAssignment() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let executor = RecordingExecutor()
        let live = try server(in: sockets, executor: executor)
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Trusting())
        let ok = toolReply(await bridge.respond(to: toolCall(["op": "write", "path": "src/a.py", "content": "x"])))
        #expect(ok.isError == false && ok.reply["ok"] as? Bool == true)
        // assignment를 생략하면 중계가 `work`로 채운다.
        #expect(executor.calls == [StudioGuestCall(operation: .write, assignment: "work", path: "src/a.py", content: "x")])
        let replay = toolReply(await bridge.respond(to: toolCall(["op": "write", "path": "src/a.py", "content": "y"])))
        #expect(replay.reply["reason"] as? String == "duplicate_call")
        let forged = toolReply(await bridge.respond(to: toolCall(["op": "list", "assignment": "a2"], toolUse: "toolu_2")))
        #expect(forged.reply["reason"] as? String == "forged_assignment")
        // run은 test(또는 path)로 배정된 test*.py 하나를 고른다.
        let ran = toolReply(await bridge.respond(to: toolCall(["op": "run", "test": "tests/test_a.py"], toolUse: "toolu_r")))
        #expect(ran.reply["ok"] as? Bool == true)
        #expect(executor.calls.last == StudioGuestCall(operation: .run, assignment: "work", path: "tests/test_a.py"))
        let deep = Array(repeating: "d", count: 8).joined(separator: "/")
        for (index, bad) in [["op": "shell"], ["op": "read", "path": "../x"], ["op": "read", "path": "/etc/hosts"],
                             ["op": "list", "path": "a"], ["op": "write", "path": "a"], ["op": "export", "cwd": "/"],
                             ["op": "read", "path": ".git/config"], ["op": "read", "path": deep + "/x"],
                             ["op": "read", "path": String(repeating: "s", count: 129)],
                             ["op": "run", "test": "src/a.py"], ["op": "run", "test": "t/test_a.py", "path": "t/test_a.py"],
                             ["op": "read", "test": "t/test_a.py"],
                             ["op": "write", "path": "a", "content": String(repeating: "x", count: 512 * 1024 + 1)]]
            .enumerated() {
            let reply = toolReply(await bridge.respond(to: toolCall(bad, toolUse: "toolu_bad\(index)")))
            #expect(reply.reply["reason"] as? String == "bad_request")
        }
        #expect(executor.calls.count == 2)
        // 작업 끝: 소켓이 사라지고 이후 호출은 실행 없이 실패한다.
        live.stop()
        #expect(!FileManager.default.fileExists(atPath: live.path))
        let after = toolReply(await bridge.respond(to: toolCall(["op": "list"], toolUse: "toolu_3")))
        #expect(after.reply["reason"] as? String == "socket_unavailable")
        #expect(executor.calls.count == 2)
    }

    @Test func jobSocketRefusesWrongJobStaleGenerationAndUnresolvedCaller() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let executor = RecordingExecutor()
        let unresolved = try server(in: sockets, resolver: nil, executor: executor)
        defer { unresolved.stop() }
        func request(_ job: String, _ generation: String, session: String = "agent-1", toolUse: String) -> Data {
            try! JSONSerialization.data(withJSONObject: ["job": job, "generation": generation, "session": session,
                                                         "toolUse": toolUse, "arguments": ["op": "list"]])
        }
        #expect(object(await unresolved.answer(request("job-b", "g1", toolUse: "t1")) {})["reason"] as? String == "wrong_job")
        #expect(object(await unresolved.answer(request("job-a", "g0", toolUse: "t2")) {})["reason"] as? String
                == "stale_generation")
        #expect(object(await unresolved.answer(request("job-a", "g1", session: "a b", toolUse: "t3")) {})["reason"]
                as? String == "caller_unverified")
        #expect(object(await unresolved.answer(request("job-a", "g1", toolUse: "t4")) {})["reason"] as? String
                == "caller_unverified")
        #expect(object(await unresolved.answer(request("job-a", "g1", toolUse: "t5")) { throw Rejecting.Refused() })["reason"]
                as? String == "peer_rejected")
        #expect(object(await unresolved.answer(Data(#"{"job":"job-a"}"#.utf8)) {})["reason"] as? String == "bad_request")
        let lost = try server("job-c", in: sockets, executor: executor, available: { .observerLost })
        defer { lost.stop() }
        #expect(object(await lost.answer(request("job-c", "g1", toolUse: "t6")) {})["reason"] as? String == "observer_lost")
        unresolved.stop()
        #expect(object(await unresolved.answer(request("job-a", "g1", toolUse: "t7")) {})["reason"] as? String == "job_closed")
        #expect(executor.calls.isEmpty)
    }

    @Test func peerPinIsEnforcedBeforeAnyReply() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let executor = RecordingExecutor()
        let guarded = try server(in: sockets, peer: Rejecting(), executor: executor)
        defer { guarded.stop() }
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Trusting())
        let reply = toolReply(await bridge.respond(to: toolCall(["op": "list"])))
        #expect(reply.isError == true && reply.reply["reason"] as? String == "socket_unavailable")
        #expect(executor.calls.isEmpty)
    }

    @Test func twoJobsWithTheSameSignatureCannotReachEachOther() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let first = RecordingExecutor(), second = RecordingExecutor()
        let a = try server("job-a", in: sockets, executor: first)
        let b = try server("job-b", in: sockets, executor: second)
        defer { a.stop(); b.stop() }
        #expect(a.path != b.path)
        // job-a의 요청을 job-b의 소켓에 직접 넣어도 job-b는 거절한다.
        let fd = try StudioJobSocket.connect(job: "job-b", in: sockets)
        defer { close(fd) }
        let hello = object(try await StudioJobSocket.receive(fd: fd, until: .now + .seconds(5)))
        #expect(hello["job"] as? String == "job-b" && hello["generation"] as? String == "g1")
        let forged = try JSONSerialization.data(withJSONObject: [
            "job": "job-a", "generation": "g1", "session": "agent-1", "toolUse": "x1", "arguments": ["op": "export"]])
        try await StudioJobSocket.send(forged, fd: fd, until: .now + .seconds(5))
        let refused = object(try await StudioJobSocket.receive(fd: fd, until: .now + .seconds(5)))
        #expect(refused["reason"] as? String == "wrong_job")
        // 각 중계는 자기 작업 소켓에만 닿는다.
        let bridgeA = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: Trusting())
        #expect(toolReply(await bridgeA.respond(to: toolCall(["op": "export"]))).reply["ok"] as? Bool == true)
        #expect(first.calls.map(\.assignment) == ["work"] && second.calls.isEmpty)
        // 같은 작업의 두 번째 소유자는 소켓을 가로챌 수 없다.
        #expect(throws: StudioJobSocket.Failure.busy) {
            _ = try StudioJobServer(job: "job-a", generation: "g2", directory: sockets, peer: Trusting(),
                                    callerResolver: FixedResolver(answer: "a1"), executor: first).start()
        }
    }

    @Test func socketDirectoryMustBePrivate() throws {
        let base = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        chmod(base.path, 0o755)
        #expect(throws: StudioJobSocket.Failure.unavailable) { try StudioJobSocket.checkDirectory(base) }
        #expect(throws: StudioJobSocket.Failure.unavailable) { _ = try StudioJobSocket.bind(job: "job-a", in: base) }
        #expect(throws: StudioJobSocket.Failure.invalidIdentifier) {
            _ = try StudioJobSocket.path(job: "../x", in: base)
        }
        #expect(StudioJobSocket.isIdentifier(String(repeating: "a", count: 64)))
        #expect(!StudioJobSocket.isIdentifier(String(repeating: "a", count: 65)))
        let path = try StudioJobSocket.path(job: String(repeating: "z", count: 64), in: try StudioJobSocket.defaultDirectory())
        #expect(path.utf8.count < 104)
    }

    /// 실제 서명 확인: 같은 실행 파일(이 시험 프로세스)은 통과하고, 다른 서명의 프로세스(python3)는 인사도 받지 못한다.
    @Test func realSignaturePeerAcceptsSameCodeOnly() async throws {
        let sockets = try directory()
        defer { try? FileManager.default.removeItem(at: sockets.deletingLastPathComponent()) }
        let peer = try StudioSignaturePeer()
        let executor = RecordingExecutor()
        let live = try server(in: sockets, peer: peer, executor: executor)
        defer { live.stop() }
        let bridge = StudioToolBridge(job: "job-a", session: "agent-1", directory: sockets, peer: peer)
        #expect(toolReply(await bridge.respond(to: toolCall(["op": "list"]))).reply["ok"] as? Bool == true)
        let python = Process()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        python.environment = [:]
        python.arguments = ["-IB", "-c", """
        import socket, sys
        s = socket.socket(socket.AF_UNIX); s.settimeout(5); s.connect(sys.argv[1])
        data = s.recv(64)
        sys.exit(0 if data == b"" else 3)
        """, live.path]
        try python.run()
        python.waitUntilExit()
        #expect(python.terminationStatus == 0)
        #expect(executor.calls.count == 1)
    }
}
