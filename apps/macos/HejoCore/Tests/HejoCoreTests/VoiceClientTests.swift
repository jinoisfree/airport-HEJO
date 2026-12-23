import Foundation
import Testing
@testable import HejoCore

/// 헤드 음성대화의 요청 모양과 요금 관문(T-08). 관문이 막으면 통화 세션 요청 자체가 없어야 한다.
struct VoiceClientTests {
    private static let offer = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\n"
    private static let sessionPath = "/api/audio/voice-live/session"
    private static let statusPath = "/api/audio/voice-live/status"

    /// 경로마다 답을 정한 서버. 기본값은 모든 관문을 통과한다.
    private struct Fixture {
        var version = "1.0.6"
        var head = MockOutcome.json(200, voice(ready: true))
        var status = MockOutcome.json(200, engine(#""auth":"subscription","available":true"#))
        var session = MockOutcome.json(200, answer())
        let server = MockServer()

        func gate() -> VoiceSessionGate {
            let (version, head, status, session) = (version, head, status, session)
            server.stub { request in
                switch request.path {
                case "/api/status": .json(200, #"{"version":"\#(version)","auth_required":true}"#)
                case "/api/plugins/hejo_app/head/voice": head
                case VoiceClientTests.statusPath: status
                case VoiceClientTests.sessionPath: session
                default: .json(404, "{}")
                }
            }
            let credential = HermesCredential.sessionCookie("hermes_session_at=sample")
            return VoiceSessionGate(
                plugin: PluginClient(credential: credential, transport: server.transport),
                hermes: HermesClient(credential: credential, transport: server.transport))
        }

        func open(head: String = "hana") async -> Result<VoiceSessionAnswer, VoiceSessionBlock> {
            do {
                return .success(try await gate().open(
                    head: head, sdp: VoiceClientTests.offer,
                    history: [.init(role: .user, text: "안녕"), .init(role: .assistant, text: "네")]))
            } catch let block as VoiceSessionBlock {
                return .failure(block)
            } catch {
                Issue.record("분류되지 않은 오류: \(error)")
                return .failure(.failed)
            }
        }

        var askedSession: Bool { server.requests.contains { $0.path == VoiceClientTests.sessionPath } }
    }

    private static func voice(ready: Bool, profile: String = "hana") -> String {
        #"{"profile":"\#(profile)","ready":\#(ready),"auth":"subscription","model":null,"voice":"","voices":[],"instructions":"","restorable":false}"#
    }
    private static func engine(_ fields: String) -> String { #"{"ok":true,"auth":"subscription","available":true,"engines":{"gpt-live":{\#(fields)}}}"# }
    private static func answer(_ extra: String = #","protocol":"frameless_bidi""#) -> String {
        #"{"ok":true,"session":{"id":"s"},"transport":{"type":"webrtc","sdp":"v=0\r\nanswer\r\n"}\#(extra)}"#
    }

    @Test("세 관문을 지나면 SDP를 그대로 돌려주고 두 Hermes 요청 모두 헤드 프로필을 싣는다")
    func opensWithHeadProfile() async throws {
        let fixture = Fixture()
        #expect(await fixture.open() == .success(VoiceSessionAnswer(sdp: "v=0\r\nanswer\r\n", protocol: "frameless_bidi")))
        let voiceRequests = fixture.server.requests.filter { $0.path.hasPrefix("/api/audio/") }
        #expect(voiceRequests.map(\.path) == [Self.statusPath, Self.sessionPath])
        #expect(voiceRequests.allSatisfy { $0.queryItems == ["profile": "hana"] })
        guard case .object(let body)? = voiceRequests.last?.bodyJSON else { Issue.record("본문 없음"); return }
        #expect(body["sdp"] == .string(Self.offer), "끝의 CRLF까지 그대로")
        #expect(body["engine"] == .string("gpt-live"))
        #expect(body["history"] == .array([
            .object(["type": .string("message"), "role": .string("user"),
                     "content": .array([.object(["type": .string("input_text"), "text": .string("안녕")])])]),
            .object(["type": .string("message"), "role": .string("assistant"),
                     "content": .array([.object(["type": .string("output_text"), "text": .string("네")])])]),
        ]))
    }

    @Test("ChatGPT 계정이 아니면 세션 요청이 없다", arguments: [
        #""auth":"auto","available":true"#, #""auth":"api_key","available":true"#, #""auth":"nous","available":true"#,
        #""available":true"#, #""auth":null,"available":true"#, #""auth":3,"available":true"#,
    ])
    func blocksOtherAccounts(fields: String) async {
        var fixture = Fixture()
        fixture.status = .json(200, Self.engine(fields))
        #expect(await fixture.open() == .failure(.costProtection))
        #expect(!fixture.askedSession)
    }

    @Test("로그인이 준비되지 않았거나 값이 이상하면 세션 요청이 없다", arguments: [
        #""auth":"subscription","available":false"#, #""auth":"subscription""#, #""auth":"subscription","available":"yes""#,
    ])
    func blocksUnavailable(fields: String) async {
        var fixture = Fixture()
        fixture.status = .json(200, Self.engine(fields))
        #expect(await fixture.open() == .failure(.signIn))
        #expect(!fixture.askedSession)
    }

    @Test("세션 답이 ChatGPT 계정 경로라고 확인되지 않으면 막는다", arguments: [
        "", #","protocol":"live""#, #","protocol":null"#,
        #","protocol":"frameless_bidi","auth_fallback":{"from":"subscription","to":"api_key"}"#,
        #","protocol":"frameless_bidi","auth_fallback":true"#,
        #","protocol":"frameless_bidi","release_id":"r1""#,
    ])
    func blocksUnprovenAnswer(extra: String) async {
        var fixture = Fixture()
        fixture.session = .json(200, Self.answer(extra))
        #expect(await fixture.open() == .failure(.costProtection))
    }

    @Test("넘어간 표시가 null이면 넘어가지 않은 것이다")
    func nullFallbackPasses() async {
        var fixture = Fixture()
        fixture.session = .json(200, Self.answer(#","protocol":"frameless_bidi","auth_fallback":null,"release_id":null"#))
        guard case .success = await fixture.open() else { Issue.record("통과해야 한다"); return }
    }

    @Test("켜지 않았거나 헤드가 다르면 Hermes 음성 경로를 부르지 않는다")
    func blocksBeforeHermes() async {
        var off = Fixture()
        off.head = .json(200, Self.voice(ready: false))
        #expect(await off.open() == .failure(.notEnabled))
        var moved = Fixture()
        moved.head = .json(200, Self.voice(ready: true, profile: "other"))
        #expect(await moved.open() == .failure(.headChanged))
        var none = Fixture()
        none.head = .json(409, #"{"error":{"code":"head_not_assigned","message":"없음"}}"#)
        #expect(await none.open() == .failure(.headMissing))
        for fixture in [off, moved, none] {
            #expect(!fixture.server.requests.contains { $0.path.hasPrefix("/api/audio/") })
        }
    }

    @Test("Hermes가 낮거나 음성 기능이 없으면 지원 안 함이고 요금 보호가 아니다")
    func unsupportedHermes() async {
        for version in ["1.0.3", "0.9.9", "v1.0.2", "", "dev"] {
            var fixture = Fixture()
            fixture.version = version
            #expect(await fixture.open() == .failure(.unsupported), "\(version)")
            #expect(!fixture.askedSession)
        }
        for body in [#"{"ok":true,"available":true,"auth":"subscription"}"#, #"{"ok":true,"engines":{}}"#, #"{"ok":true,"engines":[]}"#] {
            var fixture = Fixture()
            fixture.status = .json(200, body)
            #expect(await fixture.open() == .failure(.unsupported))
            #expect(!fixture.askedSession)
        }
        for version in ["1.0.4", "v1.0.6", "1.1.0", "2.0.0", "1.0.5+build"] {
            #expect(VoiceSessionGate.supports(version), "\(version)")
        }
    }

    @Test("서버 오류의 분류")
    func classifiesFailures() async {
        let cases: [(MockOutcome, VoiceSessionBlock)] = [
            (.json(502, #"{"detail":"GPT-Live: used up (429: limit). Add an OpenAI API key"}"#), .quota),
            (.json(502, #"{"detail":"GPT-Live: OpenAI refused your ChatGPT sign-in for voice (401: expired)."}"#), .signIn),
            (.json(502, #"{"detail":"GPT-Live: could not reach ChatGPT"}"#), .failed),
            (.json(502, #"{"detail":{"kind":"api_key_rejected","message":"x"}}"#), .failed),
            (.json(503, #"{"detail":"GPT-Live needs a credential"}"#), .signIn),
            (.json(404, #"{"detail":"Not Found"}"#), .unsupported),
            (.json(200, #"{"ok":true,"protocol":"frameless_bidi"}"#), .failed),
            (.failure(.timedOut), .failed),
        ]
        for (outcome, expected) in cases {
            var fixture = Fixture()
            fixture.session = outcome
            #expect(await fixture.open() == .failure(expected))
        }
        var old = Fixture()
        old.head = .json(404, #"{"detail":"Not Found"}"#)
        #expect(await old.open() == .failure(.unsupported), "플러그인이 앱보다 낮다")
    }

    @Test("빈 프로필은 보내기 전에 거절한다")
    func emptyProfile() async {
        let server = MockServer()
        let hermes = HermesClient(transport: server.transport)
        for profile in ["", "  "] {
            await #expect(throws: HejoError.self) { _ = try await hermes.voiceLiveStatus(profile: profile) }
            await #expect(throws: HejoError.self) { _ = try await hermes.openVoiceLiveSession(profile: profile, sdp: "v=0", history: []) }
        }
        #expect(server.requests.isEmpty)
        #expect(await Fixture().open(head: "") == .failure(.headChanged))
    }

    @Test("맥락은 뒤쪽 6000자만, 비면 보내지 않는다")
    func contextLimit() {
        #expect(VoiceSend(route: .deep, context: " \n").context == nil)
        #expect(VoiceSend(route: .fast, context: String(repeating: "가", count: 7000) + "끝").context?.unicodeScalars.count == 6000)
        #expect(VoiceSend(route: .fast, context: String(repeating: "가", count: 7000) + "끝").context?.last == "끝")
    }

    @Test("설정 변경 본문: 빈 켜기는 빈 객체, 모델 비우기는 null")
    func changeBody() throws {
        func json(_ change: HeadVoiceChange) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(change)) }
        #expect(try json(HeadVoiceChange()) == .object([:]))
        #expect(try json(HeadVoiceChange(model: .clear)) == .object(["model": .null]))
    }

    @Test("메시지의 음성 표시: 없으면 키를 내지 않고 모르는 방식은 빠른 답")
    func messageVoice() throws {
        func message(_ extra: String) throws -> Message {
            try JSONDecoder().decode(Message.self, from: Data(#"{"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"답","state":"completed","cleared":false,"created_at":"2026-01-01T00:00:00Z"\#(extra)}"#.utf8))
        }
        let plain = try message("")
        #expect(plain.voice == nil)
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("voice"))
        #expect(try message(#","voice":{"route":"deep"}"#).voice?.route == .deep)
        #expect(try message(#","voice":{"route":"later"}"#).voice?.route == .fast)
    }
}
