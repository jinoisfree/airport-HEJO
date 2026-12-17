import Foundation
import Testing

@testable import HejoCore

@Suite struct ServerDisplayClockTests {
    @Test func healthUpdatesDisplayTimeOnlyAfterSuccessfulDecode() async {
        // 공유 시계를 쓰는 다른 health 시험과 프로세스를 분리한다.
        await #expect(processExitsWith: .success) {
            try await ServerDisplayClockTests.checkHealth()
        }
    }

    private static func checkHealth() async throws {
        let epoch = Date(timeIntervalSince1970: 0)
        let header = "Thu, 01 Jan 1970 00:01:00 GMT"
        let serverTime = epoch.addingTimeInterval(60)
        try #require(ServerDisplayClock.adjusted(epoch) == epoch)
        defer { ServerDisplayClock.observe(nil) }

        let example = try ExampleFiles.load("plugin", "health-ok.json")
        let body = try JSONEncoder().encode(example.response)
        let server = MockServer()
        let client = PluginClient(credential: example.credential, transport: server.transport)
        server.stub(.response(status: 200, headers: ["date": header], body: body))
        let before = Date()
        let health = try await client.health()
        try #require(health.schemaVersion == 3)
        try #require(ServerDisplayClock.adjusted(before) <= serverTime)
        try #require(ServerDisplayClock.adjusted(Date()) >= serverTime)

        for headers in [[:], ["Date": "invalid"]] {
            ServerDisplayClock.observe(header, now: epoch)
            try #require(ServerDisplayClock.adjusted(epoch) == serverTime)
            server.stub(.response(status: 200, headers: headers, body: body))
            _ = try await client.health()
            try #require(ServerDisplayClock.adjusted(epoch) == epoch)
        }

        ServerDisplayClock.observe(header, now: epoch)
        server.stub(.response(status: 200, headers: ["Date": header], body: Data("{}".utf8)))
        try await #require {
            _ = try await client.health()
        } throws: { error in
            if case HejoError.decoding = error { return true }
            return false
        }
        try #require(ServerDisplayClock.adjusted(epoch) == serverTime)

        server.stub(.response(status: 401, headers: ["Date": header]))
        try await #require {
            _ = try await client.health()
        } throws: { error in
            if case HejoError.unauthorized = error { return true }
            return false
        }
        try #require(ServerDisplayClock.adjusted(epoch) == serverTime)
        try #require(server.requests.count == 5)
        try #require(server.requests.allSatisfy { $0.method == example.method && $0.path == example.path })
    }
}
