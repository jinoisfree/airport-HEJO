import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HejoCore

@Suite("기기 작업 교환")
struct DeviceClientTests {
    private static let sessionPoll = MockOutcome.json(200, """
    {"request":null,"active_ids":[],"device_version":2,"sessions":[
    {"id":"r","profile":"atlas","topic_id":"t","delivery_id":"d","op":"observe",
    "payload":{},"expires_at":123.5,"location":"isolated"}]}
    """)

    @Test("발신에는 현재 채널에서 협상한 버전과 모드만 들어간다")
    func negotiation() async throws {
        let server = MockServer()
        let client = PluginClient(credential: .sessionCookie(server.id), transport: server.transport)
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
        server.stub(Self.sessionPoll)
        let poll = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "isolated")
        #expect(poll.deviceVersion == 2)
        #expect(poll.sessions.map(\.id) == ["r"])
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(channel),
                                            "device_version": .number(2), "device_workspace": .string("isolated")]))
        let replacement = DeviceChannel.token()
        DeviceChannel.set(replacement, for: key)
        server.stub(Self.sessionPoll)
        _ = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "desktop")
        #expect(await message() == .object(["text": .string("hi"), "device_channel": .string(replacement)]))
        server.stub(Self.sessionPoll)
        _ = try await client.pollDevice(channel: replacement, profiles: [], workspace: "auto")
        #expect(await message() == .object(["text": .string("hi")]))
    }

    @Test("전용 창 승인·거절·중단은 앱 실행 결과를 싣지 않는다")
    func actions() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let channel = DeviceChannel.token()
        server.stub(.json(200, #"{"accepted":false}"#))
        for action in ["approve", "deny", "stop"] {
            let accepted = try await client.deviceAction(action, channel: channel, id: "r")
            #expect(!accepted)
            #expect(server.requests.last?.bodyJSON == .object([
                "action": .string(action), "channel": .string(channel), "id": .string("r")]))
        }
        await #expect(throws: HejoError.self) {
            try await client.deviceAction("result", channel: channel, id: "r")
        }
        #expect(server.requests.count == 3)
    }

    private func jpeg(width: Int = 1, height: Int = 1) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    @Test("채널·실행·구독·순번이 뒤진 화면은 폐기하고 해제 직후 추가 요청을 막는다")
    func frames() async throws {
        let server = MockServer()
        let client = PluginClient(credential: .sessionCookie(server.id), transport: server.transport)
        let key = try #require(client.deviceServerKey)
        let channel = DeviceChannel.token()
        DeviceChannel.set(channel, for: key)
        defer { DeviceChannel.set(nil, for: key) }
        server.stub(Self.sessionPoll)
        _ = try await client.pollDevice(channel: channel, profiles: ["atlas"], workspace: "auto")
        let bytes = try jpeg()
        let response = MockOutcome.json(200, #"{"frame":{"sequence":2,"jpeg":"\#(bytes.base64EncodedString())"}}"#)
        server.stub(response)
        let frame = try await client.deviceFrame(channel: channel, id: "r", subscription: 1)
        #expect(frame?.sequence == 2)
        #expect(frame?.jpeg == bytes)
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("frame"), "channel": .string(channel),
                                                           "id": .string("r"), "subscription": .number(1)]))
        #expect(try await client.deviceFrame(channel: channel, id: "r", subscription: 1) == nil)
        server.stub(.json(200, #"{"accepted":true}"#))
        #expect(try await client.unsubscribeDevice(channel: channel, id: "r", subscription: 1))
        #expect(server.requests.last?.bodyJSON == .object(["action": .string("unsubscribe"), "channel": .string(channel),
                                                           "id": .string("r"), "subscription": .number(1)]))
        let count = server.requests.count
        #expect(try await client.deviceFrame(channel: channel, id: "r", subscription: 1) == nil)
        #expect(try await client.deviceFrame(channel: channel, id: "other", subscription: 2) == nil)
        #expect(server.requests.count == count)
        server.stub(.json(200, #"{"frame":null}"#))
        #expect(try await client.deviceFrame(channel: channel, id: "r", subscription: 2) == nil)
        server.stub { _ in
            DeviceChannel.set(nil, for: key)
            return response
        }
        #expect(try await client.deviceFrame(channel: channel, id: "r", subscription: 2) == nil)
        #expect(try await client.deviceFrame(channel: channel, id: "r", subscription: 3) == nil)
        #expect(server.requests.count == count + 2)
    }

    @Test("프레임의 바이트·픽셀 상한과 양수 순번을 검사한다")
    func invalidFrames() throws {
        let valid = try jpeg()
        for (sequence, bytes) in [(0, valid), (1, try jpeg(width: 1921)), (1, try jpeg(height: 1081)),
                                  (1, Data(repeating: 0, count: 1_048_577)), (1, Data([0xff, 0xd8, 0xff, 0xd9]))] {
            let body = #"{"sequence":\#(sequence),"jpeg":"\#(bytes.base64EncodedString())"}"#
            #expect(throws: HejoError.self) {
                try JSONDecoder().decode(DeviceFrame.self, from: Data(body.utf8))
            }
        }
    }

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
