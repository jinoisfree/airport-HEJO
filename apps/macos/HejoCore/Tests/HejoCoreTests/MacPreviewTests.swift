import Foundation
import Testing
@testable import HejoCore

@Suite("서버 맥 미니 모니터 통신")
struct MacPreviewTests {
    private let server = MockServer()
    private let session = HermesCredential.sessionCookie("hermes_session_at=sample")
    private var client: PluginClient { PluginClient(credential: session, transport: server.transport) }

    private func read(_ json: String) async throws -> MacPreview {
        server.stub(.response(status: 200, headers: ["Cache-Control": "no-store"], body: Data(json.utf8)))
        return try await client.macPreview(topicID: "t", deliveryID: "d")
    }

    @Test("보이지 않는 상태에는 그림·좌표가 없고 조회는 쿠키와 저장 금지를 싣는다")
    func status() async throws {
        for state in ["idle", "off", "hidden", "blocked", "terminal"] {
            let result = try await read(#"{"state":"\#(state)","frame":null}"#)
            #expect(result.state.rawValue == state)
            #expect(result.frame == nil)
            #expect(result.pointer == nil)
            #expect(result.shield == .clear && !result.manual)
            #expect(!result.auto && result.available, "앞 판의 응답에는 두 필드가 없다")
        }
        let request = try #require(server.requests.first)
        #expect(request.header("Cookie") == "hermes_session_at=sample")
        #expect(request.header("Cache-Control") == "no-store")
        #expect(request.header("X-Hejo-Control") == nil)
        #expect(request.method == "POST")
        #expect(request.queryItems.isEmpty)
    }

    @Test("입력 중 표시는 그림의 type 동작만 허용한다")
    func noTypingState() async {
        await #expect(throws: HejoError.self) { _ = try await read(#"{"state":"typing","frame":null}"#) }
    }

    @Test("입력 중 화면과 AI 차단 확인 상태는 따로 받는다")
    func shield() async throws {
        for state in ["clear", "pending", "protected", "limited"] {
            let result = try await read(#"{"state":"visible","frame":"/9j//9k=","step":1,"motion":"type","pointer":null,"shield":"\#(state)","manual":true}"#)
            #expect(result.motion == .type && result.frame != nil)
            #expect(result.shield.rawValue == state && result.manual)
        }
        let blocked = try await read(#"{"state":"blocked","frame":null,"shield":"protected","manual":false}"#)
        #expect(blocked.shield == .protected && !blocked.manual)
    }

    @Test("자동 차단과 도우미 없음, 꺼 둔 동안 남은 보호를 구분해 받는다")
    func automaticAndUnavailable() async throws {
        let automatic = try await read(#"{"state":"idle","frame":null,"manual":false,"auto":true,"shield":"protected"}"#)
        #expect(automatic.auto && !automatic.manual && automatic.available)
        let missing = try await read(#"{"state":"idle","frame":null,"available":false}"#)
        #expect(!missing.available && !missing.auto)
        let off = try await read(#"{"state":"off","frame":null,"manual":true,"shield":"limited"}"#)
        #expect(off.state == .off && off.manual)
        await #expect(throws: HejoError.self) { _ = try await read(#"{"state":"idle","frame":null,"auto":1}"#) }
    }

    @Test("끌기 양 끝은 경계를 포함하고 좌표가 없을 때는 만들어내지 않는다")
    func pointer() async throws {
        let drag = try await read(#"{"state":"visible","frame":"/9j//9k=","step":9,"motion":"drag","pointer":{"from_x":0,"from_y":0.2,"x":1,"y":0.7}}"#)
        #expect(drag.frame == Data([255, 216, 255, 255, 217]))
        #expect(drag.step == 9 && drag.motion == .drag)
        #expect(drag.pointer?.fromX == 0 && drag.pointer?.fromY == 0.2)
        #expect(drag.pointer?.x == 1 && drag.pointer?.y == 0.7)
        let click = try await read(#"{"state":"visible","frame":"/9j//9k=","step":10,"motion":"click","pointer":null}"#)
        #expect(click.motion == .click && click.pointer == nil)
    }

    @Test("불완전한 응답·과대 그림·가린 그림·불명확한 좌표는 표시하지 않는다")
    func malformed() async {
        let tooLarge = Data(repeating: 0, count: 384 * 1024 + 1).base64EncodedString()
        for json in [
            #"{"state":"idle"}"#,
            #"{"state":"typing","frame":"/9j//9k="}"#,
            #"{"state":"hidden","frame":null,"pointer":{"x":0,"y":0}}"#,
            #"{"state":"visible","frame":"not-a-picture","step":1,"motion":"watch","pointer":null}"#,
            #"{"state":"visible","frame":"\#(tooLarge)","step":1,"motion":"watch","pointer":null}"#,
            #"{"state":"visible","frame":"/9j//9k=","step":0,"motion":"watch","pointer":null}"#,
            #"{"state":"visible","frame":"/9j//9k=","step":1,"motion":"click","pointer":{"x":-0.1,"y":1}}"#,
            #"{"state":"visible","frame":"/9j//9k=","step":1,"motion":"drag","pointer":{"x":0,"y":1,"from_x":0}}"#,
            #"{"state":"visible","frame":"/9j//9k=","step":1,"motion":"up","pointer":{"x":0,"y":1}}"#
        ] {
            await #expect(throws: HejoError.self) { _ = try await read(json) }
        }
    }

    @Test("쿠키 없음·원격 평문은 전송 전에 거절하고 저장 금지 없는 응답은 버린다")
    func privacy() async throws {
        let remote = try #require(URL(string: "http://example.com"))
        for unsafe in [PluginClient(transport: server.transport),
                       PluginClient(baseURL: remote, credential: session, transport: server.transport)] {
            await #expect(throws: HejoError.self) { _ = try await unsafe.macPreviewEnabled() }
        }
        #expect(server.requests.isEmpty)
        server.stub(.json(200, #"{"state":"idle","frame":null}"#))
        await #expect(throws: HejoError.self) { _ = try await client.macPreview(topicID: "t", deliveryID: "d") }
    }
}
