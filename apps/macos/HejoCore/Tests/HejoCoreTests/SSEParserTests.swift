import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 11.1절 SSE 형식(`id:`·`event:`·`data:` 여러 줄은 `\n`으로 결합, 빈 줄 구분, 주석·retry).
// events.sse 예시는 ContractExampleTests가 다룬다. 여기서는 파서 규칙과 조각 경계 독립성을 본다.
@Suite("SSEParser")
struct SSEParserTests {
    private func parse(_ text: String, chunk: Int) -> (messages: [SSEMessage], parser: SSEParser) {
        let bytes = Data(text.utf8)
        var parser = SSEParser()
        var out: [SSEMessage] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunk, bytes.count)
            out += parser.feed(bytes.subdata(in: offset..<end))
            offset = end
        }
        return (out, parser)
    }

    private let tricky = "\u{FEFF}retry: 3000\n\n: keepalive 주석\nid: a-1\nevent: one\ndata: 첫째 줄\ndata:둘째 줄\ndata\n\n"
        + "id: a-2\r\nevent: two\r\ndata: {\"k\": \"한글\"}\r\n\r\n"
        + "data: id 없는 이벤트\n\n"
        + "event: only-event\n\n"
        + "id: a-3\ndata: 끝\r\r"

    @Test("어떤 조각 크기로 넣어도 같은 이벤트가 나온다(\\r\\n·\\r 경계, 멀티바이트 한글 포함)", arguments: [1, 2, 3, 5, 7, 13, 64, 1000])
    func chunkingIndependent(chunk: Int) {
        let expected = parse(tricky, chunk: Int.max)
        let got = parse(tricky, chunk: chunk)
        #expect(got.messages == expected.messages)
        #expect(got.parser.lastEventID == expected.parser.lastEventID)
        #expect(got.parser.retryMilliseconds == 3000)
    }

    @Test("여러 줄 data는 \\n으로 잇고, 값은 첫 ':' 뒤 공백 한 칸만 뗀다")
    func multilineData() {
        let result = parse(tricky, chunk: 4).messages
        #expect(result.count == 4)
        #expect(result[0] == SSEMessage(id: "a-1", event: "one", data: "첫째 줄\n둘째 줄\n"))
        #expect(result[1] == SSEMessage(id: "a-2", event: "two", data: "{\"k\": \"한글\"}"))
        #expect(result[2] == SSEMessage(id: nil, event: nil, data: "id 없는 이벤트"))
        // `event:`만 있고 data 줄이 없으면 이벤트를 내지 않는다(표준) → 다음 이벤트는 event 이름이 섞이지 않는다.
        #expect(result[3] == SSEMessage(id: "a-3", event: nil, data: "끝"))
    }

    @Test("주석과 retry는 이벤트를 만들지 않고, retry는 값만 기록한다")
    func commentsAndRetry() {
        let (messages, parser) = parse(": keepalive\n\nretry: 3000\n\n: 또 주석\n\n", chunk: 3)
        #expect(messages.isEmpty)
        #expect(parser.retryMilliseconds == 3000)
        #expect(parser.lastEventID == nil)
    }

    @Test("retry 값이 숫자가 아니면 무시한다")
    func invalidRetryIgnored() {
        let (_, parser) = parse("retry: soon\n\nretry: 12x\n\n", chunk: 5)
        #expect(parser.retryMilliseconds == nil)
    }

    @Test("잘못된 retry는 초기값과 직전 유효값, 같은 블록의 이벤트를 보존한다",
          arguments: ["-1", "+1", "", " 2", "2 ", "12x", "１２", "\(Int.max)0"], ["\n", "\r", "\r\n"])
    func retryRequiresASCIIDigits(value: String, newline: String) {
        let invalid = "retry: \(value)\(newline)"
        #expect(parse(invalid, chunk: 1).parser.retryMilliseconds == nil)

        let block = ["retry: 3000", "id: a", "retry: \(value)", "data: 한글", "", ""].joined(separator: newline)
        let (messages, parser) = parse(block, chunk: 1)
        #expect(parser.retryMilliseconds == 3000)
        #expect(parser.lastEventID == "a")
        #expect(messages == [SSEMessage(id: "a", data: "한글")])
    }

    @Test("retry는 0과 Int 최댓값을 포함한다", arguments: [0, Int.max])
    func retryBounds(milliseconds: Int) {
        let (_, parser) = parse("retry: 0\(milliseconds)\n", chunk: 1)
        #expect(parser.retryMilliseconds == milliseconds)
    }

    @Test("빈 줄로 닫히지 않은 마지막 이벤트는 내지 않는다(표준 동작)")
    func unterminatedEventIsDropped() {
        let (messages, _) = parse("id: x-1\ndata: 끝나지 않음\n", chunk: 2)
        #expect(messages.isEmpty)
    }

    @Test("lastEventID는 재연결용으로 마지막 id를 유지한다")
    func lastEventIDForReconnect() {
        let (messages, parser) = parse("id: e-1\ndata: 1\n\nid: e-2\ndata: 2\n\n", chunk: 6)
        #expect(messages.map(\.id) == ["e-1", "e-2"])
        #expect(parser.lastEventID == "e-2")
    }

    @Test("타입 있는 이벤트 디코드: 모르는 이름은 .unknown, 모양이 틀리면 HejoError.decoding")
    func typedDecodeOutcomes() throws {
        #expect(try HejoEvent.decode(name: "future.event", data: Data("{}".utf8)) == .unknown(name: "future.event"))
        #expect(throws: HejoError.self) {
            try HejoEvent.decode(name: "message.delta", data: Data("{\"topic_id\": 1}".utf8))
        }
    }

    @Test("모양이 틀린 이벤트는 .unknown으로 번호와 함께 넘기고, 스트림은 뒤의 이벤트까지 이어진다")
    func malformedEventDoesNotEndTheStream() async throws {
        let server = MockServer()
        let body = "id: e-1\nevent: message.delta\ndata: {\"topic_id\": 1}\n\n"
            + "id: e-2\nevent: message.delta\ndata: {\"topic_id\":\"t\",\"message_id\":\"m\",\"delivery_id\":\"d\","
            + "\"author_profile\":\"atlas\",\"index\":0,\"text\":\"안녕\"}\n\n"
        server.stub(.response(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(body.utf8)))
        var received: [StreamedEvent] = []
        for try await event in try await PluginClient(transport: server.transport).events() { received.append(event) }
        #expect(received == [
            StreamedEvent(id: "e-1", event: .unknown(name: "message.delta")),
            StreamedEvent(id: "e-2", event: .messageDelta(MessageDeltaData(
                topicID: "t", messageID: "m", deliveryID: "d", authorProfile: "atlas", index: 0, text: "안녕"))),
        ])
    }
}
