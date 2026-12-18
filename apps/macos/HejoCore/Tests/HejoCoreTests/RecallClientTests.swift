import Foundation
import Testing
import HejoCore

@Suite("승인한 대화 기억 요청")
struct RecallClientTests {
    private func client(_ server: MockServer, url: String = "https://example.com") -> PluginClient {
        PluginClient(baseURL: URL(string: url)!, credential: .sessionCookie("hermes_session_at=sample"),
                     transport: server.transport)
    }

    @Test func search() async throws {
        let server = MockServer()
        server.stub { _ in .json(200, """
            {"revision":3,"storage":"ready","sources":[
              {"id":"s","kind":"paseo","device":"d","state":"ready","count":1,
               "last_success":"2026-01-01T00:00:00Z","first":null,"last":null,"model":false,"backup":true}],
             "items":[{"id":"i","source":"s","conversation":"c","branch":"b","role":"user","at":"","text":"내용"}],
             "backups":["copy"]}
            """) }
        let result = try await client(server).recall(.init(op: "search", source: "s", query: "내용", limit: 1))
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/head/recall")
        #expect(request.url.query == nil)
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        #expect(request.bodyJSON == .object([
            "op": .string("search"), "source": .string("s"), "query": .string("내용"), "limit": .number(1)]))
        #expect(result == RecallResponse(
            revision: 3, storage: "ready",
            sources: [.init(id: "s", kind: "paseo", device: "d", state: "ready", count: 1,
                            lastSuccess: "2026-01-01T00:00:00Z", model: false, backup: true)],
            items: [.init(id: "i", source: "s", conversation: "c", branch: "b", role: "user", at: "", text: "내용")],
            backups: ["copy"]))
        let source = try #require(result.sources.first)
        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(source))
        #expect(encoded["first"] == .null)
        #expect(encoded["last"] == .null)
    }

    @Test func explicitConsentAndPagination() async throws {
        let server = MockServer()
        server.stub { _ in .json(200, #"{"revision":1,"storage":"ready","sources":[],"items":[],"backups":[]}"#) }
        let api = client(server, url: "http://127.0.0.1")
        _ = try await api.recall(.init(op: "configure", revision: 0, source: "s", kind: "claude_code",
                                       device: "d", consent: true, model: false, backup: false))
        _ = try await api.recall(.init(op: "ingest", revision: 1, source: "s", device: "d",
                                       format: "jsonl", data: "e30K", confirmed: true))
        _ = try await api.recall(.init(op: "export", source: "s", confirm: true, offset: 100, limit: 50))
        #expect(server.requests.map(\.bodyJSON) == [
            .object(["op": .string("configure"), "revision": .number(0), "source": .string("s"),
                     "kind": .string("claude_code"), "device": .string("d"), "consent": .bool(true),
                     "model": .bool(false), "backup": .bool(false)]),
            .object(["op": .string("ingest"), "revision": .number(1), "source": .string("s"),
                     "device": .string("d"), "format": .string("jsonl"), "data": .string("e30K"),
                     "confirmed": .bool(true)]),
            .object(["op": .string("export"), "source": .string("s"), "confirm": .bool(true),
                     "offset": .number(100), "limit": .number(50)])
        ])
    }

    private func ingestResponse(_ summary: String?) -> MockOutcome {
        let field = summary.map { ",\"import_summary\":\($0)" } ?? ""
        return .json(200, """
            {"revision":1,"storage":"ready","sources":[
              {"id":"s","kind":"claude_app","device":"d","state":"ready","count":19,
               "last_success":null,"first":null,"last":null,"model":false,"backup":true}],
             "items":[],"backups":[]\(field)}
            """)
    }

    private let summaryJSON = """
        {"conversations":1,"messages":2,"skipped_conversations":0,"blank_blocks":3,"unsupported_blocks":4}
        """

    @Test(arguments: ["json", "zip"])
    func importSummaryIsOptionalAndPerFile(format: String) async throws {
        let server = MockServer()
        let request = RecallRequest(op: "ingest", revision: 1, source: "s", device: "d",
                                    format: format, data: "e30K", confirmed: true)
        let api = client(server)
        server.stub { _ in ingestResponse(summaryJSON) }
        let result = try await api.recall(request)
        #expect(result.importSummary == RecallImportSummary(
            conversations: 1, messages: 2, skippedConversations: 0, blankBlocks: 3, unsupportedBlocks: 4))
        #expect(result.sources.first?.count == 19)
        server.stub { _ in ingestResponse(nil) }
        let legacy = try await api.recall(request)
        #expect(legacy.importSummary == nil)
    }

    @Test func rejectsMalformedOrUnexpectedImportSummary() async throws {
        let server = MockServer()
        let api = client(server)
        let request = RecallRequest(op: "ingest", source: "s", format: "json")
        for invalid in ["null", "{}", summaryJSON.replacingOccurrences(of: ":2", with: ":1.5"),
                        summaryJSON.replacingOccurrences(of: ":0", with: ":-1"),
                        summaryJSON.replacingOccurrences(of: ":4", with: ":true")] {
            server.stub { _ in ingestResponse(invalid) }
            await #expect(throws: HejoError.decoding("RecallResponse")) { try await api.recall(request) }
        }
        server.stub { _ in ingestResponse(summaryJSON) }
        for unexpected in [RecallRequest(op: "status"), .init(op: "ingest", source: "s", format: "jsonl"),
                           .init(op: "ingest", source: "other", format: "json")] {
            await #expect(throws: HejoError.decoding("RecallResponse")) { try await api.recall(unexpected) }
        }
    }

    @Test func rejectsUnsafeTargetAndMissingSessionBeforeSend() async {
        let server = MockServer()
        for url in ["http://example.com", "https://example.com?extra", "https://localhost@example.com"] {
            await #expect(throws: HejoError.self) {
                try await client(server, url: url).recall(.init(op: "status"))
            }
        }
        await #expect(throws: HejoError.unauthorized(ServerMessage())) {
            try await PluginClient(transport: server.transport).recall(.init(op: "status"))
        }
        #expect(server.requests.isEmpty)
    }

    @Test func errorsDoNotReuseAnEarlierResponseOrRetry() async throws {
        let server = MockServer()
        let api = client(server)
        let request = RecallRequest(op: "status")
        server.stub { _ in .json(200, #"{"revision":1,"storage":"ready","sources":[],"items":[],"backups":[]}"#) }
        _ = try await api.recall(request)
        let failures: [(MockOutcome, HejoError)] = [
            (.json(401, "{}"), .unauthorized(.init())),
            (.json(403, "{}"), .forbidden(.init())),
            (.json(409, #"{"error":{"code":"revision_conflict"}}"#), .conflict(.other, .init(code: "revision_conflict"))),
            (.json(503, #"{"error":{"code":"db_unavailable"}}"#), .databaseUnavailable(.init(code: "db_unavailable"))),
            (.json(200, #"{"revision":"sample"}"#), .decoding("RecallResponse")),
            (.failure(.timedOut), .connectionFailed(.timeout))
        ]
        for (outcome, expected) in failures {
            server.stub { _ in outcome }
            await #expect(throws: expected) { try await api.recall(request) }
        }
        #expect(server.requests.count == failures.count + 1)
    }

    @Test func discardsLateSuccessAfterCancellation() async {
        let api = PluginClient(credential: .sessionCookie("hermes_session_at=sample"), transport: LateSuccess())
        let task = Task { try await api.recall(.init(op: "status")) }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    private struct LateSuccess: HTTPTransport {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            withUnsafeCurrentTask { $0?.cancel() }
            let body = #"{"revision":1,"storage":"ready","sources":[],"items":[],"backups":[]}"#
            return HTTPResponse(status: 200, body: Data(body.utf8))
        }

        func openStream(_ request: URLRequest) async throws -> HTTPStream {
            throw URLError(.unsupportedURL)
        }
    }
}
