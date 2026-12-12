import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 6절 앱 자체 갱신(내려받기 본문은 파일로, 상한을 넘으면 멈춘다, 409·404 분류).

private func makeFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-core-dl-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// `openStream`만 구현한 전송(기본 `download` 구현을 시험한다).
private struct ChunkTransport: HTTPTransport {
    let status: Int
    let headers: [String: String]
    let chunks: [Data]

    func send(_ request: URLRequest) async throws -> HTTPResponse { HTTPResponse(status: 500) }

    func openStream(_ request: URLRequest) async throws -> HTTPStream {
        let chunks = self.chunks
        return HTTPStream(status: status, headers: headers, chunks: AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        })
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func add(_ value: Int64) { lock.lock(); values.append(value); lock.unlock() }
    var all: [Int64] { lock.lock(); defer { lock.unlock() }; return values }
}

@Suite("앱 압축 파일 내려받기")
struct AppReleaseDownloadTests {
    @Test("본문을 조각으로 파일에 쓰고 진행을 알린다. 요청은 Accept: application/zip, build 쿼리, 인증 헤더를 가진다")
    func downloadWritesBodyToFile() async throws {
        let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let body = Data((0..<10_000).map { UInt8($0 % 251) })
        let server = MockServer()
        server.stub(.response(status: 200, headers: ["Content-Type": "application/zip", "Content-Length": "10000"], body: body, chunkSize: 1000))
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let file = folder.appendingPathComponent("a.zip")
        let progress = ProgressLog()
        let written = try await client.downloadAppRelease(build: "202601010000", to: file, maxBytes: 10_000) { progress.add($0) }
        #expect(written == 10_000)
        #expect(try Data(contentsOf: file) == body)
        #expect(progress.all.last == 10_000)
        let request = try #require(server.requests.first)
        #expect(request.path == "/api/plugins/hejo_app/app/release/archive")
        #expect(request.queryItems == ["build": "202601010000"])
        #expect(request.header("Accept") == "application/zip")
        #expect(request.header("Cookie") == "hermes_session_at=tok_example_1")
    }

    @Test("본문이 상한을 넘으면 받기를 멈추고 DownloadLimitExceeded, 파일은 남지 않는다")
    func bodyOverLimitStops() async throws {
        let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = MockServer()
        server.stub(.response(status: 200, headers: ["Content-Type": "application/zip"], body: Data(count: 5000), chunkSize: 1000))
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let file = folder.appendingPathComponent("a.zip")
        await #expect(throws: DownloadLimitExceeded(limit: 4096)) {
            try await client.downloadAppRelease(build: "1", to: file, maxBytes: 4096)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Content-Length가 상한보다 크면 본문을 쓰기 전에 멈춘다")
    func announcedLengthOverLimitStops() async throws {
        let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = MockServer()
        server.stub(.response(status: 200, headers: ["Content-Length": "999999"], body: Data(count: 10)))
        let client = PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport)
        let file = folder.appendingPathComponent("a.zip")
        await #expect(throws: DownloadLimitExceeded(limit: 100)) {
            try await client.downloadAppRelease(build: "1", to: file, maxBytes: 100)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("409 app_release_changed·404 app_release_not_found는 타입 오류이고 파일을 만들지 않는다")
    func errorsAreClassifiedWithoutFile() async throws {
        let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.zip")
        let changed = MockServer()
        changed.stub(.json(409, #"{"error":{"code":"app_release_changed","message":"m","details":{"field":"build","current_build":"2"}}}"#))
        do {
            try await PluginClient(transport: changed.transport).downloadAppRelease(build: "1", to: file, maxBytes: 100)
            Issue.record("성공하면 안 된다")
        } catch let error as HejoError {
            guard case .conflict(.appReleaseChanged, let message) = error else { Issue.record("\(error)"); return }
            #expect(message.details["current_build"] == .string("2"))
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))

        let missing = MockServer()
        missing.stub(.json(404, #"{"error":{"code":"app_release_not_found","message":"m"}}"#))
        await #expect(throws: HejoError.notFound(.appRelease, ServerMessage(code: "app_release_not_found", message: "m"))) {
            try await PluginClient(transport: missing.transport).appRelease()
        }
    }

    @Test("기본 download 구현(openStream 기반)도 파일에 쓰고 상한을 지킨다")
    func defaultImplementationHonoursLimit() async throws {
        let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let ok = ChunkTransport(status: 200, headers: [:], chunks: [Data([1, 2, 3]), Data([4, 5])])
        let file = folder.appendingPathComponent("a.zip")
        let written = try await PluginClient(transport: ok).downloadAppRelease(build: "1", to: file, maxBytes: 5)
        #expect(written == 5)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3, 4, 5]))

        let big = ChunkTransport(status: 200, headers: [:], chunks: [Data(count: 4), Data(count: 4)])
        let file2 = folder.appendingPathComponent("b.zip")
        await #expect(throws: DownloadLimitExceeded(limit: 6)) {
            try await PluginClient(transport: big).downloadAppRelease(build: "1", to: file2, maxBytes: 6)
        }
        #expect(!FileManager.default.fileExists(atPath: file2.path))

        let conflict = ChunkTransport(
            status: 409, headers: [:], chunks: [Data(#"{"error":{"code":"app_release_changed","message":"m"}}"#.utf8)])
        let file3 = folder.appendingPathComponent("c.zip")
        await #expect(throws: HejoError.conflict(.appReleaseChanged, ServerMessage(code: "app_release_changed", message: "m"))) {
            try await PluginClient(transport: conflict).downloadAppRelease(build: "1", to: file3, maxBytes: 6)
        }
        #expect(!FileManager.default.fileExists(atPath: file3.path))
    }
}
