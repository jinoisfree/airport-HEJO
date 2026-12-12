// 이륙 관측: 이륙은 이벤트당 한 번, 같은 이벤트 재생은 무시, TODAY = 서버 요약 + 그 뒤 이륙 수, 펫 알림용 이륙은 이벤트마다 하나.
import HejoCore
import Testing
@testable import HejoApp

@Suite struct TakeoffTrackerTests {
    private func topic(_ id: String = "top_1", code: String = "HJ108", project: String = "proj_a", status: TopicStatus) -> Topic {
        Topic(
            id: id, projectID: project, title: "프리뷰", flightNo: 108, flightCode: code, status: status,
            createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z")
    }

    private func update(_ topic: Topic, from previous: TopicStatus?, takeoff: Bool, reason: TopicUpdateReason = .status) -> TopicUpdatedData {
        TopicUpdatedData(topic: topic, previousStatus: previous, reason: reason, takeoff: takeoff)
    }

    // 규칙: BOARDING → DEPARTED 전환에서 이륙이 한 번 생기고 그 편명을 단 알림이 나온다. TODAY는 서버 값에서 하나 늘어난다.
    @Test func transitionToDepartedCreatesOneTakeoff() {
        var tracker = TakeoffTracker()
        tracker.setSummary(departedToday: 7)
        tracker.record(snapshot: [topic(status: .boarding)])
        let observed = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        #expect(observed?.takeoff?.flightCode == "HJ108")
        #expect(observed?.takeoff?.topicID == "top_1")
        #expect(observed?.takeoff?.projectID == "proj_a")
        #expect(tracker.lastNotice == observed?.takeoff)
        #expect(tracker.todayCount == 8)
    }

    // 규칙: 이미 DEPARTED인 주제의 DEPARTED 상태를 다시 받아도(담당·수신자 변경 등) 두 번째 이륙은 없다.
    @Test func redeliveredDepartedStatusDoesNotTakeOffAgain() {
        var tracker = TakeoffTracker()
        tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")
        let again = tracker.observe(update(topic(status: .departed), from: .departed, takeoff: false, reason: .responder), eventID: "e1-11")
        #expect(again == TakeoffObservation(takeoff: nil))
        // 서버가 같은 전환을 다른 이벤트 id로 다시 보내도(takeoff 표시가 남아 있어도) 이미 DEPARTED로 알고 있으면 이륙하지 않는다.
        let stale = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-12")
        #expect(stale?.takeoff == nil)
        #expect(tracker.todayCount == 1)
        #expect(tracker.lastNotice?.id == 1)
    }

    // 규칙: 재연결로 같은 이벤트 id를 다시 받으면 무시한다(관측 결과 자체가 `nil`이라 활주로에도 다시 전하지 않는다).
    @Test func replayedEventIDIsIgnored() {
        var tracker = TakeoffTracker()
        let data = update(topic(status: .departed), from: .boarding, takeoff: true)
        #expect(tracker.observe(data, eventID: "e1-10")?.takeoff != nil)
        #expect(tracker.observe(data, eventID: "e1-10") == nil)
        #expect(tracker.todayCount == 1)
        // 그 사이 주제가 다시 BOARDING이 된 뒤에 옛 이벤트가 재생돼도(상태만으로는 막을 수 없는 경우) id로 걸러진다.
        tracker.observe(update(topic(status: .boarding), from: .departed, takeoff: false), eventID: "e1-11")
        #expect(tracker.observe(data, eventID: "e1-10") == nil)
        #expect(tracker.todayCount == 1)
        #expect(tracker.knownStatus["top_1"] == .boarding)
        #expect(tracker.lastNotice?.id == 1)
    }

    // 규칙: 새 주제가 처음부터 DEPARTED로 만들어지는 것(`takeoff: false`)은 이륙이 아니다.
    @Test func newTopicCreatedDepartedIsNotATakeoff() {
        var tracker = TakeoffTracker()
        let created = update(topic(status: .departed), from: nil, takeoff: false, reason: .created)
        #expect(tracker.observe(created, eventID: "e1-1")?.takeoff == nil)
        #expect(tracker.lastNotice == nil)
        #expect(tracker.todayCount == 0)
    }

    // 규칙: 같은 주제가 다시 일을 하고 또 끝나면 새 이륙이다(이륙마다 알림 번호가 다르다).
    @Test func sameTopicDepartingAgainTakesOffAgain() {
        var tracker = TakeoffTracker()
        let first = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-10")?.takeoff
        tracker.observe(update(topic(status: .boarding), from: .departed, takeoff: false), eventID: "e1-11")
        let second = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-12")?.takeoff
        #expect(first != nil && second != nil)
        #expect(first?.id != second?.id)
        #expect(tracker.todayCount == 2)
    }

    // 규칙: 대기열은 없다. 이륙이 겹쳐도 이벤트마다 알림이 하나씩 나오고, 가장 최근 알림이 펫에 보인다.
    @Test func overlappingTakeoffsEachGetOneNotice() throws {
        var tracker = TakeoffTracker()
        let a = try #require(tracker.observe(update(topic("top_a", code: "HJ001", status: .departed), from: .boarding, takeoff: true), eventID: "e1-1")?.takeoff)
        #expect(tracker.lastNotice == a)
        let b = try #require(tracker.observe(update(topic("top_b", code: "HJ002", status: .departed), from: .boarding, takeoff: true), eventID: "e1-2")?.takeoff)
        #expect(tracker.lastNotice == b)
        #expect(b.id == a.id + 1)
        #expect(tracker.todayCount == 2)
    }

    // 규칙: 세션을 새로 시작해도(관측기를 새로 만들어도) 알림 번호는 이어 간다.
    @Test func noticeNumberingContinuesAcrossReset() throws {
        var tracker = TakeoffTracker()
        tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-1")
        var next = TakeoffTracker(nextNoticeID: tracker.nextNoticeID)
        #expect(next.lastNotice == nil)
        let notice = try #require(next.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e2-1")?.takeoff)
        #expect(notice.id == 2)
    }

    // 22.AC-09 같은 서버로 세션을 새로 시작할 때 넘겨받은 알림은 순서 그대로 이어서 보이고, 다음 번호는 그 뒤에서 시작한다.
    @Test func carriedNoticesKeepOrderAndNumbering() throws {
        var tracker = TakeoffTracker()
        tracker.observe(update(topic("t1", code: "HJ001", status: .departed), from: .boarding, takeoff: true), eventID: "e1-1")
        tracker.observe(update(topic("t2", code: "HJ002", status: .departed), from: .boarding, takeoff: true), eventID: "e1-2")
        tracker.noticeShown(id: 1)
        var next = TakeoffTracker(nextNoticeID: 1, notices: tracker.noticeBacklog)
        #expect(next.noticeBacklog.map(\.id) == [2])
        let notice = try #require(next.observe(update(topic("t3", code: "HJ003", status: .departed), from: .boarding, takeoff: true), eventID: "e2-1")?.takeoff)
        #expect(notice.id == 3)
        #expect(next.noticeBacklog.map(\.flightCode) == ["HJ002", "HJ003"])
        #expect(TakeoffTracker(nextNoticeID: 5).noticeBacklog.isEmpty)
    }

    // 규칙: 목록을 새로 불러온 스냅샷은 이륙을 만들지 않고, 이미 DEPARTED인 주제의 늦은 takeoff 표시도 막는다.
    @Test func snapshotNeverCreatesTakeoffs() {
        var tracker = TakeoffTracker()
        tracker.record(snapshot: [topic(status: .departed)])
        #expect(tracker.lastNotice == nil)
        #expect(tracker.todayCount == 0)
        #expect(tracker.knownProject["top_1"] == "proj_a")
        let late = tracker.observe(update(topic(status: .departed), from: .boarding, takeoff: true), eventID: "e1-5")
        #expect(late?.takeoff == nil)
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
        #expect(tracker.observe(recent, eventID: "e1-0")?.takeoff != nil)
    }

    // 규칙: 펫 알림 차례 목록은 도착 순서이고 맨 앞이 지금 알림이다. 다 보인 것만 넘기고(다른 번호는 무시), 재생은 늘리지 않는다.
    @Test func noticeBacklogKeepsArrivalOrder() throws {
        var tracker = TakeoffTracker()
        let a = try #require(tracker.observe(update(topic("top_a", code: "HJ001", status: .departed), from: .boarding, takeoff: true), eventID: "e1-1")?.takeoff)
        let b = try #require(tracker.observe(update(topic("top_b", code: "HJ002", status: .departed), from: .boarding, takeoff: true), eventID: "e1-2")?.takeoff)
        #expect(tracker.observe(update(topic("top_b", code: "HJ002", status: .departed), from: .boarding, takeoff: true), eventID: "e1-2") == nil)
        #expect(tracker.noticeBacklog == [a, b])
        #expect(tracker.currentNotice == a)
        tracker.noticeShown(id: b.id)
        #expect(tracker.currentNotice == a)
        tracker.noticeShown(id: a.id)
        #expect(tracker.currentNotice == b)
        tracker.noticeShown(id: b.id)
        #expect(tracker.currentNotice == nil)
        #expect(tracker.todayCount == 2)
    }
}

