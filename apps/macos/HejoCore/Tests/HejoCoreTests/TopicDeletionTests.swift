import Foundation
import Testing
@testable import HejoCore

@Suite("프로젝트·주제·개발실 작업 삭제")
struct TopicDeletionTests {
    @Test func connectionIdentitySurvivesCopiesOnly() {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let shared = client
        #expect(shared.connectionID == client.connectionID)
        #expect(PluginClient(transport: server.transport).connectionID != client.connectionID)
    }

    enum Target: CaseIterable, Sendable { case project, topic, studio }

    @Test(arguments: Target.allCases)
    func failedDeletionNeverRetriesOrFallsBack(target: Target) async throws {
        let cases: [(MockOutcome, (HejoError) -> Bool)] = [
            (.json(200, #"{"id":"other","deleted":true}"#), isDecodingError),
            (.json(200, #"{"id":"target","deleted":false}"#), isDecodingError),
            (.json(200, #"{"id":"target"}"#), isDecodingError),
            (.json(405, #"{"detail":"Method Not Allowed"}"#), { $0.isUnsupportedByServer }),
            (.failure(.networkConnectionLost), { $0.isConnectionProblem }),
        ]
        for (response, matches) in cases {
            let server = MockServer()
            server.stub(response)
            let client = PluginClient(transport: server.transport)
            do {
                switch target {
                case .project:
                    _ = try await client.deleteProject(id: "target")
                case .studio:
                    _ = try await client.deleteStudioJob(requestID: "request", jobID: "target", revision: 2)
                case .topic:
                    _ = try await client.deleteTopic(id: "target")
                }
                Issue.record("삭제 실패를 성공으로 처리함")
            } catch let error as HejoError {
                #expect(matches(error))
            }
            #expect(server.requests.count == 1)
        }
    }

    private func isDecodingError(_ error: HejoError) -> Bool {
        if case .decoding = error { return true }
        return false
    }
}
