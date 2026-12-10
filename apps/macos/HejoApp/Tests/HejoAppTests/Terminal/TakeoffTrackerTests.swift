// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Testing
@testable import HejoApp

/// 주제가 DEPARTED로 바뀔 때마다 이륙은 한 번, 같은 DEPARTED를 다시 받아도 두 번째 이륙은 없다.
@Suite struct TakeoffTrackerTests {
    private func topic(_ id: String = "top_1", code: String = "HJ108", status: TopicStatus) -> Topic {
        Topic(
            id: id, projectID: "proj_a", title: "프리뷰", flightNo: 108, flightCode: code, status: status,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }

    private func update(_ topic: Topic, from previous: TopicStatus?, takeoff: Bool, reason: TopicUpdateReason = .status) -> TopicUpdatedData {
        TopicUpdatedData(topic: topic, previousStatus: previous, reason: reason, takeoff: takeoff)
    }

    // 규칙: BOARDING → DEPARTED 전환에서 이륙이 한 번 생기고 그 편명을 단다. TODAY는 서버 값에서 하나 늘어난다.
    @Test func transitionToDepartedCreatesOneTakeoff() {
        var tracker = TakeoffTracker()
        tracker.setSummary(departedToday: 7)
        tracker.record(snapshot: [topic(status: .boarding)])
        let event = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        #expect(event?.flightCode == "HJ108")
        #expect(event?.topicID == "top_1")
        #expect(tracker.active == event)
        #expect(tracker.waiting.isEmpty)
        #expect(tracker.todayCount == 8)
    }

    // 규칙: 이미 DEPARTED인 주제의 DEPARTED 상태를 다시 받아도(담당·수신자 변경 등) 두 번째 이륙은 없다.
    @Test func redeliveredDepartedStatusDoesNotTakeOffAgain() {
        var tracker = TakeoffTracker()
        tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        let again = tracker.observe(update(topic(status: .departed), from: .departed, takeoff: false, reason: .responder), eventID: "e1-11")
        #expect(again == nil)
        // 서버가 같은 전환을 다른 이벤트 id로 다시 보내도(takeoff 표시가 남아 있어도) 이미 DEPARTED로 알고 있으면 이륙하지 않는다.
        let stale = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-12")
        #expect(stale == nil)
        #expect(tracker.todayCount == 1)
        #expect(tracker.waiting.isEmpty)
    }

    // 규칙: 재연결로 같은 이벤트 id를 다시 받으면 무시한다.
    @Test func replayedEventIDIsIgnored() {
        var tracker = TakeoffTracker()
        let data = update(topic(status: .departed), from: .boarding, takeoff: true)
        #expect(tracker.observe(data, eventID: "e1-10") != nil)
        #expect(tracker.observe(data, eventID: "e1-10") == nil)
        #expect(tracker.todayCount == 1)
        // 그 사이 주제가 다시 BOARDING이 된 뒤에 옛 이벤트가 재생돼도(상태만으로는 막을 수 없는 경우) id로 걸러진다.
        tracker.observe(update(topic(status: .boarding), from: .departed, takeoff: false), eventID: "e1-11")
        #expect(tracker.observe(data, eventID: "e1-10") == nil)
        #expect(tracker.todayCount == 1)
        #expect(tracker.knownStatus["top_1"] == .boarding)
    }

    // 규칙: 새 주제가 처음부터 DEPARTED로 만들어지는 것(`takeoff: false`)은 이륙이 아니다.
    @Test func newTopicCreatedDepartedIsNotATakeoff() {
        var tracker = TakeoffTracker()
        let created = update(topic(status: .departed), from: nil, takeoff: false, reason: .created)
        #expect(tracker.observe(created, eventID: "e1-1") == nil)
        #expect(tracker.active == nil)
        #expect(tracker.todayCount == 0)
    }

    // 규칙: 같은 주제가 다시 일을 하고 또 끝나면 새 이륙이다(이륙마다 번호가 다르다).
    @Test func sameTopicDepartingAgainTakesOffAgain() {
        var tracker = TakeoffTracker()
        let first = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        tracker.observe(update(topic(status: .boarding), from: .departed, takeoff: false), eventID: "e1-11")
        let second = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-12")
        #expect(first != nil && second != nil)
        #expect(first?.id != second?.id)
        #expect(tracker.todayCount == 2)
    }

    // 규칙: 이륙은 한 번에 하나만 보이고 나머지는 도착 순서대로 기다린다. 끝나면 다음이 이어서 시작한다.
    @Test func takeoffsQueueInArrivalOrder() throws {
        var tracker = TakeoffTracker()
        let first = tracker.observe(update(topic("top_a", code: "HJ001", status: .departed), from: .boarding, takeoff: true), eventID: "e1-1")
        let second = tracker.observe(update(topic("top_b", code: "HJ002", status: .departed), from: .boarding, takeoff: true), eventID: "e1-2")
        let third = tracker.observe(update(topic("top_c", code: "HJ003", status: .departed), from: .boarding, takeoff: true), eventID: "e1-3")
        let a = try #require(first)
        let b = try #require(second)
        let c = try #require(third)
        #expect(tracker.active == a)
        #expect(tracker.waiting == [b, c])
        tracker.finish(id: b.id)            // 지금 이륙이 아닌 번호를 알려 오면 아무 일도 없다.
        #expect(tracker.active == a)
        tracker.finish(id: a.id)
        #expect(tracker.active == b)
        tracker.finish(id: b.id)
        #expect(tracker.active == c)
        tracker.finish(id: c.id)
        #expect(tracker.active == nil)
        #expect(tracker.waiting.isEmpty)
    }

    // 규칙: 목록을 새로 불러온 스냅샷은 이륙을 만들지 않고, 이미 DEPARTED인 주제의 늦은 takeoff 표시도 막는다.
    @Test func snapshotNeverCreatesTakeoffs() {
        var tracker = TakeoffTracker()
        tracker.record(snapshot: [topic(status: .departed)])
        #expect(tracker.active == nil)
        #expect(tracker.todayCount == 0)
        let late = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-5")
        #expect(late == nil)
    }

    // 규칙: 서버 요약을 다시 받으면 TODAY는 그 값에서 다시 센다(이벤트로 본 이륙을 이중으로 세지 않는다).
    @Test func summaryResetsTheEventCounter() {
        var tracker = TakeoffTracker()
        tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        #expect(tracker.todayCount == 1)
        tracker.setSummary(departedToday: 5)
        #expect(tracker.todayCount == 5)
    }

    // 규칙: 중복 판정용 이벤트 id 기억은 상한이 있고, 상한을 넘으면 가장 오래된 것부터 잊는다.
    @Test func rememberedEventIDsAreBounded() {
        var tracker = TakeoffTracker()
        for index in 0..<(TakeoffTracker.rememberedEventLimit + 10) {
            tracker.observe(update(topic("top_\(index)", status: .boarding), from: .holding, takeoff: false), eventID: "e1-\(index)")
        }
        // 가장 오래된 id는 잊었으므로 다시 받으면 처리되고(상태 기록), 최근 id는 여전히 중복으로 걸러진다.
        let recent = update(topic("top_recent", status: .departed), from: .boarding, takeoff: true)
        #expect(tracker.observe(recent, eventID: "e1-\(TakeoffTracker.rememberedEventLimit + 9)") == nil)
        #expect(tracker.observe(recent, eventID: "e1-0") != nil)
    }
}
