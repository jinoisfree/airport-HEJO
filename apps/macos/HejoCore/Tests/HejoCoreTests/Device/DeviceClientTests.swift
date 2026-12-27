import Foundation
import Testing
@testable import HejoCore

@Suite("기기 작업 교환")
struct DeviceClientTests {
    private static let versionTwo = MockOutcome.json(200, #"{"request":null,"active_ids":[],"device_version":2}"#)

    @Test("발신에는 현재 채널에서 협상한 버전과 모드만 들어간다")
    func negotiation() async throws {
        let server = MockServer()
        // 채널은 앱 전체에 주소마다 하나라, 함께 도는 다른 시험의 발신에 실리지 않게 이 시험만 쓰는 주소를 둔다.
        let client = PluginClient(baseURL: try #require(URL(string: "https://negotiation.example.com")), transport: server.transport)
        let key = try #require(client.deviceServerKey)
        let channel = DeviceChannel.token()
        DeviceChannel.set(channel, for: key)
        defer { DeviceChannel.set(nil, for: key) }
        func message() async -> JSONValue? {
            server.stub(.failure(.notConnectedToInternet))
            _ = try? await client.sendMessage(topicID: "t", text: "hi")
            return server.requests.last?.bodyJSON
        }
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(channel)]))
        server.stub(.json(200, #"{"request":null,"active_ids":[],"device_version":2,"sessions":[{}]}"#))
        let poll = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "auto")
        #expect(poll.deviceVersion == 2)
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(channel),
                                            "device_version": .number(2), "device_workspace": .string("auto")]))
        let replacement = DeviceChannel.token()
        DeviceChannel.set(replacement, for: key)
        server.stub(Self.versionTwo)
        _ = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "desktop")
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(replacement)]))
        server.stub(Self.versionTwo)
        _ = try await client.pollDevice(channel: replacement, profiles: ["atlas"], workspace: "desktop")
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(replacement),
                                            "device_version": .number(2), "device_workspace": .string("desktop")]))
        server.stub(Self.versionTwo)
        _ = try await client.pollDevice(channel: replacement, profiles: [], workspace: "desktop")
        #expect(await message() == .object(["text": .string("hi")]))
    }

    @Test("폐지된 모드는 요청을 보내거나 실제 화면으로 전환하지 않는다")
    func unsupportedWorkspace() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        await #expect(throws: HejoError.self) {
            try await client.pollDevice(channel: DeviceChannel.token(), profiles: ["atlas"], workspace: "isolated")
        }
        #expect(server.requests.isEmpty)
    }

    @Test("기기 열쇠는 서버 주소다. 로그인이 바뀌어도 같고, 채널은 주소별로 나뉘며 해제 즉시 조회되지 않는다")
    func channels() throws {
        let server = MockServer()
        func serverKey(_ url: String, _ cookie: String) throws -> String {
            let client = PluginClient(
                baseURL: try #require(URL(string: url)), credential: .sessionCookie(cookie), transport: server.transport)
            return try #require(client.deviceServerKey)
        }
        let key = try serverKey("https://channels.example.com", "hermes_session_at=first")
        #expect(key == "https://channels.example.com")
        #expect(try serverKey("https://CHANNELS.example.com/", "hermes_session_at=second") == key)
        let other = try serverKey("https://channels.example.com:8443", "hermes_session_at=first")
        #expect(other != key)
        let token = DeviceChannel.token()
        #expect(token.count == 64)
        #expect(token.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(token != DeviceChannel.token())
        DeviceChannel.set(token, for: key)
        #expect(DeviceChannel.current(for: key) == token)
        #expect(DeviceChannel.current(for: other) == nil)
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
        let empty = try await client.pollDevice(channel: channel, profiles: [], workspace: "auto")
        #expect(empty.request == nil)
        let request = try #require(server.requests.last)
        #expect(request.method == "POST")
        #expect(request.path == "/api/plugins/hejo_app/device")
        #expect(request.url.query == nil)
        #expect(request.bodyJSON == .object(["action": .string("poll"), "channel": .string(channel),
                                             "profiles": .array([]), "workspace": .string("auto")]))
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
