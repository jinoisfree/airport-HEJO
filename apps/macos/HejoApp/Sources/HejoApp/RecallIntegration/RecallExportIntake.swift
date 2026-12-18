import Foundation
import HejoCore

/// 감지한 후보와 검증된 내려받기 요청을 구분한다. 후보만으로는 이 경로에 진입할 수 없다.
@MainActor
enum RecallExportIntake {
    static func receive(_ request: RecallEgoRequest, source: RecallSource, revision: Int,
                        participationConfirmed: Bool, call: RecallCall,
                        download: (@MainActor (RecallEgoRequest) async throws -> (format: String, data: Data))? = nil
    ) async throws -> RecallResponse {
        guard request.approved, request.senderVerified else { throw CocoaError(.fileReadNoPermission) }
        return try await transfer(source: source, revision: revision, expires: request.expires,
                                  participationConfirmed: participationConfirmed, call: call) {
            if let download { return try await download(request) }
            return try await RecallEgoDownload.shared.download(request)
        }
    }

    static func transfer(source: RecallSource, revision: Int, expires: Date,
                         participationConfirmed: Bool, call: RecallCall,
                         read: @MainActor () async throws -> (format: String, data: Data)
    ) async throws -> RecallResponse {
        func confirm() async throws {
            try Task.checkCancellation()
            guard participationConfirmed, source.kind == "claude_app",
                  ["waiting", "pending", "ready"].contains(source.state), expires > Date()
            else { throw CocoaError(.fileReadNoPermission) }
            let current = try await call(RecallRequest(op: "status"))
            try Task.checkCancellation()
            guard current.storage == "ready", current.revision == revision,
                  current.sources.contains(source), expires > Date()
            else { throw CocoaError(.fileReadNoPermission) }
        }
        try await confirm()
        let result = try await read()
        guard ["json", "zip"].contains(result.format), !result.data.isEmpty, result.data.count <= 32 << 20
        else { throw CocoaError(.fileReadCorruptFile) }
        try await confirm()
        return try await call(RecallRequest(op: "ingest", revision: revision, source: source.id,
                                           device: source.device, format: result.format,
                                           data: result.data.base64EncodedString(), confirmed: true))
    }
}
