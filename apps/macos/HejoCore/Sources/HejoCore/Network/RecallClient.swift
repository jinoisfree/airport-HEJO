import Foundation

extension PluginClient {
    /// 서버나 권한을 바꾸는 호출자는 기존 작업을 취소한다. 응답은 보관하지 않는다.
    public func recall(_ request: RecallRequest) async throws -> RecallResponse {
        try Task.checkCancellation()
        _ = try ConnectionTarget(parsing: core.baseURL.absoluteString)
        guard case .sessionCookie(let cookie) = core.credential, !cookie.isEmpty else {
            throw HejoError.unauthorized(ServerMessage())
        }

        let encoder = JSONEncoder()
        // base64의 /를 이스케이프하면 정상 크기의 자료도 본문 상한을 넘을 수 있다.
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let body = try? encoder.encode(request), body.count <= 48 * 1024 * 1024 else {
            throw HejoError.invalidRequest(ServerMessage(code: "invalid_request"))
        }
        var post = try core.makeRequest(method: "POST", path: "/head/recall", body: body)
        post.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        try Task.checkCancellation()
        let response: HTTPResponse
        do {
            if let transport = core.transport as? URLSessionTransport {
                // 리디렉션을 따라 다른 서버로 본문을 재전송하지 않는다.
                response = try await transport.sendVault(post)
            } else {
                response = try await core.transport.send(post)
            }
        } catch {
            try Task.checkCancellation()
            throw HejoError.fromTransport(error)
        }
        try Task.checkCancellation()
        guard response.status == 200 else {
            throw HejoError.classify(status: response.status, body: response.body)
        }
        let result = try? JSONDecoder().decode(RecallResponse.self, from: response.body)
        try Task.checkCancellation()
        guard let result else { throw HejoError.decoding("RecallResponse") }
        if let summary = result.importSummary {
            guard request.op == "ingest", request.format == "json" || request.format == "zip",
                  result.sources.contains(where: { $0.id == request.source && $0.kind == "claude_app" }),
                  summary.conversations >= 0, summary.messages >= 0, summary.skippedConversations >= 0,
                  summary.blankBlocks >= 0, summary.unsupportedBlocks >= 0 else {
                throw HejoError.decoding("RecallResponse")
            }
        }
        return result
    }
}
