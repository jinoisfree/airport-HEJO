import Darwin
import Foundation

/// `HejoStudioHelper tool-bridge <job-id>`: Paseo 세션이 띄우는 MCP 표준 입출력 서버.
/// 도구 `guest` 하나만 노출하고 호출을 그 작업의 소켓으로 넘긴다. 판정하지 않으며,
/// 작업 소켓 말고는 호스트 파일을 읽거나 쓰지 않는다. 토큰은 환경 변수나 인자로 받지 않는다.
package struct StudioToolBridge: Sendable {
    package static let toolName = "guest"
    package static let sessionVariable = "PASEO_AGENT_ID"
    package static let toolUseKey = "claudecode/toolUseId"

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

    static var tool: [String: Any] { [
        "name": toolName,
        "description": "Run one assigned action inside this job's isolated guest VM.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "op": ["type": "string", "enum": StudioGuestCall.Operation.allCases.map(\.rawValue)],
                "assignment": ["type": "string"],
                "path": ["type": "string"],
                "content": ["type": "string"],
            ],
            "required": ["op"],
            "additionalProperties": false,
        ] as [String: Any],
    ] }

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
            let arguments = params["arguments"] as? [String: Any] ?? [:]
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
