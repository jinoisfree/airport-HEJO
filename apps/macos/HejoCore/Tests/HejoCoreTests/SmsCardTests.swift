// 헤드가 보낼 문자(계약 5절 `SmsCard`, 6절 **헤드 문자**): 읽기·다시 내보내기, 요청 본문, 한 번만 보내기.
import Foundation
import Testing
@testable import HejoCore

@Suite("헤드가 보낼 문자")
struct SmsCardTests {
    private func cardJSON(state: String, extra: String = "") -> String {
        #"{"id":"smc_1","name":"김하나","handle":"+821000000001","is_group":false,"text":"안녕하세요","state":"\#(state)","created_at":"2026-01-01T00:00:00Z","resolved_at":null\#(extra)}"#
    }

    private func messageJSON(_ extra: String) -> String {
        #"{"id":"m","topic_id":"t","seq":1,"author_kind":"agent","text":"답","state":"completed","cleared":false,"created_at":"2026-01-01T00:00:00Z"\#(extra)}"#
    }

    private func client(_ transport: ScheduleFakeTransport) -> PluginClient {
        PluginClient(baseURL: URL(string: "https://example.com")!,
                     credential: .sessionCookie("hermes_session_at=sample"), transport: transport)
    }

    @Test("상태를 모두 읽고, 모르는 상태도 원래 글자로 다시 쓴다", arguments: [
        ("waiting", SmsCard.State.waiting), ("sending", .sending), ("sent", .sent), ("denied", .denied),
        ("expired", .expired), ("stale", .stale), ("failed", .failed), ("unconfirmed", .unconfirmed),
        ("later", .unknown("later")),
    ])
    func states(name: String, state: SmsCard.State) throws {
        let card = try JSONDecoder().decode(SmsCard.self, from: Data(cardJSON(state: name).utf8))
        #expect(card.state == state)
        #expect(try encodedJSON(card)["state"] == .string(name))
    }

    @Test("안내 문장은 있을 때만, 처리 시각은 없어도 null로 쓴다")
    func optionalKeys() throws {
        let plain = try JSONDecoder().decode(SmsCard.self, from: Data(cardJSON(state: "waiting").utf8))
        #expect(plain.note == nil && plain.resolvedAt == nil)
        let encoded = try encodedJSON(plain)
        #expect(encoded["note"] == nil && encoded["resolved_at"] == .null)
        let noted = try JSONDecoder().decode(
            SmsCard.self, from: Data(cardJSON(state: "waiting", extra: #","note":"처음 보내는 번호입니다.""#).utf8))
        #expect(noted.note == "처음 보내는 번호입니다.")
        #expect(try encodedJSON(noted)["note"] == .string("처음 보내는 번호입니다."))
    }

    @Test("카드가 없거나 읽지 못해도 메시지는 읽고, 카드가 없으면 키를 내지 않는다")
    func messageKeepsReading() throws {
        for extra in ["", #","sms_cards":null"#, #","sms_cards":[{"id":1}]"#] {
            let message = try JSONDecoder().decode(Message.self, from: Data(messageJSON(extra).utf8))
            #expect(message.text == "답" && message.smsCards == nil)
            #expect(try encodedJSON(message)["sms_cards"] == nil)
        }
    }

    @Test("카드 답은 action만 싣고, 지워진 주제는 nil로 읽는다")
    func answerBody() async throws {
        let transport = ScheduleFakeTransport(json: #"{"card":\#(cardJSON(state: "denied")),"topic":null}"#)
        let result = try await client(transport).answerSmsCard(id: "smc_1", action: .deny)
        #expect(result.card.state == .denied && result.topic == nil)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/plugins/hejo_app/head/sms-cards/smc_1")
        #expect(request.httpBody == Data(#"{"action":"deny"}"#.utf8))
    }

    @Test("서버가 도우미를 기다리는 30초보다 오래 기다리고, 실패해도 다시 보내지 않는다")
    func sendsOnce() async throws {
        let late = ScheduleFakeTransport { _ in throw URLError(.timedOut) }
        await #expect(throws: HejoError.connectionFailed(.timeout)) {
            try await client(late).answerSmsCard(id: "smc_1", action: .send)
        }
        #expect(late.requests.count == 1)
        #expect(try #require(late.requests.first?.timeoutInterval) > 30)
    }
}
