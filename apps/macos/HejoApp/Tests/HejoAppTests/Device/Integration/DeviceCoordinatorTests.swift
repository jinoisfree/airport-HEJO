import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor DeviceTransport: HTTPTransport {
    var results: [String] = []
    var polls = 0
    var unexpectedActions: [String] = []
    private var pending: DeviceRequest?
    private var versioned = false

    func configure(_ item: DeviceRequest, versioned: Bool = true) {
        pending = item
        self.versioned = versioned
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let data = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        switch data?["action"] as? String {
        case "poll":
            polls += 1
            let item = pending ?? DeviceRequest(id: "only", profile: "staff", topicID: "topic", deliveryID: "delivery",
                op: "command", payload: ["name": "pwd"], expiresAt: Date().timeIntervalSince1970 + 55, location: "local")
            let encoded = try JSONEncoder().encode(item)
            let record = try JSONSerialization.jsonObject(with: encoded)
            var packet: [String: Any] = ["active_ids": [item.id], "request": record]
            if versioned { packet["device_version"] = 2 }
            if item.location == "isolated" { packet["sessions"] = [record] }
            return HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: packet))
        case "result":
            results.append(data?["error"] as? String ?? "missing")
        case "close": break
        default: unexpectedActions.append(data?["action"] as? String ?? "missing")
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
    private func request(_ id: String, location: String) -> DeviceRequest {
        DeviceRequest(id: id, profile: "staff", topicID: "topic", deliveryID: "delivery",
                      op: "observe", payload: ["app": "sample"],
                      expiresAt: Date().timeIntervalSince1970 + 55, location: location)
    }

    private func wait(until ready: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await ready())
    }

    @Test(arguments: ["auto", "desktop"])
    func legacyWindowIsDeniedWithoutPreviewOrApproval(workspace: String) async throws {
        let ui = DeviceActivityModel()
        let transport = DeviceTransport()
        await transport.configure(request("legacy", location: "isolated"))
        let client = PluginClient(credential: .sessionCookie(UUID().uuidString), transport: transport)
        let coordinator = DeviceCoordinator(ui: ui) { DeviceAccessPolicy(server: $0, store: PolicyMemory()) }
        coordinator.start { client }
        defer { coordinator.shutdown() }
        try await wait { ui.connected }
        ui.setWorkspace(workspace)
        ui.setEnabled(true, profile: "staff")
        try await wait { await transport.results == ["denied"] }
        #expect(await transport.unexpectedActions.isEmpty)
        #expect(ui.request == nil && ui.preview == nil && ui.state == .idle)
        #expect(ui.workspace == workspace)
    }

    @Test func desktopNeedsNegotiationAndFreshChannel() async throws {
        let ui = DeviceActivityModel()
        let transport = DeviceTransport()
        await transport.configure(request("auto", location: "desktop"))
        let client = PluginClient(credential: .sessionCookie(UUID().uuidString), transport: transport)
        let key = try #require(client.deviceServerKey)
        let coordinator = DeviceCoordinator(ui: ui) { DeviceAccessPolicy(server: $0, store: PolicyMemory()) }
        coordinator.start { client }
        defer { coordinator.shutdown() }
        try await wait { ui.connected }
        ui.setEnabled(true, profile: "staff")
        try await wait { await transport.results == ["denied"] }
        let first = try #require(DeviceChannel.current(for: key))
        ui.setWorkspace("desktop")
        #expect(DeviceChannel.current(for: key) == nil)
        await transport.configure(request("legacy", location: "desktop"), versioned: false)
        try await wait { await transport.results == ["denied", "denied"] }
        #expect(DeviceChannel.current(for: key) != first)
        await transport.configure(request("desktop", location: "desktop"))
        try await wait { ui.state == .pending }
        #expect(ui.request?.id == "desktop")
        ui.decide(.deny)
        try await wait { await transport.results == ["denied", "denied", "denied"] }
        #expect(ui.state == .idle)
        #expect(await transport.unexpectedActions.isEmpty)
    }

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
