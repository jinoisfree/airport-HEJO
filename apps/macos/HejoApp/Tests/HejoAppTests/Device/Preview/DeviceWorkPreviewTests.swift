import AppKit
import HejoCore
import Testing
@testable import HejoApp

private actor WindowFrames: HTTPTransport {
    let item: DeviceRequest
    let first: Data
    let next: Data
    private(set) var subscriptions: [Int] = []
    private(set) var ended: [Int] = []
    private var delayed: CheckedContinuation<Void, Never>?

    init(item: DeviceRequest, first: Data, next: Data) {
        self.item = item
        self.first = first
        self.next = next
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let packet: [String: Any]
        switch body?["action"] as? String {
        case "poll":
            let session = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
            packet = ["request": NSNull(), "active_ids": [item.id], "device_version": 2, "sessions": [session]]
        case "frame":
            subscriptions.append(try #require(body?["subscription"] as? Int))
            let sequence = subscriptions.count
            if sequence == 2 { await withCheckedContinuation { delayed = $0 } }
            let bytes = sequence <= 2 ? first : next
            packet = ["frame": ["sequence": sequence, "jpeg": bytes.base64EncodedString()]]
        case "unsubscribe":
            ended.append(try #require(body?["subscription"] as? Int))
            delayed?.resume()
            delayed = nil
            packet = ["accepted": true]
        default: throw URLError(.badURL)
        }
        return HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: packet))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.badURL) }
}

@MainActor
struct DeviceWorkPreviewTests {
    private func jpeg(width: Int) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .jpeg, properties: [:]))
    }

    @Test func lastViewerDropsLateFrameAndResumeStartsFresh() async throws {
        let item = DeviceRequest(id: "window", profile: "helper", topicID: "topic", deliveryID: "delivery",
                                 op: "observe", payload: ["app": "sample"], expiresAt: 60, location: "isolated")
        let first = try jpeg(width: 4), next = try jpeg(width: 8)
        let transport = WindowFrames(item: item, first: first, next: next)
        let client = PluginClient(credential: .sessionCookie(UUID().uuidString), transport: transport)
        let key = try #require(client.deviceServerKey)
        let channel = DeviceChannel.token()
        DeviceChannel.set(channel, for: key)
        let activity = DeviceActivityModel()
        defer { activity.clear(); DeviceChannel.set(nil, for: key) }
        _ = try await client.pollDevice(channel: channel, profiles: [item.profile], workspace: "auto")
        activity.running(item)
        activity.attachPreview(client: client, channel: channel, id: item.id)
        let pet = UUID(), chat = UUID()
        activity.setViewing(chat, visible: true)
        activity.setViewing(pet, visible: true)
        for _ in 0..<100 {
            if await transport.subscriptions.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let subscriptions = await transport.subscriptions
        let original = try #require(subscriptions.first)
        #expect(subscriptions == [original, original])
        activity.setViewing(chat, visible: false)
        #expect(activity.frameData == first)
        #expect(await transport.ended.isEmpty)
        activity.setViewing(pet, visible: false)
        #expect(activity.frameData == nil)
        for _ in 0..<100 {
            if await !transport.ended.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await transport.ended == [original])
        #expect(await transport.subscriptions.count == 2)
        #expect(activity.state == .running)
        #expect(activity.frameData == nil)
        activity.setViewing(chat, visible: true)
        for _ in 0..<100 where activity.frameData == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(activity.frameData == next)
        #expect(await transport.subscriptions.last != original)
        activity.stop()
        #expect(activity.frameData == nil)
    }

    @Test func onlyRunningWorkAppearsInPanelAndMatchingDelivery() {
        let activity = DeviceActivityModel()
        let item = DeviceRequest(id: "job", profile: "helper", topicID: "topic", deliveryID: "delivery",
                                 op: "write", payload: ["path": "notes.txt", "text": "private body"],
                                 expiresAt: 60, location: "local")
        let panel = DeviceWorkPreview()
        let chat = DeviceWorkPreview(topicID: "topic", deliveryID: "delivery")
        activity.present(item)
        #expect(panel.current(in: activity) == nil)
        activity.running(item)
        #expect(panel.current(in: activity)?.text == "notes.txt")
        #expect(chat.current(in: activity)?.text == "notes.txt")
        #expect(DeviceWorkPreview(topicID: "other", deliveryID: "delivery").current(in: activity) == nil)
        #expect(DeviceWorkPreview(topicID: "topic", deliveryID: "other").current(in: activity) == nil)
        activity.stop()
        #expect(panel.current(in: activity) == nil)
        #expect(chat.current(in: activity) == nil)
    }
}
