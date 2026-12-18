import Foundation
import HejoCore

/// 감지한 후보와 검증된 내려받기 요청을 구분한다. 후보만으로는 이 경로에 진입할 수 없다.
@MainActor
enum RecallExportIntake {
    static func receive(_ request: RecallEgoRequest, source: RecallSource, revision: Int,
                        participationConfirmed: Bool, call: RecallCall,
                        download: (@MainActor (RecallEgoRequest) async throws -> (format: String, data: Data))? = nil
    ) async throws -> RecallResponse {
        func confirm() async throws {
            try Task.checkCancellation()
            guard participationConfirmed, request.approved, request.senderVerified,
                  source.kind == "claude_app", source.state != "blocked", request.expires > Date()
            else { throw CocoaError(.fileReadNoPermission) }
            let current = try await call(RecallRequest(op: "status"))
            try Task.checkCancellation()
            guard current.storage == "ready", current.revision == revision,
                  current.sources.contains(source), request.expires > Date()
            else { throw CocoaError(.fileReadNoPermission) }
        }
        try await confirm()
        let result: (format: String, data: Data)
        if let download {
            result = try await download(request)
        } else {
            result = try await RecallEgoDownload.shared.download(request)
        }
        guard ["json", "zip"].contains(result.format), !result.data.isEmpty, result.data.count <= 32 << 20
        else { throw CocoaError(.fileReadCorruptFile) }
        try await confirm()
        return try await call(RecallRequest(op: "ingest", revision: revision, source: source.id,
                                           device: source.device, format: result.format,
                                           data: result.data.base64EncodedString(), confirmed: true))
    }
}
