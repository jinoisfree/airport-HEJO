import Foundation
import Testing
@testable import HejoCore

/// Run only with the isolated, loopback-only fixture in test_device_integration.py.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HEJO_TEST_WINDOW_PORT"] != nil))
func liveWindowRoundTrip() async throws {
    let env = ProcessInfo.processInfo.environment
    let port = try #require(UInt16(env["HEJO_TEST_WINDOW_PORT"] ?? ""))
    let topic = try #require(env["HEJO_TEST_WINDOW_TOPIC"])
    let credential = try #require(env["HEJO_TEST_WINDOW_COOKIE"])
    let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
    let client = PluginClient(baseURL: url, credential: .sessionCookie(credential))
    let key = try #require(client.deviceServerKey)
    let channel = DeviceChannel.token()
    DeviceChannel.set(channel, for: key)
    defer { DeviceChannel.set(nil, for: key) }
    func poll() async throws -> DevicePoll {
        try await client.pollDevice(channel: channel, profiles: ["mira"], workspace: "auto")
    }
    let initial = try await poll()
    try #require(initial.deviceVersion == 2)
    _ = try await client.sendMessage(topicID: topic, text: "window test", to: ["mira"])
    var ids: [String] = []
    var pictures: [Data] = []
    let limit = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < limit {
        let state = try await poll()
        if let request = state.request {
            try #require(request.location == "isolated" && request.topicID == topic && request.profile == "mira")
            let accepted = try await client.deviceAction("approve", channel: channel, id: request.id)
            try #require(accepted)
            ids.append(request.id)
        } else if let id = ids.last, state.sessions.contains(where: { $0.id == id }),
                  !state.activeIDs.contains(id), pictures.count < ids.count {
            let ticket = ids.count
            if let frame = try await client.deviceFrame(channel: channel, id: id, subscription: ticket) {
                pictures.append(frame.jpeg)
                let removed = try await client.unsubscribeDevice(channel: channel, id: id, subscription: ticket)
                try #require(removed)
                if pictures.count == 3 {
                    #expect(pictures[0] != pictures[2])
                    let stopped = try await client.deviceAction("stop", channel: channel, id: id)
                    try #require(stopped)
                    let final = try await poll()
                    #expect(final.sessions.isEmpty)
                    try await client.closeDevice(channel: channel)
                    return
                }
            }
        }
        try await Task.sleep(for: .milliseconds(80))
    }
    Issue.record("전용 창 통합 시험 시간 초과")
}
