import HejoCore
import Testing

@testable import HejoApp

extension TerminalHarness {
    /// 응답은 고정 전에 만든 값이다. 고정 이벤트가 목록에 반영된 뒤에만 응답을 보낸다.
    @MainActor
    func checkLateCardAnswer(path: String, answer: @escaping @MainActor () async -> Void) async throws {
        let gate = server.gate("POST", path)
        defer { gate.open() }
        let press = Task { await answer() }
        try #require(await waitUntil { server.sent("POST", path).count == 1 })
        let row = Fixture.topic("topic_a", title: "새 제목", no: 1).dropLast() + #","pin_order":1,"group_id":"g2","setting_waiting":true}"#
        server.emit("topic.updated", id: "pin", data:
            #"{"topic":\#(row),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
        try #require(await waitUntil {
            model.selectedTopic?.pinOrder == 1 && model.selectedTopic?.settingWaiting == true && model.attentionCount == 1
        })
        gate.open()
        await press.value
        try #require(await waitUntil { model.selectedTopic?.settingWaiting == false })
        #expect(model.selectedTopic?.pinOrder == 1)
        #expect(model.selectedTopic?.membership == .group("g2"))
        #expect(model.selectedTopic?.title == "새 제목")
        #expect(model.fallbackTopic?.pinOrder == 1)
        #expect(model.attentionCount == 0)
    }
}
