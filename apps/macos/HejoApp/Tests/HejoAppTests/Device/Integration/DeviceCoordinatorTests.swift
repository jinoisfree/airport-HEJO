import Foundation
import HejoCore
import Testing
@testable import HejoApp

private actor DeviceTransport: HTTPTransport {
    var results: [String] = []
    var polls = 0
    var actions: [String] = []
    var frames: [String] = []
    var holdApproval = false
    func releaseApproval() { holdApproval = false }
    private var window: DeviceRequest?
    private var sessions: [DeviceRequest] = []
    private var versioned = false

    func configure(_ item: DeviceRequest, sessions: [DeviceRequest] = [], versioned: Bool = true) {
        self.window = item
        self.sessions = sessions
        self.versioned = versioned
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let data = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        switch data?["action"] as? String {
        case "poll":
            polls += 1
            let item = window ?? DeviceRequest(id: "only", profile: "staff", topicID: "topic", deliveryID: "delivery",
                op: "command", payload: ["name": "pwd"], expiresAt: Date().timeIntervalSince1970 + 55, location: "local")
            let encoded = try JSONEncoder().encode(item)
            let active = actions.contains("approve-\(item.id)") ? [] : [item.id]
            var packet: [String: Any] = ["active_ids": active, "request": try JSONSerialization.jsonObject(with: encoded)]
            if versioned {
                packet["device_version"] = 2
                packet["sessions"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sessions))
            }
            return HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: packet))
        case "result":
            results.append(data?["error"] as? String ?? "missing")
        case "approve", "deny", "stop":
            actions.append((data?["action"] as? String ?? "") + "-" + (data?["id"] as? String ?? ""))
            if actions.last == "approve-first" {
                holdApproval = true
                while holdApproval { try await Task.sleep(for: .milliseconds(10)) }
            }
        case "frame":
            frames.append(data?["id"] as? String ?? "")
            return HTTPResponse(status: 200, body: Data(#"{"frame":null}"#.utf8))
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
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_TEST_WINDOW_PORT"] != nil))
    func liveAppWindowRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        let port = try #require(UInt16(env["HEJO_TEST_WINDOW_PORT"] ?? ""))
        let topic = try #require(env["HEJO_TEST_WINDOW_TOPIC"])
        let cookie = try #require(env["HEJO_TEST_WINDOW_COOKIE"])
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let client = PluginClient(baseURL: url, credential: .sessionCookie(cookie))
        let key = try #require(client.deviceServerKey)
        let ui = DeviceActivityModel()
        let coordinator = DeviceCoordinator(ui: ui) { DeviceAccessPolicy(server: $0, store: PolicyMemory()) }
        coordinator.start { client }
        defer { coordinator.shutdown() }
        try await wait { ui.connected }
        ui.setEnabled(true, profile: "mira")
        try await wait { DeviceChannel.current(for: key) != nil }
        let channel = try #require(DeviceChannel.current(for: key))
        let poll = try await client.pollDevice(channel: channel, profiles: ["mira"], workspace: "auto")
        try #require(poll.deviceVersion == 2)
        _ = try await client.sendMessage(topicID: topic, text: "window test", to: ["mira"])
        let viewer = UUID()
        var first: Data?
        for op in ["observe", "type", "click"] {
            try await wait { ui.state == .pending }
            try #require(ui.request?.op == op && ui.request?.location == "isolated")
            #expect(ui.frameData == nil)
            ui.decide(.once)
            ui.setViewing(viewer, visible: true)
            try await wait { ui.frameData != nil }
            let data = try #require(ui.frameData)
            if op == "observe" { first = data }
            if op == "click" { #expect(data != first) }
            ui.setViewing(viewer, visible: false)
            #expect(ui.frameData == nil && ui.state == .running)
        }
        ui.stop()
        try await wait { ui.state == .idle }
        try await wait {
            let result = try? await client.pollDevice(channel: channel, profiles: ["mira"], workspace: "auto")
            return result?.sessions.isEmpty == true
        }
    }

    private func request(_ id: String, location: String = "isolated") -> DeviceRequest {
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

    @Test func previewRequiresApprovalAndFollowUpReplacesSession() async throws {
        let ui = DeviceActivityModel()
        let transport = DeviceTransport()
        let first = request("first")
        let second = request("second")
        await transport.configure(first, sessions: [first])
        let client = PluginClient(credential: .sessionCookie(UUID().uuidString), transport: transport)
        let coordinator = DeviceCoordinator(ui: ui) { DeviceAccessPolicy(server: $0, store: PolicyMemory()) }
        coordinator.start { client }
        defer { coordinator.shutdown() }
        try await wait { ui.connected }
        ui.setEnabled(true, profile: "staff")
        try await wait { ui.state == .pending }
        ui.setViewing(UUID(), visible: true)
        #expect(ui.preview == nil)
        #expect(await transport.frames.isEmpty)
        ui.decide(.once)
        try await wait { await transport.polls >= 2 }
        #expect(await transport.frames.isEmpty)
        await transport.releaseApproval()
        try await wait { await transport.frames.contains("first") }
        #expect(ui.preview?.request == first)
        await transport.configure(second, sessions: [first])
        try await wait { ui.state == .pending && ui.request == second }
        #expect(ui.preview == nil)
        await transport.configure(second, sessions: [second])
        ui.decide(.once)
        ui.setViewing(UUID(), visible: true)
        try await wait { await transport.frames.contains("second") }
        ui.stop()
        try await wait { await transport.actions.contains("stop-second") }
        #expect(await transport.actions == ["approve-first", "approve-second", "stop-second"])
        #expect(await transport.results.isEmpty)
        #expect(ui.state == .idle)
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
        ui.setWorkspace("isolated")
        await transport.configure(request("dedicated"))
        try await wait { ui.state == .pending }
        ui.decide(.deny)
        try await wait { await transport.actions == ["deny-dedicated"] }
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
