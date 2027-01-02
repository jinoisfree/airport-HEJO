import CryptoKit
import Foundation
import HejoCore
import Testing

@testable import HejoApp

/// 고정 입력으로 제품 함수의 호출과 반환을 관측한다. 창, 앱 초기화, 서버는 필요 없다.
@MainActor @Suite(.serialized) struct N19IsolatedWindowTests {
    @Test func plainEditsKeepCompositionAndAvoidHistoryAssembly() throws {
        let messages = try fixedMessages()
        let trace = HistoryTrace(messages: messages)
        var draft = TopicDraft()
        let edits = ["ㅎ", "하", "한", "한"]
        for (index, text) in edits.enumerated() {
            let window = "typing/\(index + 2)"
            let action = index == 3 ? "ime.commit" : "ime.marked"
            trace.observe(window, action: action, source: window) {
                draft.edit(text, history: trace.history())
            }
            try #require(draft.text == text)
            try #require(!draft.isBrowsingHistory)
        }
        #if N19_BASELINE
        try #require(trace.windowCalls == [1, 1, 1, 1])
        #else
        try #require(trace.windowCalls == [0, 0, 0, 0])
        #endif
        try trace.printCapture("plain-typing")
    }

    @Test func historyNavigationAndEditPreserveDraftBehavior() throws {
        let messages = try fixedMessages()
        let trace = HistoryTrace(messages: Array(messages.suffix(30)))
        let recent = Array(repeating: "연습 대화 399 항목 657", count: 4).joined(separator: "\n")
        let older = Array(repeating: "연습 대화 397 항목 583", count: 4).joined(separator: "\n")
        var draft = TopicDraft()
        draft.text = "쓰던 초안"

        let first = trace.observe("history/older-1", action: "history_older", source: "typing/1") {
            draft.historyOlder(trace.history())
        }
        try #require(first && draft.text == recent && draft.historyOffset == 1)
        let second = trace.observe("history/older-2", action: "history_older", source: "typing/1") {
            draft.historyOlder(trace.history())
        }
        try #require(second && draft.text == older && draft.historyOffset == 2)
        let next = trace.observe("history/newer", action: "history_newer", source: "typing/1") {
            draft.historyNewer(trace.history())
        }
        try #require(next && draft.text == recent && draft.historyOffset == 1)

        // 복원과 편집을 같은 탐색 지점에서 각각 시험한다.
        var restoring = draft
        let restored = restoring.historyNewer(TopicDraft.history(from: trace.messages))
        try #require(restored && restoring.text == "쓰던 초안" && !restoring.isBrowsingHistory)

        let edited = recent + "한"
        trace.observe("history/edit", action: "history_edit", source: "typing/4") {
            draft.edit(edited, history: trace.history())
        }
        try #require(draft.text == edited && !draft.isBrowsingHistory)
        try #require(trace.windowCalls == [1, 1, 1, 1])
        try trace.printCapture("history-browsing")
    }

    @Test func oneAppearanceForTheSameFirstAndLastRow() throws {
        let messages = try fixedMessages()
        let last = try #require(messages.last)
        let prior = try #require(messages.dropLast().last)
        func viewport(_ message: Message, bottom: Bool) -> ChatViewport {
            ChatViewport(first: .init(id: message.id, seq: message.seq, fraction: 0), bottom: bottom)
        }
        let previous = viewport(prior, bottom: false)
        let bottom = viewport(last, bottom: true)
        let duplicate = MessageList.appeared(from: previous, to: bottom, last: last.id)
        let twoRows = MessageList.appeared(from: .init(), to: viewport(prior, bottom: true), last: last.id)
        let unchanged = MessageList.appeared(from: bottom, to: bottom, last: last.id)
        #if N19_BASELINE
        try #require(duplicate == ["M399", "M399"])
        #else
        try #require(duplicate == ["M399"])
        #endif
        try #require(twoRows == ["M398", "M399"])
        try #require(unchanged.isEmpty)
        print("N19 row appearances: \(duplicate.count),\(twoRows.count),\(unchanged.count)")
    }

    private struct Input: Decodable {
        struct Row: Decodable {
            let id, topic, text: String
            let role: AuthorKind
        }
        let seed: Int
        let messages: [Row]
    }

    private func fixedMessages() throws -> [Message] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<7 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "scripts/perf/fixture.json"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "67db3a24b01ee84c6394b1d250e43feb7c77d77bf9b2f984157d22d2683f839a")
        let input = try JSONDecoder().decode(Input.self, from: data)
        try #require(input.seed == 10819 && input.messages.count == 400)
        return input.messages.enumerated().map { index, row in
            Message(id: row.id, topicID: row.topic, seq: index + 1, authorKind: row.role,
                    text: row.text, state: .completed, createdAt: Fixture.ts)
        }
    }

    /// 생산 함수의 조립을 실제로 실행하는 자리에서 센다. 구간 종료 수와 발급 순번은
    /// 출력된 이벤트를 다시 세지 않고, 생산기에서 따로 채운다.
    private final class HistoryTrace {
        let messages: [Message]
        private var window: String?
        private var assembled = 0
        private var issued = 0
        private var events: [[String: Any]] = []
        private(set) var windowCalls: [Int] = []

        init(messages: [Message]) { self.messages = messages }

        func history() -> [String] {
            guard let window else {
                Issue.record("N19 history assembly outside its input window")
                return []
            }
            assembled += 1
            emit(["kind": "history_recalc", "window": window, "row": NSNull()])
            return TopicDraft.history(from: messages)
        }

        func observe<Result>(_ id: String, action: String, source: String, _ perform: () -> Result) -> Result {
            window = id
            emit(["kind": "begin", "window": id, "action": action, "source": source,
                  "topic": messages.first?.topicID ?? "", "project": "P", "rows": [String]()])
            let before = assembled
            let result = perform()
            let calls = assembled - before
            windowCalls.append(calls)
            emit(["kind": "end", "window": id, "calls": calls])
            window = nil
            return result
        }

        private func emit(_ fields: [String: Any]) {
            issued += 1
            var event = fields
            event["seq"] = issued
            events.append(event)
        }

        func printCapture(_ scenario: String) throws {
            let capture: [String: Any] = ["case": scenario, "emitted": issued, "dropped": 0, "events": events]
            let packet: [String: Any] = ["loaded_messages": messages.count, "trace": capture]
            let output = try JSONSerialization.data(withJSONObject: packet, options: [.sortedKeys])
            print("N19 capture " + String(decoding: output, as: UTF8.self))
        }
    }
}
