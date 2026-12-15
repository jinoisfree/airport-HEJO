import Darwin
import Foundation

/// `HejoStudioHelper tool-bridge <job-id>`: Paseo 세션이 띄우는 MCP 표준 입출력 서버.
/// 도구 `guest` 하나만 노출한다(Paseo 도구 정책이 미리 허용하는 이름은 `mcp__guest__guest` 하나다).
/// - `op: propose_scope`(files, reason): 범위 제안. 작업 소켓에 접속하지 않고 아무것도 실행하지 않으며 안내 문장만 돌려준다.
///   서버가 세션 기록에서 이 호출의 인자를 읽어 범위 제안으로 쓴다.
/// - 그 밖의 op: 그 작업의 소켓으로 넘긴다. assignment가 없으면 `work`로 채운다. 판정하지 않으며,
///   작업 소켓 말고는 호스트 파일을 읽거나 쓰지 않는다. 토큰은 환경 변수나 인자로 받지 않는다.
package struct StudioToolBridge: Sendable {
    package static let toolName = "guest"
    package static let sessionVariable = "PASEO_AGENT_ID"
    package static let toolUseKey = "claudecode/toolUseId"
    package static let proposeOperation = "propose_scope"
    package static let proposalRecorded = "범위 제안을 기록했습니다. 사용자 승인(또는 자동 허용) 뒤 개발 도구가 열립니다."
    /// 제안 형식은 느슨하게만 본다(정규화·허용 경로·64개 상한은 서버가 확정 때 검사한다).
    static let proposalFileLimit = 256
    static let proposalTextLimit = 4096

    private let job: String
    private let session: String?
    private let directory: URL?
    private let peer: (any StudioPeerVerifier)?
    private let timeout: Duration

    /// directory 또는 peer가 없으면(기본 위치를 못 찾았거나 자기 서명을 확인하지 못함) 모든 도구 호출이 실패한다.
    package init(job: String, session: String?, directory: URL?, peer: (any StudioPeerVerifier)?,
                 timeout: Duration = .seconds(300)) {
        self.job = job
        self.session = session
        self.directory = directory
        self.peer = peer
        self.timeout = timeout
    }

    static var operations: [String] { StudioGuestCall.Operation.allCases.map(\.rawValue) + [proposeOperation] }

    static var tool: [String: Any] { [
        "name": toolName,
        "description": """
        Work on this job's files inside its isolated guest VM. First call op "propose_scope" with "files" \
        (repository-relative paths to create or change, at most 64) and "reason"; development opens after the user \
        approves (or auto-approval). Then: "read"/"write" (path, content) on scoped files, "list", "run" (test: a \
        scoped test*.py file), and "export" once when done to hand the files back.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "op": ["type": "string", "enum": operations],
                "assignment": ["type": "string"],
                "path": ["type": "string"],
                "content": ["type": "string"],
                "test": ["type": "string"],
                "files": ["type": "array", "items": ["type": "string"], "maxItems": StudioWorkScope.maxFiles]
                    as [String: Any],
                "reason": ["type": "string"],
            ] as [String: Any],
            "required": ["op"],
            "additionalProperties": false,
        ] as [String: Any],
    ] }

    /// 범위 제안: 소켓·실행 없이 형식만 느슨하게 보고 안내 문장을 돌려준다. 형식이 틀리면 bad_request.
    static func propose(_ arguments: [String: Any]) -> (text: String, ok: Bool) {
        let refused = (String(decoding: StudioToolRefusal.badRequest.reply, as: UTF8.self), false)
        guard Set(arguments.keys).isSubset(of: ["op", "files", "reason"]),
              let files = arguments["files"] as? [Any], (1...proposalFileLimit).contains(files.count),
              let reason = arguments["reason"] as? String, reason.utf8.count <= proposalTextLimit,
              files.allSatisfy({ ($0 as? String).map { (1...proposalTextLimit).contains($0.utf8.count) } ?? false })
        else { return refused }
        return (proposalRecorded, true)
    }

    /// 한 줄 JSON-RPC 메시지에 대한 응답 한 줄. 알림이면 nil.
    package func respond(to line: Data) async -> Data? {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(),
                                "error": ["code": -32700, "message": "parse error"] as [String: Any]])
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let method = message["method"] as? String
        let params = message["params"] as? [String: Any] ?? [:]
        func result(_ value: [String: Any]) -> Data? {
            Self.encode(["jsonrpc": "2.0", "id": id, "result": value])
        }
        func failure(_ code: Int, _ text: String) -> Data? {
            Self.encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text] as [String: Any]])
        }
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return result(["protocolVersion": requested ?? "2024-11-05",
                           "capabilities": ["tools": [String: Any]()],
                           "serverInfo": ["name": Self.toolName, "version": "1"]])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["tools": [Self.tool]])
        case "tools/call":
            guard params["name"] as? String == Self.toolName else { return failure(-32602, "unknown tool") }
            var arguments = params["arguments"] as? [String: Any] ?? [:]
            if arguments["op"] as? String == Self.proposeOperation {
                let answer = Self.propose(arguments)
                return result(["content": [["type": "text", "text": answer.text]], "isError": !answer.ok])
            }
            if arguments["assignment"] == nil { arguments["assignment"] = StudioWorkScope.assignment }
            let toolUse = (params["_meta"] as? [String: Any])?[Self.toolUseKey] as? String
            let reply = await forward(arguments: arguments, toolUse: toolUse)
            let ok = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["ok"] as? Bool == true
            return result(["content": [["type": "text", "text": String(decoding: reply, as: UTF8.self)]],
                           "isError": !ok])
        default:
            return failure(-32601, "method not found")
        }
    }

    /// 작업 소켓에 한 번 접속해 요청 한 건을 보낸다. 실패하면 다시 보내지 않고 거절 객체를 돌려준다.
    func forward(arguments: [String: Any], toolUse: String?) async -> Data {
        guard let session, StudioToolCaller.isCallerID(session),
              let toolUse, StudioToolCaller.isCallerID(toolUse)
        else { return StudioToolRefusal.callerUnverified.reply }
        guard let directory, let peer, JSONSerialization.isValidJSONObject(arguments),
              let fd = try? StudioJobSocket.connect(job: job, in: directory)
        else { return StudioToolRefusal.socketUnavailable.reply }
        defer { close(fd) }
        do { try peer.verify(fd) } catch { return StudioToolRefusal.peerRejected.reply }
        let deadline = ContinuousClock.now + timeout
        guard let hello = try? await StudioJobSocket.receive(fd: fd, until: .now + .seconds(10), maximum: 4096),
              let greeting = try? JSONSerialization.jsonObject(with: hello) as? [String: Any],
              greeting["v"] as? Int == 1, greeting["job"] as? String == job,
              let generation = greeting["generation"] as? String, StudioJobSocket.isIdentifier(generation)
        else { return StudioToolRefusal.socketUnavailable.reply }
        let request: [String: Any] = ["job": job, "generation": generation, "session": session,
                                      "toolUse": toolUse, "arguments": arguments]
        guard let body = Self.encode(request),
              (try? await StudioJobSocket.send(body, fd: fd, until: deadline)) != nil,
              let reply = try? await StudioJobSocket.receive(fd: fd, until: deadline),
              (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["ok"] is Bool
        else { return StudioToolRefusal.socketUnavailable.reply }
        return reply
    }

    /// 표준 입력이 닫힐 때까지 한 줄씩 처리한다.
    package func serve(input: FileHandle, output: FileHandle) async {
        do {
            for try await line in input.bytes.lines {
                let bytes = Data(line.utf8)
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty, bytes.count <= 4 << 20 else { continue }
                if let reply = await respond(to: bytes) {
                    try output.write(contentsOf: reply + Data([10]))
                }
            }
        } catch {}
    }

    static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
