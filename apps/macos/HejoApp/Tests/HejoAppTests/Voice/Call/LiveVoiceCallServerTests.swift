// 실제 서버 구현이 보내는 요청의 모양. 네트워크 대신 모의 서버(`MockHejoServer`)로 받는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

struct LiveVoiceCallServerTests {
    private static let statusPath = "/api/audio/voice-live/status"
    private static let sessionPath = "/api/audio/voice-live/session"

    private let mock = MockHejoServer()

    private func live() -> LiveVoiceCallServer {
        LiveVoiceCallServer(plugin: PluginClient(transport: mock), hermes: HermesClient(transport: mock))
    }

    private func install(auth: String = "subscription", session: MockReply? = nil) {
        let voice = #"{"profile":"atlas","ready":true,"auth":"subscription","model":null,"voice":"","voices":[],"instructions":"","restorable":false}"#
        mock.plugin("GET", "/head/voice", .ok(voice))
        mock.plugin("PUT", "/head/voice", .ok(voice))
        mock.route("GET", "/api/status", .ok(#"{"version":"1.0.6","auth_required":true,"profiles":["default"]}"#))
        mock.route("GET", Self.statusPath, .ok(#"{"engines":{"gpt-live":{"available":true,"auth":"\#(auth)"}}}"#))
        mock.route("POST", Self.sessionPath, session ?? .ok(#"{"transport":{"type":"answer","sdp":"v=0\r\n"},"protocol":"frameless_bidi"}"#))
    }

    @Test("통화는 확인과 세 관문을 거쳐서만 연다")
    func session() async throws {
        install()
        let answer = try await live().openSession(head: "atlas", sdp: "v=0 offer", history: [.init(role: .user, text: "안녕")])
        #expect(answer == VoiceSessionAnswer(sdp: "v=0\r\n", protocol: "frameless_bidi"))
        #expect(mock.requests.map(\.path) == [MockHejoServer.mount + "/head/voice", "/api/status", Self.statusPath, Self.sessionPath])
        #expect(mock.requests.suffix(2).allSatisfy { $0.query == ["profile": "atlas"] })
    }

    @Test("ChatGPT 계정 경로가 아니면 세션을 요청하지 않고, 답이 어긋나면 넘기지 않는다")
    func gate() async {
        install(auth: "api_key")
        await #expect(throws: VoiceSessionBlock.costProtection) { try await live().check(head: "atlas") }
        await #expect(throws: VoiceSessionBlock.costProtection) { try await live().openSession(head: "atlas", sdp: "v=0", history: []) }
        #expect(!mock.requests.contains { $0.path == Self.sessionPath })
        install(session: .ok(#"{"transport":{"type":"answer","sdp":"v=0"},"protocol":"realtime"}"#))
        await #expect(throws: VoiceSessionBlock.costProtection) { try await live().openSession(head: "atlas", sdp: "v=0", history: []) }
    }

    @Test("설정은 읽기만 하고 켜기는 빈 본문을 보낸다")
    func settings() async throws {
        install()
        _ = try await live().settings()
        #expect(mock.writes.isEmpty)
        _ = try await live().enable()
        #expect(mock.writes.map(\.bodyText) == ["{}"])
    }

    @Test("주제·글·중단 요청의 모양")
    func requests() async throws {
        let server = live()
        mock.plugin("POST", "/projects/room/topics", .created(Fixture.topic("topic_v", project: "room", title: "음성대화 12월 22일", no: 1)))
        mock.plugin("GET", "/topics/topic_v", .ok(Fixture.topic("topic_v", project: "room", title: "음성대화 12월 22일", no: 1)))
        mock.plugin("GET", "/topics/topic_v/messages", .ok(Fixture.page([
            Fixture.message("m2", topic: "topic_v", seq: 2, text: "답"), Fixture.message("m1", topic: "topic_v", seq: 1, user: true, text: "말"),
        ])))
        mock.plugin("POST", "/topics/topic_v/messages", .created(Fixture.sendResult(
            message: Fixture.message("m3", topic: "topic_v", seq: 3, user: true, text: "말"),
            deliveries: [Fixture.delivery("dlv_v", message: "m3", state: "queued")])))
        mock.plugin("POST", "/topics/topic_v/interrupt", .ok(#"{"interrupted":[]}"#))

        #expect(try await server.createVoiceTopic(projectID: "room", title: "음성대화 12월 22일").id == "topic_v")
        #expect(mock.writes.last?.json == ["title": .string("음성대화 12월 22일")])
        #expect(try await server.topic(id: "topic_v").projectID == "room")
        #expect(try await server.recentMessages(topicID: "topic_v").map(\.id) == ["m1", "m2"])

        _ = try await server.send(
            topicID: "topic_v", head: "atlas", text: "말", clientMessageID: "voice-1",
            voice: VoiceSend(route: .deep, context: "사용자: 안녕"), mode: .steer)
        #expect(mock.writes.last?.json == [
            "text": .string("말"), "to": .array([.string("atlas")]), "client_message_id": .string("voice-1"), "mode": .string("steer"),
            "voice": .object(["route": .string("deep"), "context": .string("사용자: 안녕")]),
        ])
        _ = try await server.send(
            topicID: "topic_v", head: "atlas", text: "말", clientMessageID: "voice-2", voice: VoiceSend(route: .fast), mode: nil)
        #expect(mock.writes.last?.json["mode"] == nil && mock.writes.last?.json["voice"] == .object(["route": .string("fast")]))

        try await server.interrupt(topicID: "topic_v", head: "atlas")
        #expect(mock.writes.last?.json == ["profiles": .array([.string("atlas")])])
    }
}
