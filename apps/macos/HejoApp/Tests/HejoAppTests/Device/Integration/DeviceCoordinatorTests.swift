import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor DeviceTransport: HTTPTransport {
    var results: [String] = []
    var polls = 0
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let data = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        switch data?["action"] as? String {
        case "poll":
            polls += 1
            let item = DeviceRequest(id: "only", profile: "staff", topicID: "topic", deliveryID: "delivery",
                op: "command", payload: ["name": "pwd"], expiresAt: Date().timeIntervalSince1970 + 55, location: "local")
            let encoded = try JSONEncoder().encode(item)
            let packet: [String: Any] = ["active_ids": ["only"], "request": try JSONSerialization.jsonObject(with: encoded)]
            return HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: packet))
        case "result":
            results.append(data?["error"] as? String ?? "missing")
        default: break
        }
        return HTTPResponse(status: 200, body: Data(#"{"accepted":true}"#.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.badURL) }
}

@MainActor private final class PolicyMemory: DevicePolicyStore {
    private var saved: Data?
    func read(account: String) throws -> Data? { saved }
    func write(_ data: Data, account: String) throws { saved = data }
}

@MainActor struct DeviceCoordinatorTests {
    @Test func disabledThenDenyAndIgnoreReplay() async throws {
        let ui = DeviceActivityModel()
        let transport = DeviceTransport()
        let client = PluginClient(credential: .sessionCookie(UUID().uuidString), transport: transport)
        let key = try #require(client.deviceServerKey)
        let coordinator = DeviceCoordinator(ui: ui) { DeviceAccessPolicy(server: $0, store: PolicyMemory()) }
        coordinator.start { client }
        defer { coordinator.shutdown() }
        for _ in 0..<100 where !ui.connected { try await Task.sleep(for: .milliseconds(20)) }
        try #require(ui.connected)
        #expect(await transport.polls == 0)
        ui.setEnabled(true, profile: "staff")
        for _ in 0..<200 where ui.state != .pending { try await Task.sleep(for: .milliseconds(20)) }
        try #require(ui.state == .pending)
        #expect(DeviceChannel.current(for: key) != nil)
        ui.decide(.deny)
        for _ in 0..<200 {
            if await transport.polls >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await transport.polls >= 2)
        #expect(await transport.results == ["denied"])
        #expect(ui.state == .idle)
        ui.setEnabled(false, profile: "staff")
        #expect(DeviceChannel.current(for: key) == nil)
    }
}
