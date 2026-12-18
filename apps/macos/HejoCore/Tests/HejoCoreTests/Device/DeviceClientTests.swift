import Foundation
import Testing
@testable import HejoCore

@Suite("기기 작업 교환")
struct DeviceClientTests {
    @Test("인증과 서버별로 채널이 분리되고 해제 즉시 조회되지 않는다")
    func channels() throws {
        let server = MockServer()
        let url = try #require(URL(string: "https://example.com"))
        let credential = HermesCredential.sessionCookie(UUID().uuidString)
        let key = try #require(PluginClient(baseURL: url, credential: credential, transport: server.transport).deviceServerKey)
        let other = try #require(PluginClient(baseURL: url, credential: .sessionCookie("other"), transport: server.transport).deviceServerKey)
        let local = try #require(PluginClient(credential: credential, transport: server.transport).deviceServerKey)
        let token = DeviceChannel.token()
        #expect(token.count == 64)
        #expect(token.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(token != DeviceChannel.token())
        DeviceChannel.set(token, for: key)
        #expect(DeviceChannel.current(for: key) == token)
        #expect(DeviceChannel.current(for: other) == nil)
        #expect(DeviceChannel.current(for: local) == nil)
        DeviceChannel.set(nil, for: key)
        #expect(DeviceChannel.current(for: key) == nil)
    }

    @Test("루프백 밖의 HTTP에는 기기 요청을 보내지 않는다")
    func insecure() async throws {
        let server = MockServer()
        let client = PluginClient(baseURL: try #require(URL(string: "http://example.com")), transport: server.transport)
        #expect(client.deviceServerKey == nil)
        await #expect(throws: HejoError.self) {
            try await client.closeDevice(channel: DeviceChannel.token())
        }
        #expect(server.requests.isEmpty)
    }

    @Test("실행 요청을 읽고 허용 직원 철회 시 빈 목록을 보낸다")
    func poll() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let channel = DeviceChannel.token()
        server.stub(.json(200, """
        {"request":{"id":"r","profile":"atlas","topic_id":"t","delivery_id":"d","op":"command",
        "payload":{"name":"date"},"expires_at":123.5,"location":"local"},"active_ids":["r"]}
        """))
        let poll = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "auto")
        #expect(poll.request == DeviceRequest(id: "r", profile: "atlas", topicID: "t", deliveryID: "d",
                                              op: "command", payload: ["name": "date"], expiresAt: 123.5, location: "local"))
        #expect(poll.activeIDs == ["r"])
        server.stub(.json(200, #"{"request":null,"active_ids":[]}"#))
        let empty = try await client.pollDevice(channel: channel, profiles: [], workspace: "isolated")
        #expect(empty.request == nil)
        let request = try #require(server.requests.last)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/device")
        #expect(request.url.query == nil)
        #expect(request.bodyJSON == .object(["action": .string("poll"), "channel": .string(channel),
                                             "profiles": .array([]), "workspace": .string("isolated")]))
        server.stub(.json(200, #"{"request":null}"#))
        await #expect(throws: HejoError.self) {
            try await client.pollDevice(channel: channel, profiles: [], workspace: "auto")
        }
    }

    @Test("성공 출력은 4096자까지만 전송하고 실패 출력은 비운다. 거부 응답을 숨기지 않는다")
    func resultAndClose() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let channel = DeviceChannel.token()
        let output = String(repeating: "가", count: 4096)
        server.stub(.json(200, #"{"accepted":true}"#))
        let accepted = try await client.deviceResult(channel: channel, id: "r", ok: true, output: output + "나", error: "")
        #expect(accepted)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("result"), "channel": .string(channel), "id": .string("r"),
            "ok": .bool(true), "output": .string(output), "error": .string("")]))
        server.stub(.json(200, #"{"accepted":false}"#))
        let rejected = try await client.deviceResult(channel: channel, id: "r", ok: false, output: "omit", error: "denied")
        #expect(!rejected)
        #expect(server.requests.last?.bodyJSON == .object([
            "action": .string("result"), "channel": .string(channel), "id": .string("r"),
            "ok": .bool(false), "output": .string(""), "error": .string("denied")]))
        await #expect(throws: HejoError.self) { try await client.closeDevice(channel: channel) }
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("close"), "channel": .string(channel)]))
    }
}
